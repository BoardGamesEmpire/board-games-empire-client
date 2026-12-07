import 'package:flutter/material.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The banner that says the session's friendships couldn't be read, with its
/// retry, while [shows] (#1213, #1212). [message] says what that leaves the
/// screen without: the Friends screen's list may be out of date, and Find
/// people can't say where the user stands with anyone, or, once it could,
/// may be saying it out of date.
///
/// Its retry stays, busy, through a read the user asked for ([retrying],
/// #607). Once the banner goes, as such a read lands, focus on that retry
/// goes to the page's [heading], which is no Tab stop: left to the
/// framework, it is lost, or lands on whatever the page focused before, such
/// as a row's action, where a second Enter would press it.
///
/// Built on every build, empty while it doesn't show, so that it is still
/// there to hand that focus on.
class FriendsReadBanner extends StatefulWidget {
  const FriendsReadBanner({
    required this.bannerKey,
    required this.retryKey,
    required this.message,
    required this.shows,
    required this.retrying,
    required this.onRetry,
    required this.heading,
    super.key,
  });

  /// The keys of the banner and of its retry, for a screen's tests to find
  /// them by.
  final Key bannerKey;
  final Key retryKey;

  final String message;
  final bool shows;
  final bool retrying;
  final VoidCallback onRetry;
  final FocusNode heading;

  @override
  State<FriendsReadBanner> createState() => _FriendsReadBannerState();
}

class _FriendsReadBannerState extends State<FriendsReadBanner> {
  @override
  void didUpdateWidget(FriendsReadBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.shows || widget.shows) return;
    // Still built: this build takes it away.
    final control = FocusManager.instance.primaryFocus?.context;
    if (control == null ||
        !control.mounted ||
        control.findAncestorWidgetOfExactType<BgeRefreshBanner>() == null) {
      return;
    }
    handFocusOnAfterFrame(context, to: () => widget.heading);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.shows) return const SizedBox.shrink();
    final l10n = FriendsLocalizations.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: BgeTokens.of(context).spaceMd),
      child: BgeRefreshBanner(
        key: widget.bannerKey,
        retryKey: widget.retryKey,
        failedMessage: widget.message,
        inProgressLabel: l10n.friendsRefreshing,
        retryLabel: l10n.friendsRetry,
        refreshing: widget.retrying,
        onRetry: widget.onRetry,
      ),
    );
  }
}
