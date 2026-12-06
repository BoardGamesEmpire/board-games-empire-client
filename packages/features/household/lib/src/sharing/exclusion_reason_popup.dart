import 'dart:async';

import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Asks for the reason the excluded game [title] is kept out of the
/// household's game pool (#493): the member's own note, opening on the
/// [reason] it has.
///
/// Null when cancelled; otherwise the reason, trimmed, or '' to clear it.
/// See [ExclusionReasonPopup].
Future<String?> showExclusionReasonPopup(
  BuildContext context, {
  required String title,
  String? reason,
}) {
  final name = HouseholdLocalizations.of(
    context,
  ).householdExclusionReasonTitle(title);
  return showBgeDialog<String>(
    context,
    semanticLabel: name,
    builder: (_) => ExclusionReasonPopup(title: name, reason: reason),
  );
}

/// The reason pop-up's body (#493): one text field, counted as it is typed,
/// with Cancel and Save. Open it with [showExclusionReasonPopup].
///
/// - **The count** is of the reason as it will be saved, trimmed, and as the
///   server counts it (`serverStringLength`), so a character made of two
///   UTF-16 units counts once. It shows under the field against
///   [CollectionSharingRemoteDataSource.maxReasonLength], the only place
///   the limit is stated, so a screen reader hears it with the field, as
///   its hint, rather than as a line of its own that focus passes by.
/// - **Save** pops the reason trimmed; a blank field clears the reason. A
///   reason longer than the server keeps can't be saved: the store would
///   keep it, and the server would refuse it for good, so the field says so
///   and takes focus instead.
/// - **Cancel**, and a tap outside, keep the reason as it was.
///
/// The pop-up names its own route by [title], so a screen reader says
/// which game's reason it is.
class ExclusionReasonPopup extends StatefulWidget {
  const ExclusionReasonPopup({required this.title, this.reason, super.key});

  /// Key on the reason field.
  static const Key fieldKey = Key('exclusion_reason.field');

  /// Key on the count shown under the field.
  static const Key countKey = Key('exclusion_reason.count');

  /// Key on Cancel.
  static const Key cancelKey = Key('exclusion_reason.cancel');

  /// Key on Save.
  static const Key saveKey = Key('exclusion_reason.save');

  /// The pop-up's title, which names its route.
  final String title;

  /// The reason the game has, or null for none.
  final String? reason;

  @override
  State<ExclusionReasonPopup> createState() => _ExclusionReasonPopupState();
}

class _ExclusionReasonPopupState extends State<ExclusionReasonPopup> {
  late final FormGroup _form = FormGroup({
    _reason: FormControl<String>(
      value: widget.reason,
      validators: [Validators.delegate(_checkReason)],
    ),
  });

  late final StreamSubscription<Object?> _changes;

  /// How long the reason is, as it will be saved and as the server counts
  /// it.
  late int _length = _lengthOf(widget.reason);

  @override
  void initState() {
    super.initState();
    _changes = _form.control(_reason).valueChanges.listen((value) {
      final length = _lengthOf(value as String?);
      if (mounted && length != _length) setState(() => _length = length);
    });
  }

  @override
  void dispose() {
    unawaited(_changes.cancel());
    _form.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.valid) {
      _form.rejectSubmit();
      return;
    }
    final reason = _form.control(_reason).value as String?;
    Navigator.of(context).pop(reason?.trim() ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    const max = CollectionSharingRemoteDataSource.maxReasonLength;
    final count = l10n.householdExclusionReasonCount(_length, max);

    return ReactiveForm(
      formGroup: _form,
      child: AlertDialog(
        scrollable: true,
        // Named by its title, not the platform's "Alert" (#493).
        semanticLabel: widget.title,
        title: Text(widget.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The count is the field's hint, read with it on focus, where
            // a helper would be a node of its own that focus doesn't read.
            Semantics(
              hint: count,
              child: BgeTextField(
                key: ExclusionReasonPopup.fieldKey,
                formControlName: _reason,
                label: l10n.householdExclusionReasonLabel,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                minLines: 1,
                maxLines: 4,
                validationMessages: {
                  _reasonTooLong: (error) =>
                      l10n.householdExclusionReasonTooLong(error as int, max),
                },
              ),
            ),
            const BgeGap.xs(),
            // Shown once, and read only with the field. Its own line, so it
            // stays in sight while the field's error shows.
            ExcludeSemantics(
              child: Text(
                count,
                key: ExclusionReasonPopup.countKey,
                textAlign: TextAlign.end,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: ExclusionReasonPopup.cancelKey,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.householdExclusionReasonCancel),
          ),
          TextButton(
            key: ExclusionReasonPopup.saveKey,
            onPressed: _save,
            child: Text(l10n.householdExclusionReasonSave),
          ),
        ],
      ),
    );
  }
}

const _reason = 'reason';

/// On a reason longer than the server keeps; its value is the length.
const _reasonTooLong = 'reasonTooLong';

/// [text]'s length once trimmed, as the server counts it.
int _lengthOf(String? text) => serverStringLength(text?.trim() ?? '');

/// [_reasonTooLong] on a reason longer than
/// [CollectionSharingRemoteDataSource.maxReasonLength] once trimmed.
Map<String, dynamic>? _checkReason(AbstractControl<dynamic> control) {
  final length = _lengthOf(control.value as String?);
  return length > CollectionSharingRemoteDataSource.maxReasonLength
      ? {_reasonTooLong: length}
      : null;
}
