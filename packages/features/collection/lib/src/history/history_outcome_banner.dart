import 'package:flutter/material.dart';
import 'package:ui/ui.dart';

/// How a history page's last write went, at the page's foot (#1134): a copy's
/// page, and a rating history's. STYLE_GUIDE puts the outcome of a write on a
/// long list in the footer.
///
/// Keyed by [number] within, so each outcome is news to a screen reader, even
/// one like the last. Its Dismiss calls [onDismiss], which puts it away and
/// hands the focus back to what it answered.
class HistoryOutcomeBanner extends StatelessWidget {
  const HistoryOutcomeBanner({
    required this.number,
    required this.failed,
    required this.message,
    required this.dismissKey,
    required this.dismissLabel,
    required this.onDismiss,
    super.key,
  });

  /// Counts the page's outcomes.
  final int number;

  /// Whether the write didn't land.
  final bool failed;

  final String message;
  final Key dismissKey;
  final String dismissLabel;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => BgeInlineBanner(
    key: ValueKey<int>(number),
    tone: failed ? BgeBannerTone.error : BgeBannerTone.success,
    message: message,
    action: TextButton(
      key: dismissKey,
      onPressed: onDismiss,
      child: Text(dismissLabel),
    ),
  );
}
