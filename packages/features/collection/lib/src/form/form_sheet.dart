import 'package:flutter/material.dart';
import 'package:ui/ui.dart';

/// Opens [sheet], a form, as a pop-up over [context] (#1134): the copy's form
/// and a rating change's. [label], the heading it shows, names it to a screen
/// reader on every platform (#762).
///
/// A sheet in a compact window and a dialog in a wider one, on the root
/// navigator either way. The form pads itself by the keyboard's height, and
/// as a dialog, where no drag handle is above its heading, at its top too.
Future<void> showFormSheet(
  BuildContext context, {
  required String label,
  required Widget sheet,
}) => showBgePopup<void>(
  context,
  semanticLabel: label,
  builder: (_) => sheet,
);

/// Closes the sheet round [child] once [landed] says what it was for is done:
/// at once, or where something covers the sheet, once that has gone. A sheet on
/// its way out is still mounted, and is left to it: pop takes whichever route
/// is on top.
class ClosesOnceLanded extends StatefulWidget {
  const ClosesOnceLanded({
    required this.landed,
    required this.child,
    super.key,
  });

  final bool landed;
  final Widget child;

  @override
  State<ClosesOnceLanded> createState() => _ClosesOnceLandedState();
}

class _ClosesOnceLandedState extends State<ClosesOnceLanded> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _closeIfLanded();
  }

  @override
  void didUpdateWidget(ClosesOnceLanded oldWidget) {
    super.didUpdateWidget(oldWidget);
    _closeIfLanded();
  }

  void _closeIfLanded() {
    if (!widget.landed) return;
    // Not while the tree is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Where the sheet is covered, asking leaves a dependency, by which this
      // hears of what covers it going.
      if (!mounted || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      Navigator.of(context).pop();
    }, debugLabel: 'FormSheet.close');
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
