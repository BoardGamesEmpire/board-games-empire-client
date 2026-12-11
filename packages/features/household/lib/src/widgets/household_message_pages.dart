import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/household_detail_bloc.dart';
import 'package:household/src/bloc/household_detail_event.dart';
import 'package:household/src/screens/household_detail_screen.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// No readable household at this id — see [HouseholdDetailScreen].
///
/// When it replaces a page that had focus, its heading takes focus (#743).
/// The page that went took the focused control with it, and the framework
/// would put focus back wherever the page's history says, which on a page
/// with nothing to go back to is nowhere. A page that had none, or that is
/// the first thing built, takes none: it does not start a focus of its own.
///
/// A departure (Leave, Delete) holds both screens on their last drawing, so
/// this page is never drawn as one goes, and the hand-off to the page
/// beneath is not disturbed.
class HouseholdNotFoundPage extends StatefulWidget {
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
  State<HouseholdNotFoundPage> createState() => _HouseholdNotFoundPageState();
}

class _HouseholdNotFoundPageState extends State<HouseholdNotFoundPage> {
  /// The heading. No Tab stop, so the next Tab goes on from the top of the
  /// page; it keeps its semantics, so a screen reader is told where focus is.
  final FocusNode _heading = FocusNode(
    debugLabel: 'household not found heading',
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    if (_replacedFocus()) {
      // After the frame that takes the old page away. Focus is free then if
      // it was on that page, and not if the user has moved it since, or if
      // the control that had it is still here.
      handFocusOnAfterFrame(context, to: () => _heading);
    }
  }

  @override
  void dispose() {
    _heading.dispose();
    super.dispose();
  }

  /// Whether the page this one replaces had focus on a control: the old page
  /// is still in the tree as this one is built, and so is its focus.
  bool _replacedFocus() {
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused is FocusScopeNode) return false;
    final page = FocusScope.of(context, createDependency: false);
    return page.descendants.contains(focused);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final back = widget.onBack;
    final refreshFailed = widget.refreshFailed;
    final refreshing = widget.refreshing;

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
              canRetry: widget.canRetry,
              refreshing: refreshing,
            ),
            const BgeGap.lg(),
          ],
          Focus(
            focusNode: _heading,
            child: BgeHeading(
              key: HouseholdDetailScreen.notFoundHeadingKey,
              l10n.householdDetailNotFoundTitle,
              headingLevel: 2,
              textAlign: TextAlign.center,
            ),
          ),
          const BgeGap.sm(),
          Text(
            l10n.householdDetailNotFoundBody,
            style: Theme.of(context).textTheme.bodyMedium,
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
