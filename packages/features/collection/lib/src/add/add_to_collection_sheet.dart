import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/add/add_to_collection_bloc.dart';
import 'package:game_collection/src/add/add_to_collection_event.dart';
import 'package:game_collection/src/add/add_to_collection_state.dart';
import 'package:game_collection/src/add/starting_medium.dart';
import 'package:game_collection/src/form/collection_quantity_field.dart';
import 'package:game_collection/src/form/collection_rating_field.dart';
import 'package:game_collection/src/medium_label.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Opens the add sheet over [context] for [game] (#45), offering the
/// platforms in [options] and, on each, only the mediums still free (#708).
///
/// [options] is the caller's snapshot of what the user owns at the press, and
/// must not be empty: the sheet lists it as it was then, because a dropdown
/// whose items change under a chosen value shows its hint while the form keeps
/// the value. [platformGameId] chooses one of them, as a platform's own add
/// does. Without it, a lone option is chosen, and among several the user
/// picks.
///
/// Resolves to what became of the add, the worst of its sends, or null when
/// the sheet closed without an add. On an add the sheet closes, and a SnackBar
/// on [context]'s `ScaffoldMessenger` says what happened, so the screen beneath
/// says so.
/// It resolves to the outcome rather than the entry: a send the server
/// confirms moves the entry to the server's id, so the one written here is
/// gone by then.
///
/// The sheet can be dismissed while an add is under way. An add of several
/// copies is several requests, one after another, so its sends can take longer
/// than one of the network's connect timeouts. The add goes on, and its
/// SnackBar shows once it settles, so a dismissed add is never silent: one
/// whose write fails after the sheet is gone says it wasn't added. A failure
/// the sheet already showed gets no SnackBar. Nor does one that settles after
/// [session] ended: it is no news to whoever signs in next (#694).
///
/// [repository] and [sender] must be the active session's. The caller
/// resolves them per use: one held across a session change is disposed, and
/// throws. [session] is the lease of that same session, taken at the press.
/// The add is sent through [sender] at once.
Future<CollectionSync?> showAddToCollectionSheet(
  BuildContext context, {
  required GameCollectionRepository repository,
  required SyncOperationSender sender,
  required SessionLease session,
  required Game game,
  required List<CollectionAddOption> options,
  String? platformGameId,
}) async {
  assert(options.isNotEmpty, 'The sheet needs a platform to offer.');
  assert(
    options.every((option) => option.freeMediums.isNotEmpty),
    "An option's free mediums are never empty: a platform owned in every "
    'medium is left out.',
  );
  assert(
    platformGameId == null ||
        options.any((option) => option.platformGame.id == platformGameId),
    'The platform chosen must be one the sheet offers.',
  );
  // Taken now: the sheet's own context is gone by the time the add settles.
  final messenger = SessionMessenger(
    sessionIsLive: () => session.isLive,
    sessionEnded: () => session.ended,
  )..attach(context);
  final l10n = GameCollectionLocalizations.of(context);
  // Held here rather than by the sheet, so an add still running when the
  // sheet is dismissed settles and says so.
  final bloc = AddToCollectionBloc(repository: repository, sender: sender);
  try {
    await showBgePopup<void>(
      context,
      semanticLabel: l10n.addToCollectionTitle(game.title),
      builder: (_) => BlocProvider<AddToCollectionBloc>.value(
        value: bloc,
        child: _AddToCollectionSheet(
          game: game,
          options: options,
          platformGameId: platformGameId,
        ),
      ),
    );
    final dismissedMidAdd =
        bloc.state.status == AddToCollectionStatus.submitting;
    final settled = dismissedMidAdd
        ? await bloc.stream.firstWhere(
            (state) => state.status != AddToCollectionStatus.submitting,
          )
        : bloc.state;
    final sync = settled.status == AddToCollectionStatus.added
        ? settled.sync
        : null;
    final title = game.title;
    // A failure the sheet showed was seen before it was dismissed. One that
    // came after has no banner left to show it, so it is said here.
    final message = switch (sync) {
      CollectionSync.queued => l10n.addToCollectionQueued(
        title,
        settled.changes,
      ),
      CollectionSync.refused => l10n.addToCollectionRefused(
        title,
        settled.changes,
      ),
      CollectionSync.synced => switch (settled.copiesAdded) {
        null => l10n.addToCollectionAdded(title),
        final copies => l10n.addToCollectionCopiesAdded(title, copies),
      },
      null when dismissedMidAdd => l10n.addToCollectionDismissedFailed(title),
      null => null,
    };
    messenger.say(message);
    return sync;
  } finally {
    // Not awaited, as a BlocProvider doesn't await it: the outcome is
    // known, and nothing waits on the close.
    unawaited(bloc.close());
  }
}

/// The add sheet's finder keys.
///
/// ## What the sheet asks
///
/// The platform, required: the platforms the caller offers, each with a
/// medium still free (#708). One offered alone, or one the caller names, is
/// chosen already.
///
/// The medium, required, offering only the mediums free on the platform
/// chosen. It waits, read-only, for a platform. Each platform starts it
/// where [startingMedium] says, and a new platform starts it again, unless
/// the user picked the medium and the new platform has it free too. A
/// medium the new platform has no room for is never kept, since the field
/// would show its hint while the form kept the value.
///
/// Copies, from 1. An optional rating from 1 to 10, with "No rating" as a
/// choice of its own, and an optional comment (#45). A rating left at "No
/// rating" and a comment left blank are sent as none, so an entry removed
/// and added again keeps its old ones.
///
/// ## What is already there
///
/// Once a medium is chosen, a note under it says how many copies of the
/// platform game on that medium are already in the collection, and what the
/// add makes: an add on a medium already owned raises its quantity. The
/// sheet offers only the mediums free when it opened, so the note is for an
/// entry added since. It is a live region, so a screen reader hears it
/// change. An entry removed earlier gets no note. The note follows the stored
/// entry, which a sync can change under the open sheet (#1134).
///
/// ## Copies
///
/// A whole number from 1, typed or stepped with the minus and plus buttons
/// either side of the field. Minus stops at 1, and plus at the copies the
/// entry has room for: it owns at most [GameCollectionRepository.maxCopies],
/// so the bound is what is left of those, and follows the stored entry too.
/// The form counts the watched entry, which a quick submit can beat; the
/// repository checks the total against the entry as stored, and an add past it
/// shows the copies field's error, as the form's own check does, with focus on
/// the field and what was typed kept (#676). The form then counts what the
/// refusal counted.
///
/// ## A full entry (#1134)
///
/// With no room for another copy, a line under the field says why as soon as
/// that is known, in place of the note. It is a live region. The field stays
/// in its place, read-only, with what it held and neither button stepping
/// (STYLE_GUIDE, "In-flight forms", on a number field at its limit). The
/// submit stays enabled, and is refused: the line becomes the field's error,
/// which is announced as it appears, with focus on the field. The error is set
/// by the submit, not by the form's validator, which would show it as soon as
/// the field lost focus, and leave the submit with nothing new to announce.
///
/// A button at its limit stays enabled and does nothing, so one pressed down
/// to its limit keeps the focus. Its semantics say it is disabled. After a
/// step a hidden live region says the copies now in the field, since the
/// field itself isn't focused to be read.
///
/// ## The keyboard
///
/// The sheet pads its scroll view by the keyboard's height, which a modal
/// bottom sheet doesn't make room for, so the field being typed in stays in
/// view.
abstract final class AddToCollectionSheet {
  static const Key sheetKey = Key('collection_add.sheet');
  static const Key platformKey = Key('collection_add.platform');
  static const Key mediumKey = Key('collection_add.medium');
  static const Key quantityKey = Key('collection_add.quantity');
  static const Key quantityDecreaseKey = Key(
    'collection_add.quantity.decrease',
  );
  static const Key quantityIncreaseKey = Key(
    'collection_add.quantity.increase',
  );
  static const Key ratingKey = Key('collection_add.rating');
  static const Key commentKey = Key('collection_add.comment');
  static const Key mediumSetKey = Key('collection_add.medium_set');
  static const Key existingKey = Key('collection_add.existing');
  static const Key fullKey = Key('collection_add.full');
  static const Key submitKey = Key('collection_add.submit');
}

class _AddToCollectionSheet extends StatefulWidget {
  const _AddToCollectionSheet({
    required this.game,
    required this.options,
    required this.platformGameId,
  });

  final Game game;
  final List<CollectionAddOption> options;
  final String? platformGameId;

  @override
  State<_AddToCollectionSheet> createState() => _AddToCollectionSheetState();
}

class _AddToCollectionSheetState extends State<_AddToCollectionSheet> {
  /// The copies an entry owning [owned] has room for.
  static int _roomFor(int owned) =>
      math.max(0, GameCollectionRepository.maxCopies - owned);

  static const String _platform = 'platform';
  static const String _medium = 'medium';
  static const String _quantity = 'quantity';
  static const String _rating = 'rating';
  static const String _comment = 'comment';

  static const String _quantityInvalid = 'quantityInvalid';

  /// Its value is the copies there is room for, which the message says.
  static const String _quantityTooMany = 'quantityTooMany';

  /// Set by a submit on an entry with no room, never by the validator.
  static const String _quantityFull = 'quantityFull';

  /// The option chosen, or null until one is. Set with the medium it starts,
  /// so the medium field is never built with one option's items and the
  /// other's value.
  CollectionAddOption? _option;

  /// Whether the medium in the form is one the user picked, which a new
  /// platform keeps if it has it free. The sheet sets the medium itself
  /// without an event, so a pick is whatever the Medium field reports through
  /// `onPicked`, which also reports a re-pick of the value held, as the
  /// control's own changes don't (#776). A flag set around the sheet's own
  /// change would be cleared before the control's event arrived, since it
  /// reports changes asynchronously.
  bool _userPickedMedium = false;

  /// The platform whose pick last made the sheet choose a medium, or null when
  /// the medium is the user's or none was chosen. It is what the live region
  /// under the Medium field says, so a medium the sheet changed is heard
  /// (#776). The medium the sheet opens on was never changed, so it has no
  /// note: the field says what it holds.
  String? _setMediumFor;

  late final FormGroup _form;

  /// What the form last held, so a change is told from the copies only being
  /// checked again.
  late Map<String, Object?> _values;

  final List<StreamSubscription<Object?>> _subscriptions = [];

  AddToCollectionBloc get _bloc => context.read<AddToCollectionBloc>();

  /// The copies the entry on the medium chosen has room for.
  int get _room => _roomFor(_bloc.state.owned);

  FormControl<String> get _platformControl =>
      _form.control(_platform) as FormControl<String>;

  FormControl<GameMedium> get _mediumControl =>
      _form.control(_medium) as FormControl<GameMedium>;

  @override
  void initState() {
    super.initState();
    final chosen =
        widget.platformGameId ??
        (widget.options.length == 1
            ? widget.options.single.platformGame.id
            : null);
    final option = chosen == null ? null : _optionFor(chosen);
    final medium = option == null ? null : _startFor(option);
    _option = option;
    _form = FormGroup({
      _platform: FormControl<String>(
        value: option?.platformGame.id,
        validators: [Validators.required],
      ),
      _medium: FormControl<GameMedium>(
        value: medium,
        validators: [Validators.required],
      ),
      _quantity: FormControl<String>(
        value: '1',
        validators: [Validators.delegate(_validateQuantity)],
      ),
      _rating: FormControl<int>(),
      _comment: FormControl<String>(),
    });
    _values = _form.value;
    if (option != null) {
      // So a start already owned, since the caller looked, gets its note.
      _bloc.add(
        AddToCollectionChoiceChanged(
          platformGameId: option.platformGame.id,
          medium: medium,
        ),
      );
    }

    _subscriptions
      ..add(_platformControl.valueChanges.listen(_onPlatformPicked))
      ..add(_mediumControl.valueChanges.listen(_onMediumPicked))
      // Every change, the bloc keeping only the one that retires a failure,
      // as `CreateHouseholdForm` does. Checking the copies again is reported
      // too, and is no change the user made.
      ..add(
        _form.valueChanges.listen((_) {
          if (!mounted || mapEquals(_form.value, _values)) return;
          _values = _form.value;
          _bloc.add(const AddToCollectionFailureCleared());
        }),
      );
  }

  @override
  void dispose() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _form.dispose();
    super.dispose();
  }

  CollectionAddOption? _optionFor(String platformGameId) => widget.options
      .where((option) => option.platformGame.id == platformGameId)
      .firstOrNull;

  GameMedium? _startFor(CollectionAddOption option) =>
      startingMedium(option.platformGame.platformType, option.freeMediums);

  /// Checks the copies against the room there is now, and drops an error a
  /// refused submit put on them, which was about the entry as it was then. The
  /// field's touched state is left as it is, so an untouched field shows
  /// nothing.
  void _revalidateCopies() => _form.control(_quantity).updateValueAndValidity();

  /// Starts the medium for the platform picked, unless the user picked the
  /// medium and the new platform has it free.
  void _onPlatformPicked(String? platformGameId) {
    if (!mounted || platformGameId == null) return;
    _revalidateCopies();
    final option = _optionFor(platformGameId);
    if (option == null) return;

    final current = _mediumControl.value;
    final keep =
        _userPickedMedium &&
        current != null &&
        option.freeMediums.contains(current);
    final medium = keep ? current : _startFor(option);
    // A medium the sheet replaced is no longer the user's.
    _userPickedMedium = keep;
    // No event: only the user's picks are reported, see [_userPickedMedium].
    _mediumControl.updateValue(medium, emitEvent: false);
    setState(() {
      _option = option;
      // Named even when the value is the one the last platform got, so the
      // note names this platform and its text changes for a screen reader.
      _setMediumFor = !keep && medium != null
          ? option.platformGame.platformName
          : null;
    });
    _bloc.add(
      AddToCollectionChoiceChanged(
        platformGameId: platformGameId,
        medium: medium,
      ),
    );
  }

  /// Reports the user's pick to the bloc. That it is the user's is noted by
  /// the field's `onPicked`, which a re-pick of the value held reaches too
  /// (#776).
  void _onMediumPicked(GameMedium? medium) {
    if (!mounted || medium == null) return;
    _revalidateCopies();
    final option = _option;
    if (option == null) return;
    _bloc.add(
      AddToCollectionChoiceChanged(
        platformGameId: option.platformGame.id,
        medium: medium,
      ),
    );
  }

  Map<String, dynamic>? _validateQuantity(AbstractControl<dynamic> control) {
    final room = _room;
    // The line under the field says so, and a submit is refused for it.
    if (room == 0) return null;
    final adding = CollectionQuantityField.parseCopies(control.value);
    if (adding == null) return {_quantityInvalid: true};
    if (adding > room) return {_quantityTooMany: room};
    return null;
  }

  /// Refuses a submit, on a full entry with that as the copies' error.
  /// `rejectSubmit` doesn't run the validators again, so the error stays until
  /// the copies are next checked.
  void _reject() {
    if (_room == 0) _form.control(_quantity).setErrors({_quantityFull: true});
    _form.rejectSubmit();
  }

  void _submit() {
    final status = _bloc.state.status;
    if (status == AddToCollectionStatus.submitting ||
        status == AddToCollectionStatus.added) {
      return;
    }
    if (_room == 0 || !_form.valid) return _reject();

    final comment = (_form.control(_comment).value as String?)?.trim();
    _bloc.add(
      AddToCollectionSubmitted(
        platformGameId: _platformControl.value!,
        medium: _mediumControl.value!,
        quantity: CollectionQuantityField.parseCopies(
          _form.control(_quantity).value,
        )!,
        rating: _form.control(_rating).value as int?,
        // Blank is none, which keeps an old comment on an entry added again.
        comment: comment == null || comment.isEmpty ? null : comment,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final tokens = BgeTokens.of(context);

    return MultiBlocListener(
      listeners: [
        BlocListener<AddToCollectionBloc, AddToCollectionState>(
          listenWhen: (previous, current) => previous.owned != current.owned,
          listener: (_, _) => _revalidateCopies(),
        ),
        // The repository refused the copies, and said what is owned, so the
        // form's own check refuses them too.
        BlocListener<AddToCollectionBloc, AddToCollectionState>(
          listenWhen: (previous, current) =>
              previous.status != current.status &&
              current.status == AddToCollectionStatus.quantityTooMany,
          listener: (_, _) {
            // Here too, so the refusal doesn't hang on which listener runs
            // first.
            _revalidateCopies();
            _reject();
          },
        ),
        // [showAddToCollectionSheet] says what became of the add.
        //
        // A sheet dismissed during the send stays mounted through its exit,
        // and pop takes whichever route is on top, so a sheet that is no
        // longer current would pop the screen beneath it.
        BlocListener<AddToCollectionBloc, AddToCollectionState>(
          listenWhen: (previous, current) =>
              previous.status != current.status &&
              current.status == AddToCollectionStatus.added,
          listener: (context, _) {
            if (ModalRoute.isCurrentOf(context) ?? true) {
              Navigator.of(context).pop();
            }
          },
        ),
      ],
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          key: AddToCollectionSheet.sheetKey,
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
          child: BlocBuilder<AddToCollectionBloc, AddToCollectionState>(
            builder: (context, state) => _formFor(context, l10n, state),
          ),
        ),
      ),
    );
  }

  Widget _formFor(
    BuildContext context,
    GameCollectionLocalizations l10n,
    AddToCollectionState state,
  ) {
    final busy =
        state.status == AddToCollectionStatus.submitting ||
        state.status == AddToCollectionStatus.added;
    final existing = state.existing;
    final option = _option;
    final full = _roomFor(state.owned) == 0;

    return ReactiveForm(
      formGroup: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          BgeHeading(
            l10n.addToCollectionTitle(widget.game.title),
            headingLevel: 1,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const BgeGap.md(),
          BgeDropdownField<String>(
            key: AddToCollectionSheet.platformKey,
            formControlName: _platform,
            label: l10n.addToCollectionPlatformLabel,
            hint: l10n.addToCollectionPlatformHint,
            readOnly: busy,
            items: [
              for (final option in widget.options)
                BgeDropdownItem(
                  value: option.platformGame.id,
                  label: option.platformGame.platformName,
                ),
            ],
            validationMessages: {
              ValidationMessage.required: (_) =>
                  l10n.addToCollectionPlatformRequired,
            },
          ),
          const BgeGap.md(),
          // A new platform is a new field, built from the medium the sheet
          // set without an event, so a menu open on the old platform's
          // mediums never offers them for the new one.
          KeyedSubtree(
            key: ValueKey<String?>(option?.platformGame.id),
            child: BgeDropdownField<GameMedium>(
              key: AddToCollectionSheet.mediumKey,
              formControlName: _medium,
              label: l10n.addToCollectionMediumLabel,
              hint: l10n.addToCollectionMediumHint,
              // Nothing to offer until a platform is chosen, and nothing to
              // choose between when it has one medium free (#797).
              readOnly:
                  busy || option == null || option.freeMediums.length == 1,
              items: [
                // In the order the enum gives, whatever the set's.
                for (final medium in GameMedium.values)
                  if (option?.freeMediums.contains(medium) ?? false)
                    BgeDropdownItem(
                      value: medium,
                      label: mediumLabel(l10n, medium),
                    ),
              ],
              onPicked: (_) => setState(() {
                _userPickedMedium = true;
                _setMediumFor = null;
              }),
              validationMessages: {
                ValidationMessage.required: (_) =>
                    l10n.addToCollectionMediumRequired,
              },
            ),
          ),
          // Outside the keyed subtree, so a new platform doesn't remount it
          // and its live region says the change.
          if (_setMediumFor != null)
            BgeFieldNote<GameMedium>(
              formControlName: _medium,
              textKey: AddToCollectionSheet.mediumSetKey,
              noteFor: (medium) {
                final platform = _setMediumFor;
                if (medium == null || platform == null) return null;
                return l10n.addToCollectionMediumSet(
                  mediumLabel(l10n, medium),
                  platform,
                );
              },
            ),
          // A full entry's line says what is owned.
          if (existing != null && !full) ...[
            const BgeGap.sm(),
            _ExistingNote(have: state.owned, medium: existing.medium),
          ],
          const BgeGap.md(),
          CollectionQuantityField(
            formControlName: _quantity,
            max: _roomFor(state.owned),
            readOnly: busy || full,
            fieldKey: AddToCollectionSheet.quantityKey,
            decreaseKey: AddToCollectionSheet.quantityDecreaseKey,
            increaseKey: AddToCollectionSheet.quantityIncreaseKey,
            label: l10n.addToCollectionQuantityLabel,
            validationMessages: {
              _quantityInvalid: (_) => l10n.addToCollectionQuantityInvalid,
              _quantityTooMany: (room) => l10n.addToCollectionQuantityTooMany(
                room as int,
                GameCollectionRepository.maxCopies,
              ),
              _quantityFull: (_) => l10n.addToCollectionCopiesFull(
                state.owned,
                GameCollectionRepository.maxCopies,
              ),
            },
          ),
          // Always in its place, drawing nothing unless full: a sibling that
          // came as the note above went would have the field built anew
          // between them, and lose its focus.
          _FullNote(owned: state.owned),
          const BgeGap.md(),
          CollectionRatingField(
            formControlName: _rating,
            fieldKey: AddToCollectionSheet.ratingKey,
            busy: busy,
          ),
          const BgeGap.md(),
          BgeTextField(
            key: AddToCollectionSheet.commentKey,
            formControlName: _comment,
            label: l10n.addToCollectionCommentLabel,
            readOnly: busy,
            textInputAction: TextInputAction.done,
            minLines: 1,
            maxLines: 4,
            onSubmitted: _submit,
          ),
          const BgeGap.lg(),
          BgeFormActions(
            failure: state.status == AddToCollectionStatus.failed
                ? BgeFormFailure(
                    title: l10n.addToCollectionFailedTitle,
                    message: l10n.addToCollectionFailedBody,
                  )
                : null,
            action: BgeSubmitButton(
              key: AddToCollectionSheet.submitKey,
              label: l10n.addToCollectionSubmit,
              progressLabel: l10n.addToCollectionInProgress,
              submitting: busy,
              onPressed: _submit,
            ),
          ),
        ],
      ),
    );
  }
}

/// How many copies on the chosen [medium] are already in the collection, and,
/// while the copies typed are a number, what the add makes.
///
/// It says the copies the form counts ([AddToCollectionState.owned]), which
/// after a refusal can be newer than the entry read, so it never contradicts
/// the copies field's own error.
class _ExistingNote extends StatelessWidget {
  const _ExistingNote({required this.have, required this.medium});

  final int have;
  final GameMedium medium;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final haveText = switch (medium) {
      GameMedium.physical => l10n.addToCollectionHavePhysical(have),
      GameMedium.digital => l10n.addToCollectionHaveDigital(have),
    };

    return ReactiveValueListenableBuilder<String>(
      formControlName: _AddToCollectionSheetState._quantity,
      builder: (context, control, _) {
        final adding = CollectionQuantityField.parseCopies(control.value);
        // A total past the most an entry owns is the field's error to say.
        final makes =
            adding == null || adding > _AddToCollectionSheetState._roomFor(have)
            ? null
            : l10n.addToCollectionMakes(adding, have + adding);
        // Its own node, so the sentence is announced whole when it changes.
        return Semantics(
          key: AddToCollectionSheet.existingKey,
          container: true,
          liveRegion: true,
          child: Text(makes == null ? haveText : '$haveText $makes'),
        );
      },
    );
  }
}

/// Why no copy can be added to a full entry, under the copies field, until a
/// refused submit makes it the field's error. Nothing while there is room for
/// one past those [owned].
class _FullNote extends StatelessWidget {
  const _FullNote({required this.owned});

  final int owned;

  @override
  Widget build(BuildContext context) {
    final full = _AddToCollectionSheetState._roomFor(owned) == 0;
    final message = GameCollectionLocalizations.of(
      context,
    ).addToCollectionCopiesFull(owned, GameCollectionRepository.maxCopies);

    return ReactiveStatusListenableBuilder(
      formControlName: _AddToCollectionSheetState._quantity,
      builder: (context, control, _) => BgeFieldNote<String>(
        formControlName: _AddToCollectionSheetState._quantity,
        textKey: AddToCollectionSheet.fullKey,
        noteFor: (_) =>
            !full || control.hasError(_AddToCollectionSheetState._quantityFull)
            ? null
            : message,
      ),
    );
  }
}
