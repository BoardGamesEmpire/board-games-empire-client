import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:ui/ui.dart';

/// Asks before an action, and answers whether the user confirmed it: a
/// member's removal or transfer (#480, #478), leaving (#479), or deleting
/// the household (#477). [destructive] colours the confirm button as an
/// error.
///
/// [cancelFirst] gives Cancel the focus as the dialog opens, so that Enter
/// answers no: the safe default for deleting (#477). Otherwise no button has
/// the focus until the user moves it.
Future<bool> confirmHouseholdAction(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  required Key confirmKey,
  required bool destructive,
  bool cancelFirst = false,
}) async {
  final l10n = HouseholdLocalizations.of(context);
  final confirmed = await showBgeDialog<bool>(
    context,
    semanticLabel: title,
    builder: (dialogContext) => AlertDialog(
      // At 2.0 text the title and body can outgrow a phone's height.
      scrollable: true,
      semanticLabel: title,
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
          autofocus: cancelFirst,
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.householdMemberCancel),
        ),
        TextButton(
          key: confirmKey,
          style: destructive
              ? TextButton.styleFrom(
                  foregroundColor: Theme.of(dialogContext).colorScheme.error,
                )
              : null,
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// A busy control's icon: a spinner the size of the icon it replaces, silent
/// to a screen reader because the control's label says what is running
/// (#607). The member menu's (#480), and the Leave (#479) and Delete (#477)
/// rows'.
class HouseholdBusyIconSpinner extends StatelessWidget {
  const HouseholdBusyIconSpinner({super.key});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: IconTheme.of(context).size,
      child: const CircularProgressIndicator(strokeWidth: 2),
    ),
  );
}
