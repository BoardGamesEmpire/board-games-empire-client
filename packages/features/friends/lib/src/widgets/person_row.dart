import 'package:flutter/material.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One person on a list of people, with what can be done about your
/// friendship with them (#1213, #1212): their avatar, their name, their
/// username under it where a display name is shown, an optional [status]
/// line, and [actions] under that.
///
/// Outlined as a record's row is (`BgeOutlinedRow`, #647). The name, the
/// username and the status are one semantics node; the avatar, which only
/// repeats the name, stays out of it, as on a household's member rows.
///
/// Every action on a friendship is a direct write, so the caller wraps each
/// one in `BgeOnlineOnly(showNote: false)`, keyed by what it does, and this
/// row says why once, under them, while offline (#49).
///
/// [busy] shows a small spinner beside the name, which says so to a screen
/// reader, while an action on the row waits for the server. The actions stay
/// where they are: a control hidden mid-action would lose the user's place.
/// The caller keeps the one pressed enabled and ignoring presses
/// (`BgeInertButton`), and disables the others (STYLE_GUIDE §5).
class PersonRow extends StatelessWidget {
  const PersonRow({
    required this.person,
    this.status,
    this.actions = const [],
    this.busy = false,
    super.key,
  });

  final UserSummary person;

  /// Where you stand with them, such as "Friend request sent". Null for
  /// none.
  final String? status;

  /// The buttons for what can be done, in a wrap under the name.
  final List<Widget> actions;

  /// An action on the row is waiting for the server.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final status = this.status;
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    return BgeOutlinedRow(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spaceMd,
          vertical: tokens.spaceSm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spaceSm,
          children: [
            Row(
              children: [
                BgeAvatar(initials: personInitials(person.label)),
                const BgeGap.md(axis: Axis.horizontal),
                Expanded(
                  child: MergeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(person.label, style: theme.textTheme.bodyLarge),
                        if (person.displayName != null)
                          Text(person.username, style: secondary),
                        if (status != null)
                          Text(status, style: theme.textTheme.bodyMedium),
                      ],
                    ),
                  ),
                ),
                if (busy) ...[
                  const BgeGap.sm(axis: Axis.horizontal),
                  const _BusyIndicator(),
                ],
              ],
            ),
            if (actions.isNotEmpty)
              Wrap(
                spacing: tokens.spaceSm,
                runSpacing: tokens.spaceSm,
                children: actions,
              ),
            // Only offline: online it would still take the Column's gap.
            if (actions.isNotEmpty && BgeConnectivityScope.offlineOf(context))
              const BgeOnlineOnlyNote(),
          ],
        ),
      ),
    );
  }
}

/// A row's spinner while an action on it waits, announced in words.
class _BusyIndicator extends StatelessWidget {
  const _BusyIndicator();

  @override
  Widget build(BuildContext context) => Semantics(
    label: FriendsLocalizations.of(context).friendsRowBusy,
    liveRegion: true,
    child: ExcludeSemantics(
      child: SizedBox.square(
        dimension: BgeTokens.of(context).spaceLg,
        child: const CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}
