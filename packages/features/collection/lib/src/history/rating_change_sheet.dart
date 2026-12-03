import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:game_collection/src/form/form_sheet.dart';
import 'package:game_collection/src/history/rating_corrections.dart';
import 'package:game_collection/src/history/rating_history_bloc.dart';
import 'package:game_collection/src/history/rating_history_event.dart';
import 'package:game_collection/src/history/rating_history_state.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Opens the sheet that adds an earlier rating to the history [bloc] shows,
/// or, given [base], the one that corrects that change (#1134), over
/// [context].
///
/// A direct write: Save needs a connection, and what was typed is kept until
/// the server has it. It closes once the write lands, and where the server no
/// longer has the change it corrects, which the page beneath says. Any other
/// failure is said in the sheet, at the date where it is the date's, and the
/// page beneath says nothing of it. A write whose sheet was dismissed before
/// it ended is the page's to say.
///
/// ## The add's key
///
/// The add sheet mints one key as it opens, with [newKey], and every attempt
/// from it sends that key. So a retry after an answer that was lost finds the
/// change the first attempt made, rather than adding another. Each sheet
/// opened mints its own: a sheet dismissed takes its key with it, and the
/// next add is a new one (#1134).
///
/// ## What it asks
///
/// What the rating became, 1 to 10 or cleared, and when, as exactly as that
/// is known. An add has to say both: its rating starts unchosen, and its date
/// at this year, [today]'s, and can't be unknown. A correction starts from the
/// change, and its date can be made unknown. A date that hasn't come anywhere
/// yet is refused ([latestToday]).
///
/// A correction sends what differs from the change it opened on, and what an
/// earlier attempt of its own sent without an answer: the server may hold that.
///
/// Nothing opens over another route, as for a second press before the first
/// one's sheet is up.
Future<void> showRatingChangeSheet(
  BuildContext context, {
  required RatingHistoryBloc bloc,
  required PartialDate today,
  required PartialDate Function() latestToday,
  RatingChange? base,
  String Function() newKey = uuidV4,
}) async {
  if (anyRouteOver(context)) return;
  final l10n = GameCollectionLocalizations.of(context);
  await showFormSheet(
    context,
    label: base == null ? l10n.ratingSheetAddTitle : l10n.ratingSheetEditTitle,
    sheet: BlocProvider<RatingHistoryBloc>.value(
      value: bloc,
      child: _RatingChangeSheet(
        base: base,
        today: today,
        latestToday: latestToday,
        newKey: newKey,
      ),
    ),
  );
}

/// Keys on the sheet's fields and its button, for finders.
abstract final class RatingChangeSheetKeys {
  static const Key sheet = Key('rating_change.sheet');
  static const Key rating = Key('rating_change.rating');
  static const Key submit = Key('rating_change.submit');
  static const Key failure = Key('rating_change.failure');

  /// The name of the date's group, which its fields' keys are made from
  /// (`PartialDateField.yearKey` and the rest).
  static const String occurredOn = 'occurredOn';
}

class _RatingChangeSheet extends StatefulWidget {
  const _RatingChangeSheet({
    required this.base,
    required this.today,
    required this.latestToday,
    required this.newKey,
  });

  /// The change corrected, or null for an add.
  final RatingChange? base;

  final PartialDate today;
  final PartialDate Function() latestToday;
  final String Function() newKey;

  @override
  State<_RatingChangeSheet> createState() => _RatingChangeSheetState();
}

class _RatingChangeSheetState extends State<_RatingChangeSheet> {
  static const String _ratingName = 'rating';

  /// The rating menu's value for a change that cleared the rating: a menu
  /// can't take null for that, as null is a rating not yet chosen.
  static const int _cleared = 0;

  /// The add's key, minted once, as the sheet opens. Null for a correction.
  late final String? _key = widget.base == null ? widget.newKey() : null;

  late final PartialDateControl _date = PartialDateControl(
    initial: switch (widget.base) {
      null => PartialDate.year(widget.today.year),
      final base => base.occurredOn,
    },
    latest: widget.latestToday,
  );

  late final FormGroup _form = FormGroup({
    _ratingName: FormControl<int>(
      value: switch (widget.base) {
        null => null,
        final base => base.rating ?? _cleared,
      },
      validators: [Validators.required],
    ),
    RatingChangeSheetKeys.occurredOn: _date.group,
  });

  StreamSubscription<Object?>? _edits;

  /// Whether a write of the sheet's own is out, from its submit until its
  /// outcome: outcomes numbered over [_after] are its own.
  bool _submitted = false;
  int _after = 0;

  /// Why the last submit didn't land, where no field shows it.
  RatingHistoryFailure? _failure;

  /// What corrections from this sheet sent without an answer. The server may
  /// hold any of it, so each later one sends these too.
  final Set<RatingField> _unsure = {};

  /// Whether what the sheet was for is done.
  bool _landed = false;

  RatingHistoryBloc get _bloc => context.read<RatingHistoryBloc>();

  RatingWrite get _write =>
      widget.base == null ? RatingWrite.add : RatingWrite.edit;

  @override
  void initState() {
    super.initState();
    // A failure stops applying once what it is about is edited.
    _edits = _form.valueChanges.listen((_) {
      if (mounted && _failure != null) setState(() => _failure = null);
    });
  }

  @override
  void dispose() {
    unawaited(_edits?.cancel());
    _form.dispose();
    super.dispose();
  }

  bool _busy(RatingHistoryState state) =>
      _landed || state.running?.write == _write;

  void _submit() {
    final state = _bloc.state;
    if (_busy(state) || BgeConnectivityScope.offlineOf(context)) return;
    // A day refused as one that hasn't come can have come since.
    _date.check();
    if (!_form.valid) return _form.rejectSubmit();
    final chosen = _form.control(_ratingName).value as int;
    final rating = chosen == _cleared ? null : chosen;
    _after = state.outcome?.number ?? _after;
    setState(() {
      _submitted = true;
      _failure = null;
    });
    final base = widget.base;
    _bloc.add(
      base == null
          ? RatingChangeAdded(
              rating: rating,
              // A date that can't be unknown is one once valid.
              occurredOn: _date.value!,
              clientRequestId: _key!,
            )
          : RatingChangeEdited(
              base: base,
              rating: rating,
              occurredOn: _date.value,
              resend: Set.of(_unsure),
            ),
    );
  }

  void _onOutcome(BuildContext context, RatingHistoryState state) {
    final outcome = state.outcome;
    if (!_submitted ||
        outcome == null ||
        outcome.number <= _after ||
        outcome.run.write != _write) {
      return;
    }
    // On its way out: the page beneath says it.
    if (ModalRoute.isActiveOf(context) == false) return;
    _submitted = false;
    switch (outcome.failure) {
      case null:
        setState(() => _landed = true);
        // Nothing sent, so nothing to say.
        if (!outcome.changed) _dismiss(outcome);
      case RatingHistoryFailure.changeGone:
        // The page says it, and reads the history again.
        setState(() => _landed = true);
      case RatingHistoryFailure.dateInFuture
          when _date.refuse(PartialDateErrors.inFuture):
        if (ModalRoute.isCurrentOf(context) ?? true) {
          _form.rejectSubmit();
        } else {
          _form.markAllAsTouched();
        }
        _dismiss(outcome);
      case final failure:
        if (failure == RatingHistoryFailure.failed) {
          _unsure.addAll(outcome.sent);
        }
        setState(() => _failure = failure);
        _dismiss(outcome);
    }
  }

  /// Takes what the sheet says off the page beneath, which would otherwise
  /// say it again as the sheet closes.
  void _dismiss(RatingHistoryOutcome outcome) =>
      _bloc.add(RatingHistoryOutcomeDismissed(outcome.number));

  @override
  Widget build(BuildContext context) =>
      BlocConsumer<RatingHistoryBloc, RatingHistoryState>(
        listenWhen: (previous, current) => previous.outcome != current.outcome,
        listener: _onOutcome,
        buildWhen: (previous, current) => previous.running != current.running,
        builder: (context, state) =>
            ClosesOnceLanded(landed: _landed, child: _sheet(context, state)),
      );

  Widget _sheet(BuildContext context, RatingHistoryState state) {
    final l10n = GameCollectionLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final busy = _busy(state);
    final adding = widget.base == null;
    final failure = _failure;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        key: RatingChangeSheetKeys.sheet,
        // As a dialog it has no drag handle above the heading, so it makes
        // the room itself (#762).
        padding: EdgeInsets.only(
          left: tokens.spaceMd,
          top: BgePopupForm.maybeOf(context) == BgePopupForm.dialog
              ? tokens.spaceMd
              : 0,
          right: tokens.spaceMd,
          bottom: tokens.spaceLg,
        ),
        child: ReactiveForm(
          formGroup: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                header: true,
                child: Text(
                  adding ? l10n.ratingSheetAddTitle : l10n.ratingSheetEditTitle,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const BgeGap.xs(),
              Text(
                adding ? l10n.ratingSheetAddIntro : l10n.ratingSheetEditIntro,
              ),
              const BgeGap.md(),
              BgeDropdownField<int>(
                key: RatingChangeSheetKeys.rating,
                formControlName: _ratingName,
                label: l10n.ratingSheetRatingLabel,
                hint: l10n.ratingSheetRatingHint,
                readOnly: busy,
                items: [
                  BgeDropdownItem(
                    value: _cleared,
                    label: l10n.ratingChangeCleared,
                  ),
                  for (
                    var rating = GameCollectionRemoteDataSource.minRating;
                    rating <= GameCollectionRemoteDataSource.maxRating;
                    rating++
                  )
                    BgeDropdownItem(
                      value: rating,
                      label: l10n.ratingChangeRated(rating),
                    ),
                ],
                validationMessages: {
                  ValidationMessage.required: (_) =>
                      l10n.ratingSheetRatingRequired,
                },
              ),
              const BgeGap.md(),
              PartialDateField(
                name: RatingChangeSheetKeys.occurredOn,
                labels: PartialDateLabels(
                  precision: l10n.ratingSheetDateLabel,
                  year: l10n.ratingSheetDateYearLabel,
                  month: l10n.ratingSheetDateMonthLabel,
                  day: l10n.ratingSheetDateDayLabel,
                ),
                readOnly: busy,
                // An add says when; a correction can make it unknown.
                canBeUnknown: !adding,
              ),
              const BgeGap.lg(),
              BgeFormActions(
                failure: failure == null
                    ? null
                    : BgeFormFailure(
                        key: RatingChangeSheetKeys.failure,
                        title: adding
                            ? l10n.ratingSheetAddFailedTitle
                            : l10n.ratingSheetSaveFailedTitle,
                        message: _message(l10n, failure),
                      ),
                action: BgeOnlineOnly(
                  enabled: !busy,
                  child: BgeSubmitButton(
                    key: RatingChangeSheetKeys.submit,
                    label: adding
                        ? l10n.ratingSheetAddSubmit
                        : l10n.ratingSheetSave,
                    progressLabel: adding
                        ? l10n.ratingSheetAdding
                        : l10n.ratingSheetSaving,
                    submitting: busy,
                    onPressed: BgeConnectivityScope.offlineOf(context)
                        ? null
                        : _submit,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _message(
    GameCollectionLocalizations l10n,
    RatingHistoryFailure failure,
  ) => switch (failure) {
    // Where the date can't show it.
    RatingHistoryFailure.dateInFuture => l10n.copyDateInFuture,
    RatingHistoryFailure.entryGone => l10n.ratingEntryGone,
    RatingHistoryFailure.notAllowed => l10n.ratingNotAllowed,
    RatingHistoryFailure.failed => l10n.ratingFailed,
    // The sheet closes on the first; the second is no add's or edit's.
    RatingHistoryFailure.changeGone ||
    RatingHistoryFailure.versionGone ||
    RatingHistoryFailure.rejected => l10n.ratingRejected,
  };
}
