import 'package:equatable/equatable.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/partial_date_field.dart';
import 'package:game_collection/src/copies/removal_reason_label.dart';
import 'package:game_collection/src/values/partial_date_format.dart';
import 'package:models/domain.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// What a removal takes out of the collection (#1134): one copy of a game, or
/// the game with every copy of it.
final class RemovalSubject extends Equatable {
  /// The whole game: every one of the [copies] owned of it. This device can
  /// hold fewer, which were [acquired] then, each as far as it is known.
  RemovalSubject.game({
    required this.title,
    required this.copies,
    required Iterable<PartialDate?> acquired,
  }) : isCopy = false,
       isOnly = false,
       acquiredOn = acquired.nonNulls.fold(
         null,
         (latest, date) =>
             latest == null || date.firstDay.isAfter(latest.firstDay)
             ? date
             : latest,
       );

  /// One copy of it, and whether it is the only one, so that the game goes too.
  const RemovalSubject.copy({
    required this.title,
    required this.acquiredOn,
    required this.isOnly,
  }) : isCopy = true,
       copies = 1;

  /// The game's title.
  final String title;

  /// How many copies it takes.
  final int copies;

  final bool isCopy;

  /// Whether it is the one copy owned.
  final bool isOnly;

  /// When the copy was acquired, or the latest such date of the game's copies.
  /// Null where none is known.
  final PartialDate? acquiredOn;

  @override
  List<Object?> get props => [title, copies, isCopy, isOnly, acquiredOn];
}

/// What the user said of a removal they confirmed (#1134).
final class RemovalChoice extends Equatable {
  const RemovalChoice({
    required this.removedOn,
    this.reason,
    this.removedOnAssumed = false,
  });

  /// Why it left, or null for no reason given.
  final GameRemovalReason? reason;

  /// When it left, as exactly as the user knows.
  final PartialDate removedOn;

  /// Whether [removedOn] is today, where the dialog started, so that nobody
  /// chose it. False where it started later, at the date of an acquisition:
  /// today is then no date for the removal.
  final bool removedOnAssumed;

  @override
  List<Object?> get props => [reason, removedOn, removedOnAssumed];
}

/// Asks whether to remove what [subjectOf] reads off [bloc], why it left and
/// when (#46, #264, #1134), over [context].
///
/// Resolves to what was said on the confirm button, and to null on Cancel, the
/// barrier and the back gesture, or where another route is up already.
///
/// What it says and checks follows [bloc] while it is open, save its title:
/// the question as it opened, which names it on every platform (#762). The
/// date starts at [today], or where what goes was acquired later than that,
/// then, and is checked against [latestToday] as any date of a copy's is
/// (`GameCollectionRepository.latestToday`).
Future<RemovalChoice?> showRemoveFromCollectionDialog<S>(
  BuildContext context, {
  required StateStreamable<S> bloc,
  required RemovalSubject Function(S state) subjectOf,
  required PartialDate today,
  required PartialDate Function() latestToday,
}) async {
  // A second press before the first one's dialog is up.
  if (anyRouteOver(context)) return null;
  final title = _removalTitle(
    GameCollectionLocalizations.of(context),
    subjectOf(bloc.state),
  );
  return showBgeDialog<RemovalChoice>(
    context,
    semanticLabel: title,
    builder: (_) => BlocSelector<StateStreamable<S>, S, RemovalSubject>(
      bloc: bloc,
      selector: subjectOf,
      builder: (_, subject) => RemoveFromCollectionDialog(
        title: title,
        subject: subject,
        today: today,
        latestToday: latestToday,
      ),
    ),
  );
}

/// What the dialog asks, as its title says it and as its route is named
/// (#762).
String _removalTitle(
  GameCollectionLocalizations l10n,
  RemovalSubject subject,
) => subject.isCopy
    ? l10n.removeCopyTitle
    : l10n.removeFromCollectionTitle(subject.title);

/// The dialog behind [showRemoveFromCollectionDialog].
///
/// It says what removal means. For the game, the entry says the user no longer
/// owns it, and its plays, rating and comment are kept for if it is added
/// again; and where they own several copies, that it takes every one. For the
/// only copy, that the game goes with it. For one copy of several there is no
/// more to say than the question.
///
/// What it takes can change while it is open, as another device adds or removes
/// a copy. It then says so, and a screen reader hears that alone.
///
/// Then it asks why, which can be left out, and when. The date can't be before
/// what goes was acquired, as the server has it: for the game, before any of
/// the copies this device holds. It is refused here, at its field, since a
/// copy's removal that the server refuses is stuck with its date.
///
/// It scrolls, since at 2x text it can outgrow a phone's height, and so can the
/// room a keyboard leaves it.
class RemoveFromCollectionDialog extends StatefulWidget {
  const RemoveFromCollectionDialog({
    required this.title,
    required this.subject,
    required this.today,
    required this.latestToday,
    super.key,
  });

  static const Key confirmKey = Key('collection_remove.confirm');
  static const Key cancelKey = Key('collection_remove.cancel');
  static const Key reasonKey = Key('collection_remove.reason');

  /// The name of the date's group, which its fields' keys are made from.
  static const String removedOn = 'removedOn';

  /// What it asks, as it shows it and is named: the question as it opened,
  /// which stays as [subject] changes (#762).
  final String title;

  final RemovalSubject subject;

  /// The day the date starts at, read once.
  final PartialDate today;

  /// The last day the date can be on.
  final PartialDate Function() latestToday;

  @override
  State<RemoveFromCollectionDialog> createState() =>
      _RemoveFromCollectionDialogState();
}

class _RemoveFromCollectionDialogState
    extends State<RemoveFromCollectionDialog> {
  static const String _reason = 'reason';

  /// The date it started at.
  late final PartialDate _start;

  late final PartialDateControl _removedOn;
  late final FormGroup _form;

  /// Whether what it takes has changed since it opened, and so is news. Until
  /// then a screen reader reads that with the rest of the dialog.
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    final acquiredOn = widget.subject.acquiredOn;
    _start = acquiredOn != null && widget.today.endsBefore(acquiredOn)
        ? acquiredOn
        : widget.today;
    _removedOn = PartialDateControl(
      initial: _start,
      latest: widget.latestToday,
      notBefore: () => widget.subject.acquiredOn,
    );
    _form = FormGroup({
      _reason: FormControl<GameRemovalReason>(),
      RemoveFromCollectionDialog.removedOn: _removedOn.group,
    });
  }

  @override
  void didUpdateWidget(RemoveFromCollectionDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    final subject = widget.subject;
    final was = oldWidget.subject;
    if (subject.isOnly != was.isOnly || subject.copies != was.copies) {
      _changed = true;
    }
    if (subject.acquiredOn != was.acquiredOn) _removedOn.check();
  }

  @override
  void dispose() {
    _form.dispose();
    super.dispose();
  }

  /// Closes the dialog, and only it: a second press finds it on its way out.
  void _close([RemovalChoice? choice]) {
    if (!(ModalRoute.isCurrentOf(context) ?? true)) return;
    Navigator.of(context).pop(choice);
  }

  void _remove() {
    // A day refused as one that hasn't come can have come since.
    _removedOn.check();
    if (!_form.valid) return _form.rejectSubmit();
    // A valid date that can't be unknown is one.
    final removedOn = _removedOn.value!;
    _close(
      RemovalChoice(
        reason: _form.control(_reason).value as GameRemovalReason?,
        removedOn: removedOn,
        removedOnAssumed: removedOn == _start && _start == widget.today,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);
    final subject = widget.subject;
    final takes = _takes(l10n);
    final title = widget.title;

    return ReactiveForm(
      formGroup: _form,
      child: AlertDialog(
        scrollable: true,
        semanticLabel: title,
        title: Text(title),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!subject.isCopy) ...[
              Text(l10n.removeFromCollectionBody),
              const BgeGap.sm(),
            ],
            // A node of its own, so what changes is heard alone.
            if (takes != null) ...[
              Semantics(
                container: true,
                liveRegion: _changed,
                child: Text(takes),
              ),
              const BgeGap.sm(),
            ],
            if (!subject.isCopy || takes != null) const BgeGap.sm(),
            BgeDropdownField<GameRemovalReason?>(
              key: RemoveFromCollectionDialog.reasonKey,
              formControlName: _reason,
              label: l10n.removalReasonLabel,
              items: [
                BgeDropdownItem(value: null, label: l10n.removalReasonNone),
                for (final reason in GameRemovalReason.values)
                  BgeDropdownItem(
                    value: reason,
                    label: removalReasonLabel(l10n, reason),
                  ),
              ],
            ),
            const BgeGap.md(),
            PartialDateField(
              name: RemoveFromCollectionDialog.removedOn,
              labels: PartialDateLabels(
                precision: l10n.removalDateLabel,
                year: l10n.removalDateYearLabel,
                month: l10n.removalDateMonthLabel,
                day: l10n.removalDateDayLabel,
              ),
              canBeUnknown: false,
              messages: {
                PartialDateErrors.tooEarly: (_) => _tooEarly(l10n),
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            key: RemoveFromCollectionDialog.cancelKey,
            onPressed: _close,
            child: Text(l10n.removeFromCollectionCancel),
          ),
          TextButton(
            key: RemoveFromCollectionDialog.confirmKey,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: _remove,
            child: Text(l10n.removeFromCollectionConfirm),
          ),
        ],
      ),
    );
  }

  /// What the removal takes besides what its title says, or null for nothing.
  String? _takes(GameCollectionLocalizations l10n) {
    final subject = widget.subject;
    if (!subject.isCopy) {
      return subject.copies > 1 || _changed
          ? l10n.removeFromCollectionCopies(subject.copies)
          : null;
    }
    if (subject.isOnly) return l10n.removeCopyOnlyBody(subject.title);
    return _changed ? l10n.removeCopyStaysBody(subject.title) : null;
  }

  /// Why the date is too early: it is before this.
  String _tooEarly(GameCollectionLocalizations l10n) {
    final acquiredOn = widget.subject.acquiredOn;
    final date = acquiredOn == null
        ? ''
        : spokenPartialDate(acquiredOn, l10n.localeName);
    return widget.subject.isCopy
        ? l10n.removalDateBeforeCopy(date)
        : l10n.removalDateBeforeAnyCopy(date);
  }
}
