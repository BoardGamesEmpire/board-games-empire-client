import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_event.dart';
import 'package:household/src/screens/household_detail_screen.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// No readable household at this id — see [HouseholdDetailScreen].
class HouseholdNotFoundPage extends StatelessWidget {
  const HouseholdNotFoundPage({
    this.onBack,
    this.refreshFailed = false,
    this.refreshing = false,
    this.canRetry = false,
    super.key,
  });

  final void Function(BuildContext context)? onBack;

  /// Whether a retry can be offered. This is the surface where it is worth
  /// the most (#300): a household absent from a cache whose last pass failed
  /// may well be on the server, so asking again can change what is on screen
  /// rather than only how fresh it is.
  ///
  /// Once the pass reports `running`, the bloc stops asserting an absence
  /// no pass has confirmed, and this page gives way to the spinner, which
  /// is the feedback. An absence an earlier pass confirmed stays on this
  /// page through the pass, so the banner narrates it — see [refreshing].
  final bool canRetry;

  /// The last pass to finish failed, so the absence is unverified or may be
  /// out of date. The screen says both things: we could not find it, and we
  /// could not check.
  final bool refreshFailed;

  /// A pass the user asked for is running. The banner shows while this or
  /// [refreshFailed] holds, as it does over the household: in-progress
  /// copy, and a retry that is disabled but keeps its place and its name,
  /// so a press is answered and a second one is not invited.
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final theme = Theme.of(context);
    final back = onBack;

    return BgePage(
      title: Text(l10n.householdListTitle),
      width: BgePageWidth.pane,
      centerVertically: true,
      child: Column(
        key: HouseholdDetailScreen.notFoundKey,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (refreshFailed || refreshing) ...[
            householdRefreshBanner(
              context,
              canRetry: canRetry,
              refreshing: refreshing,
            ),
            const BgeGap.lg(),
          ],
          Text(
            l10n.householdDetailNotFoundTitle,
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const BgeGap.sm(),
          Text(
            l10n.householdDetailNotFoundBody,
            style: theme.textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
          // The app bar's back button does the same thing. This one is here
          // because leaving is the likely intent on this surface.
          if (back != null) ...[
            const BgeGap.lg(),
            FilledButton.icon(
              key: HouseholdDetailScreen.notFoundBackKey,
              onPressed: () => back(context),
              icon: const Icon(Icons.groups_outlined),
              label: Text(l10n.householdDetailNotFoundAction),
            ),
          ],
        ],
      ),
    );
  }
}

/// This screen's half of the shared refresh banner (#300): its own copy and
/// key, and a press routed to its own bloc.
///
/// [canRetry] is threaded down rather than the callback itself, because
/// the dispatch needs a context under the [BlocProvider] — which the
/// reserved-`create` path deliberately does not have.
Widget householdRefreshBanner(
  BuildContext context, {
  required bool canRetry,
  bool refreshing = false,
}) {
  final l10n = HouseholdLocalizations.of(context);
  return BgeRefreshBanner(
    key: HouseholdDetailScreen.refreshBannerKey,
    retryKey: HouseholdDetailScreen.refreshRetryKey,
    failedMessage: l10n.householdDetailRefreshFailed,
    inProgressLabel: l10n.householdRefreshInProgress,
    retryLabel: l10n.householdRefreshRetry,
    refreshing: refreshing,
    onRetry: canRetry
        ? () => context.read<HouseholdDetailBloc>().add(
            const HouseholdDetailRetryRequested(),
          )
        : null,
  );
}

/// A centred single message on an otherwise empty page.
class HouseholdMessagePage extends StatelessWidget {
  const HouseholdMessagePage({
    required this.title,
    required this.child,
    super.key,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => BgePage(
    title: Text(title),
    width: BgePageWidth.pane,
    centerVertically: true,
    child: child,
  );
}
