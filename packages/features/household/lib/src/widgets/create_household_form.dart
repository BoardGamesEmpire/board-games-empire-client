import 'dart:async';

import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/widgets/household_reach_copy.dart';
import 'package:household/src/widgets/household_reach_options.dart';
import 'package:models/domain.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The create-household form: a required name, an optional description, and
/// who can see the household (#123), Members only until the user chooses
/// otherwise. Creating a household is a queued write, so nothing here waits
/// for a connection.
///
/// Owns its [FormGroup] (reactive_forms, per the project's form convention —
/// one `valueChanges` subscription, for [onEdited]; everything else is
/// derived synchronously and validated at submit). Calls [onSubmit] with the
/// field values when valid, otherwise marks the controls touched so
/// validation messages show.
///
/// Accessibility: each field carries a visible label via [InputDecoration]
/// (which the framework also exposes to screen readers as the field's
/// accessible name); the name field advances to the description with the
/// keyboard's "next" action, and the description's "done" action submits.
///
/// The in-flight treatment comes from [BgeSubmitButton] (#165). It used to be
/// hand-rolled here, copied from `ServerAddForm` — which is how #163's
/// overflow reached two screens instead of one. The button is disabled but
/// **keeps an accessible name**, swapping the submit label for a localized
/// progress label rather than leaving a bare spinner, inside a live region so
/// assistive tech announces the change instead of only exposing it on next
/// focus. All of that now lives in one widget.
///
/// The fields go read-only while submitting: their values were captured at
/// submit, so edits during the send would be silently discarded, and read-only
/// also tears down the input connection, which closes the keyboard submit path
/// while in flight. The reach options go read-only with them: they stay in the
/// focus order and ignore a change.
class CreateHouseholdForm extends StatefulWidget {
  const CreateHouseholdForm({
    required this.onSubmit,
    this.submitting = false,
    this.failure,
    this.onEdited,
    super.key,
  });

  /// Invoked with validated values. `description` is `null` when blank.
  final void Function({
    required String name,
    required Reach reach,
    String? description,
  })
  onSubmit;

  /// When true, the fields are read-only and the submit button is disabled
  /// and shows the localized progress label with a spinner.
  final bool submitting;

  /// The failure of the last submit, shown directly above the submit button.
  /// The screen supplies it, since the screen is what knows the outcome.
  final BgeFormFailure? failure;

  /// Invoked on every value change, so the caller can retire an error banner
  /// that describes the value being replaced.
  ///
  /// Every change, not just the first after a failure: the form has no view
  /// of the submission state. The caller filters — its bloc drops the event
  /// unless a failure is actually showing — which keeps form and bloc
  /// knowledge apart at the cost of a no-op event per keystroke.
  final VoidCallback? onEdited;

  /// Stable finder keys for widget tests.
  static const Key nameFieldKey = Key('create_household.name');
  static const Key descriptionFieldKey = Key('create_household.description');
  static const Key submitButtonKey = Key('create_household.submit');

  /// Per-rung key: `create_household.reach_<name>`.
  static Key reachOptionKey(Reach reach) =>
      HouseholdReachOptions.optionKey(_reachKeyPrefix, reach);

  static const String _reachKeyPrefix = 'create_household.reach';

  @override
  State<CreateHouseholdForm> createState() => _CreateHouseholdFormState();
}

class _CreateHouseholdFormState extends State<CreateHouseholdForm> {
  final FormGroup _form = FormGroup({
    'name': FormControl<String>(
      // The server accepts a blank name (backend#884), so this validator
      // is the only guard.
      validators: [Validators.required],
    ),
    'description': FormControl<String>(),
    // Members only until the user chooses otherwise (#123).
    'reach': FormControl<Reach>(value: Reach.private),
  });

  StreamSubscription<Object?>? _editSubscription;

  @override
  void initState() {
    super.initState();
    // A stream subscription rather than an `onChanged`: BgeTextField exposes
    // none, and the control is the thing that actually changes.
    _editSubscription = _form.valueChanges.listen((_) {
      if (mounted) widget.onEdited?.call();
    });
  }

  @override
  void dispose() {
    unawaited(_editSubscription?.cancel());
    _form.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.submitting) return;
    if (!_form.valid) {
      _form.rejectSubmit();
      return;
    }
    final name = (_form.control('name').value as String?)?.trim() ?? '';
    final rawDescription = (_form.control('description').value as String?)
        ?.trim();
    widget.onSubmit(
      name: name,
      description: (rawDescription == null || rawDescription.isEmpty)
          ? null
          : rawDescription,
      // No option hands back null here: none leaves it as it is.
      reach: _form.control('reach').value as Reach? ?? Reach.private,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    return ReactiveForm(
      formGroup: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          BgeTextField(
            key: CreateHouseholdForm.nameFieldKey,
            formControlName: 'name',
            label: l10n.createHouseholdNameLabel,
            readOnly: widget.submitting,
            validationMessages: {
              ValidationMessage.required: (_) =>
                  l10n.createHouseholdNameRequired,
            },
          ),
          const BgeGap.md(),
          BgeTextField(
            key: CreateHouseholdForm.descriptionFieldKey,
            formControlName: 'description',
            label: l10n.createHouseholdDescriptionLabel,
            readOnly: widget.submitting,
            textInputAction: TextInputAction.done,
            minLines: 1,
            maxLines: 3,
            onSubmitted: _submit,
          ),
          const BgeGap.lg(),
          Text(l10n.householdReachHeading, style: theme.textTheme.titleMedium),
          const BgeGap.sm(),
          ReactiveValueListenableBuilder<Reach>(
            formControlName: 'reach',
            builder: (context, control, _) => HouseholdReachOptions(
              keyPrefix: CreateHouseholdForm._reachKeyPrefix,
              value: control.value,
              offered: householdReachesOffered,
              copy: (reach) => householdReachCopy(l10n, reach),
              readOnly: widget.submitting,
              onChanged: (reach) => control.value = reach,
            ),
          ),
          const BgeGap.lg(),
          BgeFormActions(
            failure: widget.failure,
            action: BgeSubmitButton(
              key: CreateHouseholdForm.submitButtonKey,
              label: l10n.createHouseholdSubmit,
              progressLabel: l10n.createHouseholdInProgress,
              submitting: widget.submitting,
              onPressed: _submit,
            ),
          ),
        ],
      ),
    );
  }
}
