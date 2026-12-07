import 'package:flutter/material.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/widgets/friend_outcome_message.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';

/// How the latest action on a friendship went, with its Dismiss (#1213,
/// #1212): [verb] on the friendship with [person], answered with [result],
/// as [me], the signed-in user.
///
/// Its tone follows the answer: success for one the server took, warning for
/// a refusal, error for no answer. A live region, so it is heard as it
/// arrives: the caller builds a new one for each answer, so that one which
/// says what the last said is still heard.
class FriendOutcomeBanner extends StatelessWidget {
  const FriendOutcomeBanner({
    required this.bannerKey,
    required this.verb,
    required this.person,
    required this.result,
    required this.me,
    required this.dismissFocus,
    required this.onDismiss,
    super.key,
  });

  /// The key of the banner itself, for a screen's tests to find it by.
  final Key bannerKey;

  final FriendVerb verb;
  final UserSummary person;
  final FriendActionResult result;
  final String me;

  /// On the Dismiss: the screen's, so that focus on it outlasts the banner
  /// a new answer replaces it with.
  final FocusNode dismissFocus;

  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);

    return BgeInlineBanner(
      key: bannerKey,
      tone: switch (result) {
        FriendActionDone() => BgeBannerTone.success,
        FriendActionRefused() => BgeBannerTone.warning,
        FriendActionUnclear() || FriendActionFailed() => BgeBannerTone.error,
      },
      message: friendOutcomeMessage(
        l10n,
        verb: verb,
        result: result,
        me: me,
        person: person,
      ),
      action: TextButton(
        focusNode: dismissFocus,
        onPressed: onDismiss,
        child: Text(l10n.friendsDismiss),
      ),
    );
  }
}
