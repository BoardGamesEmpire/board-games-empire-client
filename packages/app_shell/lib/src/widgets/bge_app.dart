import 'dart:async';

import 'package:api_keys/api_keys.dart';
import 'package:app_shell/l10n/shell_localizations.dart';
import 'package:app_shell/src/admin/admin_section.dart';
import 'package:app_shell/src/bootstrap/app_bootstrap_cubit.dart';
import 'package:app_shell/src/bootstrap/app_bootstrap_state.dart';
import 'package:app_shell/src/data_export/export_label_resolvers.dart';
import 'package:app_shell/src/deep_links/deep_link_consumer.dart';
import 'package:app_shell/src/deep_links/deep_link_failure.dart';
import 'package:app_shell/src/deep_links/deep_link_handler.dart';
import 'package:app_shell/src/deep_links/deep_link_normalizer.dart';
import 'package:app_shell/src/deep_links/pending_deep_link_holder.dart';
import 'package:app_shell/src/i18n/active_locale.dart';
import 'package:app_shell/src/navigation/nav_destination.dart';
import 'package:app_shell/src/navigation/navigation_shell.dart';
import 'package:app_shell/src/notifications/notification_target_location.dart';
import 'package:app_shell/src/notifications/shell_notifications_bell.dart';
import 'package:app_shell/src/observability/feedback_uncaught_error_reporter.dart';
import 'package:app_shell/src/observability/shell_observability.dart';
import 'package:app_shell/src/router/app_router.dart';
import 'package:app_shell/src/screens/admin_dashboard_screen.dart';
import 'package:app_shell/src/screens/feedback_flow_screen.dart';
import 'package:app_shell/src/screens/home_menu_entry.dart';
import 'package:app_shell/src/screens/home_screen.dart';
import 'package:app_shell/src/screens/settings_screen.dart';
import 'package:app_shell/src/screens/splash_screen.dart';
import 'package:app_shell/src/servers/server_activation.dart';
import 'package:app_shell/src/servers/server_list_cubit.dart';
import 'package:app_shell/src/servers/servers_screen.dart';
import 'package:app_shell/src/settings/entries/api_keys_settings_entry.dart';
import 'package:app_shell/src/settings/entries/data_export_settings_entry.dart';
import 'package:app_shell/src/settings/entries/sign_in_methods_settings_entry.dart';
import 'package:app_shell/src/settings/locale_cubit.dart';
import 'package:app_shell/src/settings/settings_sections_builder.dart';
import 'package:app_shell/src/settings/theme_mode_cubit.dart';
import 'package:app_shell/src/widgets/auth_route_host.dart';
import 'package:app_shell/src/widgets/crash_report_prompt.dart';
import 'package:app_shell/src/widgets/database_recovery_notice.dart';
import 'package:app_shell/src/widgets/detached_rehydrate.dart';
import 'package:app_shell/src/widgets/feedback_review_screen.dart';
import 'package:app_shell/src/widgets/leave_after_save.dart';
import 'package:app_shell/src/widgets/offline_strip_host.dart';
import 'package:app_shell/src/widgets/ownership_once_refreshed.dart';
import 'package:app_shell/src/widgets/router_back_interceptor.dart';
import 'package:app_shell/src/widgets/session_rehydrate_trigger.dart';
import 'package:app_shell/src/widgets/session_sync_waiting.dart';
import 'package:app_shell/src/widgets/sign_out_flow.dart';
import 'package:auth/auth.dart';
import 'package:data_export/data_export.dart';
import 'package:data_gateway/data_gateway.dart';
import 'package:data_gateway/l10n/data_gateway_localizations.dart';
import 'package:di/di.dart'
    show DependencyContainerLookups, UserDataExportBundler;
import 'package:events/events.dart';
import 'package:events/l10n/events_localizations.dart';
import 'package:feedback/feedback.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:friends/friends.dart';
import 'package:game_catalog/game_catalog.dart';
import 'package:game_catalog/l10n/game_catalog_localizations.dart';
import 'package:game_collection/game_collection.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_filters/l10n/game_filters_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:household/household.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/portability.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart';
import 'package:interfaces/sync.dart';
import 'package:invites/invites.dart';
import 'package:language_picker/l10n/language_picker_localizations.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart' show AuthUser;
import 'package:network_interface/network_interface.dart';
import 'package:notifications/notifications.dart'
    show
        NotificationCountHost,
        NotificationTarget,
        NotificationsLocalizations,
        NotificationsScreen;
import 'package:observability/observability.dart';
import 'package:profile/profile.dart';
import 'package:server_onboarding/server_onboarding.dart';
import 'package:server_settings/server_settings.dart';
import 'package:sync_queue/l10n/sync_localizations.dart';
import 'package:sync_queue/sync_queue.dart';
import 'package:ui/ui.dart'
    show
        BgeConnectivityScope,
        BgeImageLoader,
        BgeImageSource,
        BgeLoadingState,
        BgePage,
        BgeSnackBars,
        UnverifiedSessionBanner;
import 'package:ui_tokens/ui_tokens.dart';
import 'package:user_search/l10n/user_search_localizations.dart';

/// The feature single delegates (#36 / #37 / #107): app_shell owns the feature
/// route wiring, so it also registers them, which keeps app entry points thin.
///
/// Public so a platform package's test can build the same set [BgeApp] does
/// and prove its exporters' labels resolve under it (#93).
const List<LocalizationsDelegate<dynamic>> bgeFeatureLocalizationsDelegates = [
  ServerOnboardingLocalizations.delegate,
  AuthLocalizations.delegate,
  FeedbackLocalizations.delegate,
  HouseholdLocalizations.delegate,
  InvitesLocalizations.delegate,
  GameCollectionLocalizations.delegate,
  GameCatalogLocalizations.delegate,
  GameFiltersLocalizations.delegate,
  EventsLocalizations.delegate,
  SyncLocalizations.delegate,
  DataGatewayLocalizations.delegate,
  ServerSettingsLocalizations.delegate,
  ProfileLocalizations.delegate,
  UserSearchLocalizations.delegate,
  LanguagePickerLocalizations.delegate,
  DataExportLocalizations.delegate,
  ApiKeysLocalizations.delegate,
  NotificationsLocalizations.delegate,
  FriendsLocalizations.delegate,
];

/// The shared application widget.
///
/// Theming (#32): the shell owns the theme defaults so per-app
/// `main.dart` stays thin — [theme]/[darkTheme] and the high-contrast
/// pair default to the corresponding [BgeTheme] factories when null, and
/// the OS "increase contrast" accessibility setting selects the
/// high-contrast variants automatically via `MaterialApp`. OS text
/// scaling is honored up to [BgeTextScale.maxScaleFactor] (WCAG 1.4.4:
/// 200%) via a `MediaQuery` clamp in the app builder. The persisted user
/// selection drives `MaterialApp`'s `themeMode`/`locale` via app-level
/// `HydratedCubit`s created once hydrated storage is ready (#120);
/// [BgeApp.themeMode]/[BgeApp.locale] are the pre-storage-ready fallback
/// and a test/embedder seam.
///
/// i18n (#33): the shell owns the localization composition. Its own
/// delegates ([ShellLocalizations.localizationsDelegates], which bundle
/// the three `Global*` delegates) come first; the feature single
/// delegates ([ServerOnboardingLocalizations.delegate] for #36,
/// [AuthLocalizations.delegate] for #37, [FeedbackLocalizations.delegate]
/// for #107) are appended next, then any
/// [additionalLocalizationsDelegates] — never a feature's bundled
/// `localizationsDelegates` list, which would re-include the `Global*`
/// delegates. `supportedLocales` stays [ShellLocalizations.supportedLocales]
/// with `en` first.
///
/// Auth wiring (#37): when the bootstrap cubit exposes an [ActiveServerScope]
/// with an active server, the router subtree is wrapped in a [BlocProvider] of
/// an [AuthBloc] bound to that server's [AuthRepository], keyed on
/// `ActiveServer.serverId` so a server switch disposes the old bloc and builds
/// a fresh one. A top-level [BlocListener] translates the bloc's terminal auth
/// states into [AppBootstrapCubit.onAuthenticated] /
/// [AppBootstrapCubit.onSignedOut] — the presentation-layer coordination that
/// drives the router gate (blocs never depend on blocs). The `/auth` route
/// renders [AuthGate], and every signed-in route sits in the navigation
/// shell (#414), whose menu signs out; both resolve the same provided bloc.
/// When no scope/active server is available (tests without a scope; web
/// until #96) the router renders its placeholders and no auth subtree is
/// mounted.
///
/// Crash reporting (#69, #76): when a [feedbackReporter] is supplied, the
/// app builder overlays the crash flow above the router's Navigator. A
/// pending draft first surfaces the compact [CrashReportPrompt] (#69);
/// tapping its "Review details" affordance seeds `_reviewPreview` (from
/// the draft plus the typed comment) and the overlay swaps to the
/// full-screen [FeedbackReviewScreen] (#76) in place — a route would
/// render *under* the crash barrier, so the review surface lives in the
/// same overlay. Both the prompt and the review surface submit through the
/// reporter's device-global service; discard/close clear the crash-draft
/// RAM slots.
///
/// Newest crash wins, even mid-review (#105): the review slot remembers
/// the draft **instance** it was opened for; when the pending draft
/// changes identity while the review surface is open, the slot is cleared
/// and the flow bounces back to the compact prompt — which reads the live
/// draft each build, so the newer crash is what the user sees. (Comparing
/// `clientRequestId` would be equivalent today; `identical()` was chosen as
/// the smaller primitive. Revisit with `clientRequestId` if the reporter
/// ever starts rebuilding equal drafts as new instances.)
///
/// System back (#106): while the crash flow is up, a
/// [RouterBackInterceptor] takes priority on the router's own
/// [BackButtonDispatcher] — the overlay has no route, so `PopScope`,
/// `BackButtonListener`, and a late `WidgetsBindingObserver` all fail here
/// (see the interceptor's doc for why). Back on the review surface bounces
/// to the compact prompt, matching its visible `BackButton`; back on the
/// prompt is intercepted-and-ignored the first time (arming a localized,
/// live-region dismiss hint) and discards the draft on a second press
/// within [crashPromptBackDismissWindow]. Any draft transition disarms the
/// hint. Known, accepted divergence: the host cannot see the review
/// surface's internal phase, so system back during its sending/terminal
/// phases also bounces to the prompt even though the visible `BackButton`
/// is disabled/hidden then — a re-send from the prompt is deduplicated
/// server-side by the report's `clientRequestId`.
///
/// Keyboard focus: a route would own it, and above the Navigator nothing
/// does, so the crash flow does it itself. While a draft is pending the
/// app behind the barrier can't take focus, so a field there can't take
/// what is typed and Tab stays in the flow. The prompt and the review
/// surface share one focus scope, which takes focus when the flow opens,
/// again when it swaps between them, and back from a screen that opens
/// behind the barrier. It takes it as a scope, not on
/// the comment field, so no soft keyboard opens unasked. Closing the flow
/// gives focus back to wherever it was before, or to the router's
/// Navigator when that is gone.
///
/// The [DatabaseRecoveryNotice] sits above the crash flow and shuts it out
/// of focus while it is up, so the crash flow takes focus again once the
/// notice is acknowledged. Until then the crash flow's back handler passes
/// system back on to the notice's: a crash that arrived under the notice
/// took priority on the dispatcher after it, and would otherwise arm, then
/// discard, a prompt the user can't see.
///
/// Seams left deliberately open for sibling issues:
/// - [pendingDeepLinkHolder] (#10) — drained by a [DeepLinkConsumer] this
///   widget starts (#82): on each link that arrives, and on the shell's
///   authenticated signal, which is also how the app enters Ready. The
///   router is handed it too: on web, which has no link source, the
///   router's first redirect holds the location the page was loaded at, so
///   a reload or a bookmark opens once the app is ready (#83).
///
/// Deliberately free of process-global side effects: `ErrorWidget.builder`
/// (#66) and the uncaught-error hooks (#34) are installed by `runBgeApp`,
/// not here.
class BgeApp extends StatefulWidget {
  const BgeApp({
    required this.bootstrapCubit,
    this.teardown,
    this.rootContainer,
    this.feedbackReporter,
    this.pendingDeepLinkHolder,
    this.deepLinkHandler,
    this.disposeDeepLinkHandlerOnDispose = false,
    this.activeLocaleController,
    this.disposeActiveLocaleControllerOnDispose = false,
    this.theme,
    this.darkTheme,
    this.highContrastTheme,
    this.highContrastDarkTheme,
    this.themeMode = ThemeMode.system,
    this.locale,
    this.additionalLocalizationsDelegates = const [],
    this.browserOwnsBack = false,
    super.key,
  });

  final AppBootstrapCubit bootstrapCubit;

  /// Key on the [BlockSemantics] that wraps the app content while a crash
  /// draft is pending, so tests can target it without colliding with the
  /// framework's own `BlockSemantics` widgets in the tree.
  static const Key contentSemanticsBlockerKey = Key(
    'bge_app.crash_prompt.content_semantics_blocker',
  );

  /// How long a first intercepted system back on the compact crash prompt
  /// stays "armed" (#106): a second back within this window discards the
  /// draft; after it elapses the prompt returns to intercept-and-ignore.
  /// Two seconds is the Android "press back again to exit" convention.
  static const Duration crashPromptBackDismissWindow = Duration(seconds: 2);

  /// `runBgeApp`'s shared teardown (#384), run on unmount. It closes
  /// [bootstrapCubit] and disposes the platform bootstrap and the root
  /// container. The exit hook runs the same one (#226), so whichever comes
  /// second waits for the first instead of disposing anything twice. Null
  /// means this widget owns none of them; tests injecting their own cubit
  /// close it themselves.
  final Future<void> Function()? teardown;

  /// The app-scope, device-global root container (#72), built by the
  /// platform composition root via
  /// `PlatformBootstrap.createRootContainer` and handed in by
  /// `runBgeApp`. This widget never disposes it: [teardown] does.
  final DependencyContainer? rootContainer;

  /// The crash-draft reporter (#69), when `runBgeApp` created one.
  final FeedbackUncaughtErrorReporter? feedbackReporter;

  /// The single pending deep-link slot (#10), created by `runBgeApp` on
  /// every platform and fed by [deepLinkHandler] where one exists.
  final PendingDeepLinkHolder? pendingDeepLinkHolder;

  /// The deep-link reception pipeline (#10), when the platform has an
  /// out-of-band channel (native). Null on web.
  final DeepLinkHandler? deepLinkHandler;

  /// Whether this widget owns [deepLinkHandler]'s lifecycle and disposes
  /// it on unmount.
  final bool disposeDeepLinkHandlerOnDispose;

  /// The active-locale slot (#33), created and container-registered by
  /// `runBgeApp`.
  final ActiveLocaleController? activeLocaleController;

  /// Whether this widget owns [activeLocaleController]'s lifecycle and
  /// disposes it on unmount.
  final bool disposeActiveLocaleControllerOnDispose;

  /// The four theme slots (#32). Each defaults to its [BgeTheme] factory
  /// when null; explicit values are embedder/test overrides and win.
  final ThemeData? theme;
  final ThemeData? darkTheme;
  final ThemeData? highContrastTheme;
  final ThemeData? highContrastDarkTheme;

  final ThemeMode themeMode;

  /// Explicit `MaterialApp.locale` override (test/embedder seam). Null
  /// follows system resolution. In production the persisted [LocaleCubit]
  /// override wins once available (#120); this is the pre-storage-ready
  /// fallback.
  final Locale? locale;
  final List<LocalizationsDelegate<dynamic>> additionalLocalizationsDelegates;

  /// Whether the browser's own Back is the way back (#611), as
  /// `PlatformBootstrap.browserOwnsBack` says; `runBgeApp` hands it in.
  ///
  /// When true, no signed-in screen shows an in-app back arrow, which would
  /// repeat the browser's: the top of every section shows the navigation
  /// menu in its place, and a page under one shows nothing (see
  /// `NavigationShell.browserOwnsBack`). A control a page sets itself in a
  /// flow stays, such as the feedback review's cancel, which is an action
  /// rather than navigation. False by default, as on native.
  final bool browserOwnsBack;

  @override
  State<BgeApp> createState() => _BgeAppState();
}

class _BgeAppState extends State<BgeApp> {
  late final BootstrapStreamListenable _refreshListenable;
  late final GoRouter _router;

  /// What the router asks before it takes the page that makes an API key
  /// away (#1028). The page answers it while it is mounted: see
  /// [_buildApiKeyCreateRoute].
  final ApiKeyCreateLeaveGuard _apiKeyCreateGuard = ApiKeyCreateLeaveGuard();

  /// The app-level messenger, so a message that belongs to no screen (a deep
  /// link that couldn't be opened) has somewhere to show (#984).
  final GlobalKey<ScaffoldMessengerState> _rootMessenger =
      GlobalKey<ScaffoldMessengerState>();

  /// Diagnostics for route builders that degrade to a placeholder because
  /// the composition cannot back them (#189).
  static final BgeLogger _log = BgeLogger('bge.shell.router');

  /// The #76 review slot: non-null while the user is on the full review &
  /// redaction surface for the pending crash draft. Held at the widget
  /// layer (not on the reporter) because it is seeded from the typed
  /// comment and is purely presentational. The pending-crash listener
  /// ([_handlePendingCrashChanged]) clears it whenever the draft empties
  /// **or changes identity** (#105 — see [_reviewOpenedFor]), so a stale
  /// preview can never outlive, or shadow, its draft.
  final ValueNotifier<FeedbackReportPreview?> _reviewPreview =
      ValueNotifier<FeedbackReportPreview?>(null);

  /// The draft **instance** the open review surface was seeded from
  /// (#105). When [FeedbackUncaughtErrorReporter.pendingCrashReport] holds
  /// a different instance while [_reviewPreview] is set — a second crash
  /// overwrote the slot mid-review — the review is closed, bouncing back
  /// to the compact prompt, which reads the live draft each build
  /// (graceful newest-wins). Null whenever the review surface is closed.
  FeedbackReport? _reviewOpenedFor;

  /// Whether a first intercepted system back has "armed" prompt dismissal
  /// (#106). While true the compact prompt shows its localized dismiss
  /// hint and a second back discards the draft; [_promptDismissDisarmTimer]
  /// resets it after [BgeApp.crashPromptBackDismissWindow].
  final ValueNotifier<bool> _promptDismissArmed = ValueNotifier<bool>(false);
  Timer? _promptDismissDisarmTimer;

  /// The crash flow's focus scope, shared by the prompt and the review
  /// surface; see the class docs.
  final FocusScopeNode _crashFocus = FocusScopeNode(debugLabel: 'crash flow');

  /// Where focus was when the crash flow took it, given back when it
  /// closes. Non-null only while the flow is up.
  FocusNode? _focusBeforeCrash;
  bool _crashFlowUp = false;

  /// Whether the [DatabaseRecoveryNotice] above the crash flow is up, so
  /// the crash flow's back handler defers to it.
  bool _recoveryNoticeUp = false;

  /// App-level, persisted theme-mode + locale controllers (#120).
  ///
  /// Created lazily on the first storage-ready bootstrap state — never
  /// eagerly. They are `HydratedCubit`s, and `HydratedBloc.storage` is
  /// initialized inside `AppBootstrapCubit`'s bootstrap *before* it emits
  /// any post-init state (see [_isStorageReady]); constructing them before
  /// then would call `hydrate()` with no storage and throw
  /// `StorageNotFound`, crashing before the first frame — the exact
  /// failure the deferred storage init exists to route to the retryable
  /// error screen. App-level (not per-server): a sign-out must not tear
  /// them down, so they live for the app's lifetime and are closed in
  /// [dispose]. Null until created, or if storage was unavailable, in
  /// which case theme/locale fall back to
  /// [BgeApp.themeMode]/[BgeApp.locale].
  ThemeModeCubit? _themeModeCubit;
  LocaleCubit? _localeCubit;
  bool _settingsControllersCreated = false;
  StreamSubscription<AppBootstrapState>? _settingsControllerSub;

  /// Rebuild [MaterialApp.router] when a settings controller emits. Kept
  /// as plain stream subscriptions (rather than wrapping the app in a
  /// `BlocBuilder`) so the widget *structure* under [build] never changes
  /// shape when the controllers appear: a `BlocBuilder` wrapper would only
  /// exist once the cubits do, and swapping it in would remount the whole
  /// `MaterialApp.router` subtree — discarding in-flight Navigator/overlay
  /// state (e.g. a half-typed crash-prompt comment). `setState` on the
  /// same-shaped tree updates `themeMode`/`locale` in place instead.
  StreamSubscription<ThemeMode>? _themeModeSub;
  StreamSubscription<Locale?>? _localeSub;

  /// The unsent-changes record (#142): written by [_AuthScope], counted for
  /// the auth route. Held here because both reach it, and its count waits
  /// for its writes.
  final _UnsentChanges _unsentChanges = _UnsentChanges();

  /// Each game a detail or a quick look (#707) finds gone (#42), told to
  /// every catalog list open: the one it was opened from, and a browse
  /// beneath a search. A list hears only what is found while it is open, so
  /// nothing carries over from one visit to the next.
  ///
  /// A report counts only for the session that read the game, see
  /// [_goneReporter]: the stream outlives sessions, and a game one user may
  /// not read must not come down from the next user's shelves (#734).
  final StreamController<String> _gamesFoundGone =
      StreamController<String>.broadcast();

  /// Whose session home is built for, and on which server, set by
  /// [_AuthScope] (#432, #134).
  ///
  /// Home rebuilds on it. A user switched in place — another tab's sign-in
  /// moving the shared cookie — never leaves home, so nothing else would
  /// rebuild it, and it would go on holding the departed user's services.
  /// Nor does a server picked while home is showing: going home from there
  /// builds no new page.
  ///
  /// While either switch is under way home is the splash instead. The
  /// departing session's scope is being torn down and the arriving one's is
  /// not live yet, and home's entries open screens over those services.
  ///
  /// Never cleared on sign-out: home unmounts then anyway, and a rebuild
  /// in that frame would only resolve services on their way out.
  final ValueNotifier<_HomeSession> _homeSession = ValueNotifier((
    serverId: null,
    userId: null,
    switching: false,
  ));

  /// How many of the session's changes are waiting to go out, for the
  /// offline strip (#47). The strip sits above the Navigator, out of reach
  /// of any session, so the session's `SyncStatusScopeHost`, around the
  /// navigation shell ([_navigationFor]), reports up to it here.
  final _syncWaiting = SessionSyncWaiting();

  /// Drains [BgeApp.pendingDeepLinkHolder] (#82): on each link that
  /// arrives, and on the shell's authenticated signal ([_onAuthenticated]).
  /// It also holds a link handed back after its server was added from it,
  /// until that server is signed in ([_buildManagerServerAddRoute], #971).
  /// Null when there is no holder.
  DeepLinkConsumer? _deepLinkConsumer;

  /// The server [_AuthScope]'s mounted bloc is signed in on, or null (#985).
  /// [_deepLinkConsumer] reads it after a server switch. Null from a switch
  /// away until that server's session is open again (#1021), so a link
  /// switching back waits for the session its page reads.
  ///
  /// A plain field: nothing rebuilds on it, and it must not, because the
  /// scope clears it from the bloc provider's `create`, which runs during
  /// build.
  String? _signedInServerId;

  @override
  void initState() {
    super.initState();
    // #761, #759: a chip's ring and a segment's focus fill come from the
    // theme, which has no lifecycle to watch for a mouse press or a change
    // of highlight mode, so the app holds the lease for its lifetime. A
    // press then hides a chip's ring even where no other ring was built to
    // see it, and the focused chip or segment rebuilds as the mode changes.
    BgeFocusLease.attach();
    // See [_selectable]: the region must not mount on the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _selectionRegionReady) return;
      setState(() => _selectionRegionReady = true);
    });
    _refreshListenable = BootstrapStreamListenable(
      widget.bootstrapCubit.stream,
    );
    _router = buildAppRouter(
      bootstrapCubit: widget.bootstrapCubit,
      refreshListenable: _refreshListenable,
      // Always supplied: the router is built in initState, before
      // bootstrap yields an orchestrator or a scope, so gating these on
      // availability *now* would capture null forever. They resolve at
      // navigation time instead — by then bootstrap has committed the
      // active server (a registered server routes to /auth only after
      // that) and published the orchestrator. When the backing
      // composition is absent altogether (a partial or empty root
      // container; a platform with no orchestrator), the builders fall
      // back to the placeholders, matching the pre-#37 behavior.
      serverAddBuilder: _buildServerAddRoute,
      serversBuilder: _buildServersRoute,
      managerServerAddBuilder: _buildManagerServerAddRoute,
      authBuilder: _buildAuthRoute,
      homeBuilder: _buildHomeRoute,
      authScopeBuilder: _buildAuthScope,
      navigationShellBuilder: _buildNavigationShell,
      feedbackBuilder: _buildFeedbackRoute,
      settingsBuilder: _buildSettingsRoute,
      dataExportBuilder: _buildDataExportRoute,
      signInMethodsBuilder: _buildSignInMethodsRoute,
      apiKeysBuilder: _buildApiKeysRoute,
      apiKeyDetailBuilder: _buildApiKeyDetailRoute,
      apiKeyCreateBuilder: _buildApiKeyCreateRoute,
      apiKeyCreateExit: _apiKeyCreateGuard.mayLeave,
      householdListBuilder: _buildHouseholdListRoute,
      householdRecentlyDeletedBuilder: _buildHouseholdRecentlyDeletedRoute,
      householdDetailBuilder: _buildHouseholdDetailRoute,
      householdInvitesBuilder: _buildHouseholdInvitesRoute,
      sendHouseholdInviteBuilder: _buildSendHouseholdInviteRoute,
      editHouseholdBuilder: _buildEditHouseholdRoute,
      householdSettingsBuilder: _buildHouseholdSettingsRoute,
      householdGamesBuilder: _buildHouseholdGamesRoute,
      householdExcludeGamesBuilder: _buildHouseholdExcludeGamesRoute,
      inviteInboxBuilder: _buildInviteInboxRoute,
      friendsBuilder: _buildFriendsRoute,
      findPeopleBuilder: _buildFindPeopleRoute,
      profileBuilder: _buildProfileRoute,
      notificationsBuilder: _buildNotificationsRoute,
      sentInvitesBuilder: _buildSentInvitesRoute,
      createHouseholdBuilder: _buildCreateHouseholdRoute,
      collectionListBuilder: _buildCollectionListRoute,
      collectionEntryBuilder: _buildCollectionEntryRoute,
      collectionCopyBuilder: _buildCollectionCopyRoute,
      collectionRatingsBuilder: _buildCollectionRatingsRoute,
      gameBrowseBuilder: _buildGameBrowseRoute,
      gameSearchBuilder: _buildGameSearchRoute,
      gameDetailBuilder: _buildGameDetailRoute,
      eventOverviewBuilder: _buildEventOverviewRoute,
      eventGroupBuilder: _buildEventGroupRoute,
      eventCreateBuilder: _buildEventCreateRoute,
      eventDetailBuilder: _buildEventDetailRoute,
      eventAvailabilityBuilder: _buildEventAvailabilityRoute,
      eventEditBuilder: _buildEventEditRoute,
      eventInviteBuilder: _buildEventInviteRoute,
      eventOfferGamesBuilder: _buildEventOfferGamesRoute,
      stuckChangesBuilder: _buildStuckChangesRoute,
      dataGatewayListBuilder: _buildDataGatewayListRoute,
      dataGatewayFormBuilder: _buildDataGatewayFormRoute,
      dataGatewayDetailBuilder: _buildDataGatewayDetailRoute,
      adminDashboardBuilder: _buildAdminDashboardRoute,
      adminHouseholdListBuilder: _buildAdminHouseholdListRoute,
      serverSettingsBuilder: _buildServerSettingsRoute,
      adminHouseholdDetailBuilder: _buildAdminHouseholdDetailRoute,
      // #83: a web cold load's location waits here for the consumer below.
      pendingDeepLinkHolder: widget.pendingDeepLinkHolder,
    );
    // #82: the lookup and the orchestrator exist only once bootstrap has
    // succeeded, so they are read when a drain runs, not captured now.
    final holder = widget.pendingDeepLinkHolder;
    if (holder != null) {
      _deepLinkConsumer = DeepLinkConsumer(
        holder: holder,
        isReady: () => widget.bootstrapCubit.state is AppBootstrapReady,
        lookup: () => widget.bootstrapCubit.knownServerLookup,
        orchestrator: () => widget.bootstrapCubit.orchestrator,
        go: _landDeepLink,
        onFailure: _onDeepLinkFailure,
        isSignedInOn: (localId) => localId == _signedInServerId,
      )..start();
    }
    // #76/#105: keep the review slot honest whenever the crash draft
    // empties or changes identity.
    final reporter = widget.feedbackReporter;
    if (reporter != null) {
      reporter.pendingCrashReport.addListener(_handlePendingCrashChanged);
      if (reporter.pendingCrashReport.value != null) _takeCrashFocus();
    }
    // #120: create the persisted theme-mode + locale controllers as soon
    // as hydrated storage is ready (the first storage-ready bootstrap
    // state), then keep them for the app's lifetime. See the field docs
    // for why they cannot be constructed eagerly here. If we are already at
    // a storage-ready state we try synchronously; otherwise (or if that
    // attempt fails) we listen and retry on later storage-ready states,
    // cancelling only once creation succeeds.
    if (_isStorageReady(widget.bootstrapCubit.state)) {
      _createSettingsControllers();
    }
    if (!_settingsControllersCreated) {
      _settingsControllerSub = widget.bootstrapCubit.stream.listen(
        _onBootstrapStateForSettings,
      );
    }
  }

  /// Keeps the crash-flow presentation state consistent with the draft
  /// slot: any transition disarms the back-dismiss (#106 — the armed
  /// window belongs to the draft it was armed on); an emptied draft closes
  /// the review surface (#76); a draft that changed **identity** while the
  /// review surface is open closes it too, bouncing back to the compact
  /// prompt showing the newer crash (#105 newest-wins).
  void _handlePendingCrashChanged() {
    _disarmPromptDismiss();
    final draft = widget.feedbackReporter?.pendingCrashReport.value;
    if (draft == null) {
      _closeReview();
      _giveCrashFocusBack();
      return;
    }
    if (!_crashFlowUp) _takeCrashFocus();
    if (_reviewPreview.value != null && !identical(draft, _reviewOpenedFor)) {
      _closeReview();
    }
  }

  void _takeCrashFocus() {
    _crashFlowUp = true;
    _focusBeforeCrash = FocusManager.instance.primaryFocus;
    _focusCrashFlow();
  }

  /// After the frame that builds the surface now showing, which replaces
  /// whatever in the flow had focus.
  void _focusCrashFlow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _crashFlowUp) _crashFocus.requestFocus();
    });
  }

  /// Takes focus back from a route that opens behind the barrier: a route
  /// focuses itself before it is put in its place, where the flow shuts it
  /// out. The recovery notice above the flow holds focus while it is up,
  /// and focus on the root is the app gone to the background, which gives
  /// focus back to the flow itself on return.
  void _keepCrashFocus(bool hasFocus) {
    if (hasFocus || !mounted || !_crashFlowUp || _recoveryNoticeUp) return;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null || focus == FocusManager.instance.rootScope) return;
    _crashFocus.requestFocus();
  }

  void _giveCrashFocusBack() {
    if (!_crashFlowUp) return;
    _crashFlowUp = false;
    final before = _focusBeforeCrash;
    _focusBeforeCrash = null;
    // After the frame that lets the app take focus again.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Gone (a node keeps its context after its widget is), or shut out
      // (the notice's button, say): focus given there leaves Tab nothing
      // to move through.
      final canReturn =
          before != null &&
          (before.context?.mounted ?? false) &&
          before.canRequestFocus;
      final target = canReturn
          ? before
          : _router.routerDelegate.navigatorKey.currentState?.focusNode;
      target?.requestFocus();
    });
  }

  /// Seeds the #76 review surface from [draft] plus the comment typed on
  /// the compact prompt, remembering the draft identity for #105.
  void _openReview(FeedbackReport draft, String comment) {
    _reviewOpenedFor = draft;
    _reviewPreview.value = FeedbackReportPreview.fromReport(
      draft.withUserComment(comment),
    );
    _focusCrashFlow();
  }

  /// Closes the review surface (back to the compact prompt while a draft
  /// is still pending) and forgets the remembered draft identity.
  void _closeReview() {
    final wasOpen = _reviewPreview.value != null;
    _reviewOpenedFor = null;
    _reviewPreview.value = null;
    if (wasOpen) _focusCrashFlow();
  }

  /// The single terminal exit of the crash flow: clears every
  /// presentation and RAM slot — review state, armed back-dismiss, the
  /// reporter's draft, and `ShellObservability`'s last-error record (#34
  /// contract).
  void _discardCrashDraft(FeedbackUncaughtErrorReporter reporter) {
    _disarmPromptDismiss();
    _closeReview();
    reporter.clearPendingCrashReport();
    ShellObservability.clearUncaughtError();
  }

  void _armPromptDismiss() {
    _promptDismissDisarmTimer?.cancel();
    _promptDismissArmed.value = true;
    _promptDismissDisarmTimer = Timer(
      BgeApp.crashPromptBackDismissWindow,
      _disarmPromptDismiss,
    );
  }

  void _disarmPromptDismiss() {
    _promptDismissDisarmTimer?.cancel();
    _promptDismissDisarmTimer = null;
    if (_promptDismissArmed.value) {
      _promptDismissArmed.value = false;
    }
  }

  /// Routes an intercepted system back press (#106). Consumes it, so while
  /// the crash flow is up back never reaches the router hidden under the
  /// barrier, unless the recovery notice is up: then it passes the press
  /// on to the notice's handler, which consumes it in turn.
  Future<bool> _handleCrashBack(FeedbackUncaughtErrorReporter reporter) async {
    if (_recoveryNoticeUp) return false;
    if (_reviewPreview.value != null) {
      // Review surface → compact prompt, matching its visible BackButton.
      _closeReview();
      return true;
    }
    if (_promptDismissArmed.value) {
      // Second back within the window → discard.
      _discardCrashDraft(reporter);
      return true;
    }
    // First back → intercept-and-ignore, arming the dismiss hint.
    _armPromptDismiss();
    return true;
  }

  /// Wraps the auth+home shell child with the active server's [AuthBloc]
  /// provider + gate listener (#37) — inside the router subtree, so the
  /// route widgets can resolve the bloc (a provider placed above
  /// `MaterialApp.router` is not reachable from go_router's Navigator).
  Widget _buildAuthScope(BuildContext context, Widget child) => _AuthScope(
    scope: widget.bootstrapCubit.activeServerScope,
    onAuthenticated: _onAuthenticated,
    onSignedOut: widget.bootstrapCubit.onSignedOut,
    onSignedInServer: (serverId) => _signedInServerId = serverId,
    connectivity: _rootConnectivity(),
    unsentChanges: _unsentChanges,
    homeSession: _homeSession,
    child: child,
  );

  /// The shell's authenticated signal: advances the bootstrap gate, then
  /// drains a held link (#82). It is the one drain trigger besides a link
  /// arriving. The cubit enters Ready only here, so it covers a link held
  /// through bootstrap and sign-in. A server switch signs in while the app
  /// is already Ready, and this is the sign-in outcome the consumer waits
  /// for before landing on the new server.
  ///
  /// The cubit goes first: the drain asks whether the app is ready, and the
  /// cubit is what makes it so.
  void _onAuthenticated() {
    widget.bootstrapCubit.onAuthenticated();
    unawaited(_deepLinkConsumer?.drain());
  }

  /// Where [_deepLinkConsumer] sends a held link. The landing takes the
  /// current browser history entry's place on web (#83, #916): that entry
  /// is the sign-in screen or home the link waited on, and Back from the
  /// landed screen must leave the app, not walk back through them.
  void _landDeepLink(String location) =>
      replacingHistoryEntry(_router, () => _router.go(location));

  /// Says why a held link couldn't be opened (#984). The failure is already
  /// logged, so with no messenger mounted there is nothing more to do.
  ///
  /// The navigation shell wraps its body in a messenger of its own (#414),
  /// so this bar shows in the shell's outer Scaffold rather than a page's
  /// own. Until that is resolved (#912) it can sit in a different place from
  /// the bars screens show.
  void _onDeepLinkFailure(DeepLinkFailure failure) {
    final messenger = _rootMessenger.currentState;
    final context = _rootMessenger.currentContext;
    if (messenger == null || context == null) return;
    final l10n = ShellLocalizations.of(context);
    messenger.replaceSnackBar(switch (failure) {
      DeepLinkLookupFailed() => l10n.shellDeepLinkOpenFailed,
      DeepLinkActivationFailed(:final error) => serverActivationFailureText(
        l10n,
        error,
        fallback: l10n.shellDeepLinkOpenFailed,
      ),
    });
  }

  /// Resolves an **optional** device-global service from
  /// [BgeApp.rootContainer], or null when there is no container, [T] is not
  /// registered in it, or its factory throws. A throwing factory is logged
  /// by `tryGet` and reads as absent, so the caller's degraded path runs
  /// instead of an `ErrorWidget` (#218). A service the shell cannot do
  /// without is resolved with `get` where it is used, so a broken
  /// composition surfaces instead of degrading (#219). The server-add set
  /// comes through here because its route keeps a placeholder as a
  /// backstop (#189).
  ///
  /// Route builders that need several services get a nullable local per
  /// service, so a missing one is a `null` the type system carries into
  /// the constructor call rather than a check that can be forgotten (#189:
  /// the `/server-add` guard verified one of the five collaborators it went
  /// on to resolve).
  ///
  /// Never from a per-server container, whose contract forbids
  /// parent-scope lookup (#38) — these are device-global concerns
  /// registered once at the root.
  T? _rootService<T extends Object>() => widget.rootContainer?.tryGet<T>();

  /// Root-scoped [ConnectivityService] for the auth bloc's offline fast
  /// path and reconnect revalidation (#98). Null (no container, or a
  /// composition without connectivity wiring — tests, or a platform that
  /// never registered it) degrades the bloc gracefully: no fast path, no
  /// automatic revalidation, indeterminate fallback intact.
  ConnectivityService? _rootConnectivity() =>
      _rootService<ConnectivityService>();

  /// Renders the auth route at navigation time, for whichever server is
  /// active from then on ([AuthRouteHost], #134). Falls back to the router's
  /// placeholder when no active server is resolvable: bootstrap published
  /// no scope, or the scope has no active server.
  ///
  /// The fallback is reachable, and not transient: [AppBootstrapNeedsAuth]
  /// pins every location here, so a user who reaches it has no way out.
  /// Native bootstrap now fails as a retryable error rather than report
  /// saved servers it restored none of (#217); [_logAuthUnavailable] is
  /// what's left if the fallback is ever reached again.
  Widget? _buildAuthRoute(BuildContext context) {
    final scope = widget.bootstrapCubit.activeServerScope;
    if (scope == null) {
      _logAuthUnavailable('noScope');
      return null;
    }
    final active = scope.active;
    if (active == null) {
      _logAuthUnavailable('noActiveServer');
      return null;
    }
    return AuthRouteHost(
      scope: scope,
      splash: const SplashScreen(),
      unsentChangesCountOf: _unsentChanges.countOf,
      // #134: web has no orchestrator, and so no server manager.
      onManageServers: widget.bootstrapCubit.orchestrator == null
          ? null
          : () => unawaited(GoRouter.of(context).push<void>(AppRoutes.servers)),
    );
  }

  /// Renders the home route at navigation time: the sections the session
  /// can show (#613). Null (→ `NotYetAvailableScreen`) when no active server
  /// is resolvable, whose container they read. The menu is not home's: the
  /// navigation shell holds it, around every signed-in page
  /// ([_buildNavigationShell], #414).
  ///
  /// Rebuilt whenever the session changes (#432, #134), so a user switched
  /// in place, or a server switched to, gets a home built from its own
  /// session's services, and the splash until that session is live. See
  /// [_homeSession].
  ///
  /// The active server is read in that rebuild, not when the route was
  /// built: a server picked while home is already showing goes to the same
  /// location, which builds no new page, and its session going live is
  /// what has to bring that server's home (#134).
  Widget? _buildHomeRoute(BuildContext context) {
    final built = widget.bootstrapCubit.activeServerScope?.active;
    if (built == null) return null;

    return ValueListenableBuilder<_HomeSession>(
      valueListenable: _homeSession,
      builder: (context, session, _) {
        if (session.switching) return const SplashScreen();
        // With no server active at all, home stays the one it was.
        final active = widget.bootstrapCubit.activeServerScope?.active ?? built;
        return _buildHome(context, active);
      },
    );
  }

  /// Puts every signed-in page in the navigation shell (#414): the
  /// destinations the session can reach on a bar or a rail, the rest of the
  /// menu in its drawer. [location] is the visible page's, and [child] the
  /// pages' navigator.
  ///
  /// The pages go bare where no active server is resolvable, and while a
  /// user is switched in place (#432) or a server is switched to (#134):
  /// the departing session's scope is being torn down, and the shell's
  /// destinations and entries open screens over its services. Rebuilt on
  /// [_homeSession], so the shell comes back, built from the arriving
  /// session's services, once it is live. The pages keep their state across
  /// that: go_router keys their navigator globally.
  Widget _buildNavigationShell(
    BuildContext context,
    String location,
    Widget child,
  ) => ValueListenableBuilder<_HomeSession>(
    valueListenable: _homeSession,
    child: child,
    builder: (context, session, pages) {
      final active = widget.bootstrapCubit.activeServerScope?.active;
      if (active == null || session.switching) return pages!;
      return _navigationFor(context, active, location, pages!);
    },
  );

  /// The navigation shell around [pages] for [active]'s session (#414).
  ///
  /// Its destinations are Home, then the collection, the games and the
  /// events, each where the session registers what its screen reads, under
  /// the gate home's section for it stands on. Its menu is [_menuEntries].
  ///
  /// Everything is resolved here, outside the access builder (#456): the
  /// session's access closes its changes as the user scope pops, while the
  /// shell is on its way out, and a builder that resolved the user's services
  /// then threw on every sign-out. Only the answer is read inside it, for the
  /// Admin entry, which comes and goes with it. The builder reads the
  /// repository rather than the snapshot, as home's does (#432).
  ///
  /// #47: the session's sync status is published over the shell, so every
  /// signed-in page's rows can read their own, and reported up to the
  /// offline strip ([_syncWaiting]); the drawer says it under its header.
  /// All of it stands on the gate home's notice stands on
  /// ([_canRecoverStuckChanges]), so a row that says a change couldn't sync
  /// is never where the screen that fixes it can't appear, and nothing says
  /// a change will send on its own where no drain would send it. The host
  /// comes and goes with the shell, so a user switched in place takes their
  /// count with them.
  ///
  /// #475: the session's unread count is kept over the shell too, under the
  /// Notifications page's gate ([_notificationsRemote]), so the bell in each
  /// top-level header and the page pushed under the shell share it. Its host
  /// is keyed by the server and the session's lease, as the API key list is
  /// ([_buildApiKeysRoute]): on native the server's remote is the same object
  /// for every user who signs in to it, and a new session starts from an
  /// unknown count rather than the last user's.
  Widget _navigationFor(
    BuildContext context,
    ActiveServer active,
    String location,
    Widget pages,
  ) {
    final container = active.container;
    final destinations = [
      NavDestination(
        id: 'home',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
        label: ShellLocalizations.of(context).homeTitle,
        location: AppRoutes.home,
      ),
      if (_canReadCollection(container))
        NavDestination(
          id: 'collection',
          icon: Icons.casino_outlined,
          selectedIcon: Icons.casino,
          label: GameCollectionLocalizations.of(context).collectionListTitle,
          location: AppRoutes.collection,
        ),
      if (_canBrowseGames(container))
        NavDestination(
          id: 'games',
          icon: Icons.explore_outlined,
          selectedIcon: Icons.explore,
          label: GameCatalogLocalizations.of(context).catalogBrowseTitle,
          location: AppRoutes.games,
        ),
      if (_canReadEvents(container))
        NavDestination(
          id: 'events',
          icon: Icons.event_outlined,
          selectedIcon: Icons.event,
          label: EventsLocalizations.of(context).eventsTitle,
          location: AppRoutes.events,
        ),
    ];
    final access = _callerAccess(container);
    final sections = access == null
        ? const <AdminSection>[]
        : _adminSections(context, container);
    final entries = _menuEntries(context, active);
    final withoutAdmin = [
      for (final entry in entries)
        if (entry.id != _adminEntryId) entry,
    ];
    final recoverable = _canRecoverStuckChanges(container);
    final queue = recoverable ? container.get<SyncQueueRepository>() : null;
    final DrawerStatusBuilder? drawerStatus = recoverable
        ? (open) => SyncStatusLine(onReview: () => open(AppRoutes.stuckChanges))
        : null;
    final notifications = _notificationsRemote(container);

    // One shape with an access to ask or without, so the shell keeps its
    // state whichever a session has.
    final shell = StreamBuilder<CallerAccess>(
      stream: access?.changes,
      builder: (_, _) {
        final admin =
            access != null &&
            visibleAdminSections(access.current, sections).isNotEmpty;
        return NavigationShell(
          destinations: destinations,
          entries: admin ? entries : withoutAdmin,
          activeServerName: active.displayName,
          location: location,
          deferBack: _backHeldAbove,
          browserOwnsBack: widget.browserOwnsBack,
          drawerStatus: drawerStatus,
          // #134: web has no orchestrator, and so no server manager.
          serversLocation: widget.bootstrapCubit.orchestrator == null
              ? null
              : AppRoutes.servers,
          child: pages,
        );
      },
    );

    // A queue or none, the host is there, so the shell below it keeps its
    // state whichever a session has.
    return SyncStatusScopeHost(
      queue: queue,
      onStatus: (owner, status) => status == null
          ? _syncWaiting.release(owner)
          // An unread count is no count: the strip shows one only above
          // zero.
          : _syncWaiting.report(owner, status.waiting ?? 0),
      // The count's host is there exactly while the session can read its
      // notifications, which only a session's start or end changes, and
      // either brings a new shell anyway.
      child: notifications == null
          ? shell
          : NotificationCountHost(
              key: ValueKey((active, _sessionLease(container))),
              remote: notifications,
              child: shell,
            ),
    );
  }

  /// Whether System Back belongs, for now, to what sits above the router:
  /// the recovery notice (#428) or the crash flow (#106), each taking it
  /// through a handler of its own. The navigation shell's handler, mounted
  /// after either came up, would otherwise hear it first.
  bool _backHeldAbove() => _recoveryNoticeUp || _crashFlowUp;

  /// The Admin entry's id among [_menuEntries].
  static const _adminEntryId = 'admin';

  /// The navigation menu's entries (#129, #414), in display order. The
  /// destinations are not among them: the shell lists those
  /// ([_navigationFor]).
  ///
  /// They include the Admin entry, which [_navigationFor] takes out while
  /// it is hidden. #274, #684: the entry opens the admin dashboard, and
  /// shows while the session's access shows any of its sections, that is,
  /// while the caller reads every resource of some section's type
  /// ([visibleAdminSections]). Reading some is not enough: a
  /// plain member reads some households, their own. For DataGateways this
  /// agrees with the rule the entry had before the dashboard (#41), since a
  /// plain user reads none. A section is offered only where the server
  /// registers the client its screens read through ([_adminSections]).
  ///
  /// #456: hidden while the answer is unknown. It comes and goes as the
  /// answer changes: a sign-up's first answer lands after home is up, and a
  /// refusal on any section's screen asks again. Moderators may read
  /// DataGateways too, so the entry says nothing about changing anything:
  /// each screen offers what the answer allows.
  ///
  /// No access registered (no user session, or no user client to ask
  /// through) is no entry.
  ///
  /// [_navigationFor] decides whether it shows; see it for how, and for why
  /// the sections are resolved outside the access builder (#456).
  ///
  /// An entry that opens a screen names its location, and the shell pushes
  /// it; sign out runs with the shell's own context, under the auth scope,
  /// so `context.read` resolves.
  List<HomeMenuEntry> _menuEntries(BuildContext context, ActiveServer active) {
    final authL10n = AuthLocalizations.of(context);
    final feedbackL10n = FeedbackLocalizations.of(context);
    final householdL10n = HouseholdLocalizations.of(context);
    final shellL10n = ShellLocalizations.of(context);
    final profileL10n = ProfileLocalizations.of(context);

    // Only surface households where the household scope is actually
    // installed — the same guard _buildHouseholdListRoute applies.
    // Otherwise the entry would open NotYetAvailableScreen: a menu item
    // for a screen that cannot appear. Post-#135 the household repository
    // lives in the per-USER session scope, so on native this is true
    // exactly while a user session is active — which home's own auth
    // gating already implies. Web's user tier lands the same repository
    // (#137), so the same "exactly while a session is active" reading holds
    // there.
    //
    // The repository ALONE (#269): this entry opens the list, which renders
    // from the local cache. A missing create path (the SyncOperationSender
    // since #121, the HouseholdRemoteDataSource before it) costs the list its
    // create affordance, not its existence — so gating the entry on it, as the
    // create entry this replaces had to, would hide a screen that works.
    //
    // Web was the composition where that reading bit: between #137 and
    // #125 it registered the repository and no household client, so this
    // entry opened a list that was empty by construction. #125 closed that
    // — registerServerNetworkWeb registers the client, as its native
    // counterpart always did.
    //
    // So no shipping composition reaches the repository-without-client case
    // any more, and this gate is now the same width a client-requiring one
    // would be. `HouseholdHydrateInstaller` carries the full statement of
    // which compositions do reach it; in production, none.
    //
    // Left as #269 set it regardless, for two reasons that outlive the
    // reachability: narrowing it would be this widget reversing #269 rather
    // than the issue that owns it, and the wide gate is the one that stays
    // right if a composition without a client ever ships again.
    final container = active.container;
    final canReadHouseholds = container.isRegistered<HouseholdRepository>();

    // #455: the inbox needs the party invite client as well (#511), since
    // it reads the server rather than the cache; the household gate keeps it
    // to a live user session, as the households entry is.
    final canReadInvites =
        canReadHouseholds &&
        container.isRegistered<PartyInviteRemoteDataSource>();

    // #547: the profile is read from the server; the household gate keeps the
    // entry to a live user session, as invites does.
    final canReadProfile =
        canReadHouseholds &&
        container.isRegistered<UserProfileRemoteDataSource>();

    return [
      if (canReadProfile)
        HomeMenuEntry(
          id: 'profile',
          icon: Icons.account_circle_outlined,
          label: profileL10n.profileTitle,
          location: AppRoutes.profile,
        ),
      // #475: under the page's own gate, which keeps it to a live user
      // session as the profile's is. Not "Inbox": that is the invites.
      if (_canReadNotifications(container))
        HomeMenuEntry(
          id: 'notifications',
          icon: Icons.notifications_outlined,
          label: NotificationsLocalizations.of(context).notificationsTitle,
          location: AppRoutes.notifications,
        ),
      if (canReadHouseholds)
        HomeMenuEntry(
          id: 'households',
          icon: Icons.groups_outlined,
          label: householdL10n.householdListTitle,
          location: AppRoutes.household,
        ),
      // #1213: under the screen's own gate, the session's friendship store,
      // which the user tier installs, so it holds exactly while a session is
      // active.
      if (_canReadFriends(container))
        HomeMenuEntry(
          id: 'friends',
          icon: Icons.people_outline,
          label: FriendsLocalizations.of(context).friendsTitle,
          location: AppRoutes.friends,
        ),
      if (canReadInvites)
        HomeMenuEntry(
          id: 'invites',
          icon: Icons.mail_outline,
          label: InvitesLocalizations.of(context).inviteInboxTitle,
          location: AppRoutes.invites,
        ),
      HomeMenuEntry(
        id: 'send_feedback',
        icon: Icons.feedback_outlined,
        label: feedbackL10n.feedbackComposeTitle,
        location: AppRoutes.feedback,
      ),
      HomeMenuEntry(
        id: _adminEntryId,
        icon: Icons.admin_panel_settings_outlined,
        label: shellL10n.homeMenuAdmin,
        location: AppRoutes.admin,
      ),
      HomeMenuEntry(
        id: 'settings',
        icon: Icons.settings_outlined,
        label: shellL10n.settingsTitle,
        location: AppRoutes.settings,
      ),
      HomeMenuEntry(
        id: 'sign_out',
        icon: Icons.logout,
        label: authL10n.authSignOutButton,
        isDestructive: true,
        // #459: asks first while this session has unsent changes. Gated on
        // the queue alone, where Review needs the drain too: without a drain
        // the changes are unsent all the same. What it says is sent at the
        // next sign-in is that session's drain's to send, so whether this
        // session has one doesn't come into it, as it does for the drawer's
        // line ([_navigationFor]). A queue that fails to resolve signs out
        // unasked, as a failed count does.
        onSelected: (ctx) => unawaited(
          signOutFromMenu(
            ctx,
            queue: () => _serverService<SyncQueueRepository>(active),
            collection: () => _serverService<GameCollectionRepository>(active),
            canReview: () => _canRecoverStuckChanges(container),
            server: active,
            scope: widget.bootstrapCubit.activeServerScope,
          ),
        ),
      ),
    ];
  }

  /// Whether [container]'s session can read its collection (#44): the
  /// repository alone, the household list's gate, which the user tier
  /// registers, so it holds exactly while a session is active. Home's stats
  /// and the Collection destination (#414) stand on it.
  static bool _canReadCollection(DependencyContainer container) =>
      container.isRegistered<GameCollectionRepository>();

  /// Whether [container]'s server can be browsed for games (#42): browse
  /// reads the server, so the gate is the games remote, which the network
  /// installer registers per server. Home's game shelves and the Games
  /// destination (#414) stand on it.
  static bool _canBrowseGames(DependencyContainer container) =>
      container.isRegistered<GamesRemoteDataSource>();

  /// Whether [container]'s session can read its events (#497): the
  /// repository alone, as the collection's gate is, so it holds exactly while
  /// a session is active. Home's upcoming events and the Events destination
  /// (#414) stand on it.
  static bool _canReadEvents(DependencyContainer container) =>
      container.isRegistered<EventRepository>();

  /// Whether [container]'s session can read its notifications (#475): the
  /// per-server [NotificationRemoteDataSource], and the household repository,
  /// which keeps it to a live user session, as the profile's gate does. The
  /// route, the menu entry, the unread count's host and the bell all stand on
  /// it, so none of them is offered where the others aren't.
  static bool _canReadNotifications(DependencyContainer container) =>
      container.isRegistered<HouseholdRepository>() &&
      container.isRegistered<NotificationRemoteDataSource>();

  /// Whether [container]'s session can read its friends (#1213): the
  /// session's [FriendshipStore], which the user tier installs, so it holds
  /// exactly while a session is active. The route and the menu entry both
  /// stand on it.
  static bool _canReadFriends(DependencyContainer container) =>
      container.isRegistered<FriendshipStore>();

  /// Whether [container]'s session can find people (#1212): the
  /// [FriendshipStore] that says where the user stands with each, and the
  /// [UserRemoteDataSource] the search reads, which the server tier installs
  /// on native and the session tier on web.
  ///
  /// The one gate for the route and both ways in to it on Friends, its app
  /// bar's action and its empty state's, so nothing offers a way to a
  /// placeholder.
  static bool _canFindPeople(DependencyContainer container) =>
      _canReadFriends(container) &&
      container.isRegistered<UserRemoteDataSource>();

  /// [container]'s [NotificationRemoteDataSource] where its session can read
  /// its notifications ([_canReadNotifications]), or null.
  static NotificationRemoteDataSource? _notificationsRemote(
    DependencyContainer container,
  ) => _canReadNotifications(container)
      ? container.get<NotificationRemoteDataSource>()
      : null;

  /// The bell for a top-level screen's header (#475), or null where
  /// [container]'s session can't read its notifications. It shows only where
  /// the screen is a section's top, as its menu button does, and not where
  /// the screen was pushed with a way back ([ShellNotificationsBell]).
  static Widget? _notificationsBell(DependencyContainer container) {
    final remote = _notificationsRemote(container);
    if (remote == null) return null;
    return ShellNotificationsBell(
      remote: remote,
      onOpen: _notificationOpener(container),
    );
  }

  /// Opens what a notification is about (#475), for [container]'s session:
  /// pushes the location its target names ([notificationTargetLocation]),
  /// and completes with the push's future. From the page or from the bell's
  /// preview alike, so Back from what opened lands where the notification
  /// was.
  ///
  /// That future completes when the pushed page is popped, but not always
  /// when the router takes it away (the browser's Back, a `go`): go_router
  /// completes it only on a pop. So nothing waits on it alone. The page
  /// opens rows again once its route is the top one again, and the preview,
  /// which doesn't wait on it, removes itself once the page it opened covers
  /// it.
  ///
  /// A push even where the location is another screen's top: the preview
  /// waits for the page it opens to arrive, and the page's rows wait for its
  /// route to be the top one again.
  ///
  /// The household cache, which a declined invite's location reads, and the
  /// session's lease are taken now, as the route is built. A session that
  /// ends while the location is read opens nothing: its pages are leaving,
  /// and the next session's must not get one. Nor does a tap the user has
  /// left meanwhile, where the route it was on is no longer the top one, as
  /// when Back closed the preview. It never throws.
  static Future<void> Function(BuildContext context, NotificationTarget target)
  _notificationOpener(DependencyContainer container) {
    final lease = _sessionLease(container);
    final households = container.isRegistered<HouseholdRepository>()
        ? container.get<HouseholdRepository>()
        : null;
    return (context, target) async {
      // Taken now: the context may be gone once the location is known.
      final router = GoRouter.of(context);
      final from = ModalRoute.of(context);
      final location = await notificationTargetLocation(
        target,
        households: households,
      );
      if (!lease.isLive) return;
      if (from != null && !from.isCurrent) return;
      await router.push<void>(location);
    };
  }

  Widget _buildHome(BuildContext context, ActiveServer active) {
    final container = active.container;
    final canReadCollection = _canReadCollection(container);
    final canBrowseGames = _canBrowseGames(container);
    final canReadEvents = _canReadEvents(container);

    // Everything home shows is resolved here, once, and not in the access
    // builder below (#456). The session's access closes its changes when the
    // user scope pops, while home is still on its way out, and a StreamBuilder
    // rebuilds on that. By then the user's services are gone, so a builder
    // that resolved them threw on every sign-out. Ignoring the close alone
    // would leave an answer that lands in the frame before the pop, which
    // rebuilds after it.
    //
    // #190: shown while anything is stuck, under the same gate as the screen
    // it opens, so it never leads to one that can't appear.
    final notice = _canRecoverStuckChanges(container)
        ? StuckSyncOpsNotice(
            queue: container.get<SyncQueueRepository>(),
            padding: EdgeInsets.only(bottom: BgeTokens.of(context).spaceLg),
            onReview: (ctx) => ctx.push(AppRoutes.stuckChanges),
          )
        : null;
    final upcomingEvents = canReadEvents
        ? _buildUpcomingEvents(container)
        : null;
    final stats = canReadCollection ? _buildStats(container) : null;
    final newestGames = canBrowseGames ? _buildNewestGames(container) : null;
    final somethingToPlay = canBrowseGames
        ? _buildSomethingToPlay(container)
        : null;

    final bell = _notificationsBell(container);

    HomeScreen home({bool canConnect = false}) => HomeScreen(
      notice: notice,
      upcomingEvents: upcomingEvents,
      stats: stats,
      newestGames: newestGames?.call(canConnect: canConnect),
      somethingToPlay: somethingToPlay,
      headerAction: bell,
    );

    // #617: a server with no games offers the connect card while the access
    // allows read and create: the card opens the DataGateway list, which
    // needs read, to add one there, which needs create. A failed ask
    // keeps the last answer, so the card doesn't come and go over a blip. The
    // sections keep their keys through this rebuild, so that an answer
    // landing reads nothing again.
    //
    // The builder reads the repository, not the snapshot. A user switched in
    // place goes through the splash (#432, see [_homeSession]), so home's
    // elements survive the switch only when it completes within a frame. When
    // they do, a StreamBuilder handed another stream keeps the last stream's
    // value until the new one emits: the departing user's access, which the
    // arriving user's may never replace. Reading the repository holds either
    // way.
    final access = _callerAccess(container);
    if (access == null) return home();
    return StreamBuilder<CallerAccess>(
      stream: access.changes,
      builder: (_, _) {
        final current = access.current;
        final mayRead = current.allows(
          ResourceType.dataGateway,
          AccessAction.read,
        );
        return home(
          canConnect:
              mayRead &&
              current.allows(ResourceType.dataGateway, AccessAction.create),
        );
      },
    );
  }

  /// Home's upcoming events (#613), for a [container] holding the user-session
  /// [EventRepository]. Keyed on it, so that another user's session is a new
  /// section with its own readers.
  ///
  /// The remote is optional, as the detail's is: with none, the section shows
  /// the user's own events and its empty text.
  Widget _buildUpcomingEvents(DependencyContainer container) {
    final repository = container.get<EventRepository>();
    return UpcomingEventsSection(
      key: ObjectKey(repository),
      repository: repository,
      households: () => _eventHouseholds(container),
      hydration: _eventHydration(container),
      onRetry: _eventsRetry(container),
      remote: container.isRegistered<EventRemoteDataSource>()
          ? container.get<EventRemoteDataSource>()
          : null,
      connectivity: _rootConnectivity(),
      onOpen: _openEvent,
      onOpenEvents: (ctx) => unawaited(ctx.push<void>(AppRoutes.events)),
    );
  }

  /// Home's "Your stats" card (#614), for a [container] holding the
  /// user-session [GameCollectionRepository]. Keyed on it, so that another
  /// user's session is a new card with its own count.
  ///
  /// Both hydrates' statuses go in wherever they are registered. With none the
  /// card reads the cache as settled, and a "0 games" or the household prompt
  /// would show before the first hydrate had landed.
  Widget _buildStats(DependencyContainer container) {
    final collection = container.get<GameCollectionRepository>();
    return StatsCard(
      key: ObjectKey(collection),
      collection: collection,
      collectionHydration:
          container.isRegistered<GameCollectionHydrationStatus>()
          ? container.get<GameCollectionHydrationStatus>().watch()
          : null,
      households: () => _eventHouseholds(container),
      householdHydration: container.isRegistered<HouseholdHydrationStatus>()
          ? container.get<HouseholdHydrationStatus>().watch()
          : null,
      pool: _householdRemote(container),
      connectivity: _rootConnectivity(),
      onOpenHouseholds: (ctx) => unawaited(ctx.push<void>(AppRoutes.household)),
    );
  }

  /// Home's "Recently added" row (#615), for a [container] holding the
  /// [GamesRemoteDataSource]. On native the remote is the server's and
  /// outlives a user (a web session has its own, #587), so the row is keyed
  /// on the session's games cache: another user's session is a new row.
  /// `canConnect` offers the #617 card on a server with no games.
  ///
  /// Resolves what the row reads now, and returns it for a `canConnect`. That
  /// follows the session's access, so home builds the row again as the answer
  /// changes, and by then the user scope may have popped (#456).
  ///
  /// "See all" is a push, because the browse screen reads its sort once, when
  /// it mounts. A cover opens the game's quick look: see [_openQuickLook].
  Widget Function({required bool canConnect}) _buildNewestGames(
    DependencyContainer container,
  ) {
    final remote = container.get<GamesRemoteDataSource>();
    final cache = _gamesCache(container);
    final connectivity = _rootConnectivity();
    final openQuickLook = _openQuickLook(container);
    return ({required canConnect}) => NewestGamesSection(
      key: ObjectKey(cache ?? remote),
      remote: remote,
      cache: cache,
      connectivity: connectivity,
      gone: _gamesFoundGone.stream,
      onOpen: openQuickLook,
      onSeeAll: (ctx) =>
          unawaited(ctx.push<void>(AppRoutes.gamesSorted(GameSort.newest))),
      onConnectDataGateway: canConnect
          ? (ctx) => unawaited(ctx.push<void>(AppRoutes.adminDataGateways))
          : null,
    );
  }

  /// Home's "Something to play" row (#616), for a [container] holding the
  /// [GamesRemoteDataSource]. On native the remote outlives a user (a web
  /// session has its own, #587), so the row is keyed on the session's
  /// [GameCollectionRepository], where half of its draw comes from: another
  /// user's session is a new row. Without one, on the session's games cache
  /// as [_buildNewestGames]'s is, and without that, on the remote.
  /// A cover opens the game's quick look: see [_openQuickLook].
  Widget _buildSomethingToPlay(DependencyContainer container) {
    final remote = container.get<GamesRemoteDataSource>();
    final collection = container.isRegistered<GameCollectionRepository>()
        ? container.get<GameCollectionRepository>()
        : null;
    return SomethingToPlaySection(
      key: ObjectKey(collection ?? _gamesCache(container) ?? remote),
      remote: remote,
      pool: _householdRemote(container),
      collection: collection,
      households: () => _eventHouseholds(container),
      connectivity: _rootConnectivity(),
      gone: _gamesFoundGone.stream,
      onOpen: _openQuickLook(container),
    );
  }

  /// The #300 retry, for both household screens: the session-scoped
  /// [HouseholdRefresher] the hydrate installer registers, or null where
  /// this composition runs no drain — any container without a household
  /// client, which since #125 is no shipping one (see
  /// `HouseholdHydrateInstaller`).
  ///
  /// Optional for the same reason `onCreate` is: a screen that cannot
  /// refresh should say the list may be stale and offer nothing to press,
  /// rather than a button that does nothing.
  ///
  /// Not the [SessionRehydrator] the shell drives on a connectivity edge: that
  /// seam skips an entry whose pass is already running (#302), which is right
  /// for a trigger nobody pressed and wrong for a button someone is waiting on.
  /// Both end at the same pass and the same status.
  ///
  /// Resolved per route build, like everything else here — a callback
  /// captured across a session change would hold a disposed scope's
  /// hydrator.
  Future<void> Function()? _householdRetry(DependencyContainer container) =>
      container.isRegistered<HouseholdRefresher>()
      ? container.get<HouseholdRefresher>().refresh
      : null;

  /// The #300 re-hydrate-on-entry trigger: the session's [SessionRehydrator],
  /// or null where this composition has no re-hydrate seam at all. Both
  /// platforms compose one now (#302 native, #137 web); shell tests without a
  /// user scope do not.
  ///
  /// **The opposite call from [_householdRetry], on purpose.** A press gets the
  /// household's own pass, because the rehydrator drops a pass while one is
  /// running (#302) and "I pressed it and nothing happened" is the one outcome
  /// a manual affordance cannot afford. An entry gets the rehydrator, because
  /// that skip is exactly right for something nobody pressed, and because the
  /// staleness window that decides whether to do any work lives in the
  /// registry's `isStale` (#300) rather than being re-answered here.
  ///
  /// On both platforms the rehydrator also holds the sync-queue drain (#121,
  /// #447), so entering the household list drives that too, when it has
  /// something to send. That is a trigger behaving like a trigger; the button
  /// deliberately does not (#300).
  VoidCallback? _householdEntryRefresh(DependencyContainer container) {
    if (!container.isRegistered<SessionRehydrator>()) return null;
    final rehydrator = container.get<SessionRehydrator>();

    // Resolved per route build, like the retry above, and the pass itself goes
    // through the shell's shared guard. That guard is what makes this safe to
    // call from a `BlocProvider.create` (#300) — it runs during a build, so
    // nothing here may throw into that frame, and nothing may emit
    // synchronously either. Neither does: the drain's first status update is
    // delivered by a broadcast controller.
    return () => startDetachedRehydrate(
      trigger: 'household_entry',
      resolve: () => rehydrator,
    );
  }

  /// The #269 household-list wiring: resolves the [HouseholdRepository]
  /// (per-user session scope, #135) from the *active server's* scoped
  /// container, plus the optional [HouseholdHydrationStatus] the hydrate
  /// installer publishes (#267/#269). Null (→ `NotYetAvailableScreen`) when no
  /// active server is resolvable or its container carries no repository (tests
  /// without a scope; no active user session — on either platform, since #137
  /// gave web the same user tier).
  ///
  /// Two things are deliberately *optional* here where the create route
  /// requires them:
  ///
  /// - the **hydration status** is absent on any composition that runs no
  ///   drain, and the screen reads absent as settled rather than as
  ///   forever-loading;
  /// - the **sender** decides only whether `onCreate` is offered, because
  ///   the create route needs it to send (#121). A container without one
  ///   still gets a working list (#269), which is the whole reason this
  ///   route's gate is narrower than the create route's.
  ///
  /// Captured-instance lifetime is the create route's, for the create
  /// route's reasons: a session ending disposes the repository and the auth
  /// redirect pops this route. A `watch*` subscription racing that window
  /// **closes** (`WatchDisposal` closes vended streams rather than erroring
  /// them), which the list bloc reads as "no more answers" — freezing rows
  /// it already has, or surfacing its error state when it never got any.
  Widget? _buildHouseholdListRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<HouseholdRepository>()) return null;

    final hydration = container.isRegistered<HouseholdHydrationStatus>()
        ? container.get<HouseholdHydrationStatus>().watch()
        : null;

    return HouseholdListScreen(
      repository: container.get<HouseholdRepository>(),
      hydration: hydration,
      onRetry: _householdRetry(container),
      onEnter: _householdEntryRefresh(container),
      onCreate: container.isRegistered<SyncOperationSender>()
          ? (ctx) => ctx.push(AppRoutes.householdCreate)
          : null,
      // #270: rows became controls when there was somewhere for them to
      // go. Unconditional, unlike `onCreate` — the detail route's guard is
      // this route's own, so any container that can render the list can
      // render a row's destination.
      onOpen: (ctx, householdId) =>
          ctx.push(AppRoutes.householdDetailOf(householdId)),
      // #461: the Recently deleted row, for every user, wherever this
      // composition can build its page.
      onOpenRecentlyDeleted: _canOpenRecentlyDeleted(container)
          ? (ctx) =>
                unawaited(ctx.push<void>(AppRoutes.householdRecentlyDeleted))
          : null,
    );
  }

  /// Whether [container] holds what the Recently deleted page needs (#461):
  /// the household client that reads the list, and the session's restorer
  /// that each row's Restore goes through.
  bool _canOpenRecentlyDeleted(DependencyContainer container) =>
      _householdRemote(container) != null &&
      _householdRestorer(container) != null;

  /// The #461 Recently deleted wiring: the deleted households the user can
  /// still restore. Null (→ `NotYetAvailableScreen`) without an active
  /// server, or where [_canOpenRecentlyDeleted] says this composition lacks
  /// something the page needs.
  ///
  /// The page reads the server when it opens, never the household cache
  /// (#413), so unlike the list it needs no [HouseholdRepository]. A
  /// restore goes through the session's [HouseholdRestorer], whose refresh
  /// brings the household back into the cache. One that lands after the
  /// page has gone is said only while the session's lease is live (#694).
  Widget? _buildHouseholdRecentlyDeletedRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    final remote = _householdRemote(container);
    final restorer = _householdRestorer(container);
    if (remote == null || restorer == null) return null;

    return RecentlyDeletedScreen(
      remote: remote,
      restorer: restorer,
      session: _sessionLease(container),
    );
  }

  /// The #270 household-detail wiring. Resolves the same user-session
  /// [HouseholdRepository] and optional [HouseholdHydrationStatus] as
  /// [_buildHouseholdListRoute], and guards on the repository alone for the
  /// same reason (#269): the detail screen reads the local cache and never
  /// calls the server to show itself. The member actions it offers (#480,
  /// #478) do, and are left out where their client is not registered.
  ///
  /// [householdId] arrives from the path, unvalidated. Nothing checks it
  /// here — an unreadable id is exactly what the screen's not-found state
  /// is for, and the repository's membership gate makes "malformed",
  /// "not yours" and "deleted" one answer anyway.
  ///
  /// Captured-instance lifetime is the list route's, and so is the
  /// behaviour when a session ends under it: the scope pop disposes the
  /// repository, the vended `watch*` streams **close** rather than error,
  /// and the detail bloc freezes what it had while the auth redirect pops
  /// the route.
  Widget? _buildHouseholdDetailRoute(BuildContext context, String householdId) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<HouseholdRepository>()) return null;

    final hydration = container.isRegistered<HouseholdHydrationStatus>()
        ? container.get<HouseholdHydrationStatus>().watch()
        : null;

    return HouseholdDetailScreen(
      householdId: householdId,
      repository: container.get<HouseholdRepository>(),
      hydration: hydration,
      onRetry: _householdRetry(container),
      // A pop, not a `go` to the list (#308). The route is the list's child,
      // so there is always a list beneath it: the pushed one on the drawer
      // path, where a `go` would also have dropped home, and the one
      // go_router builds for a `go` straight here.
      onBack: (ctx) => ctx.pop(),
      // #1272: the settings button, for every role. The screen leaves it out
      // for a household the server does not know yet. The settings route is
      // this one's child, so it is pushed onto this screen's navigator, where
      // a departure's `popUntil` finds it.
      onOpenSettings: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.householdSettingsOf(id))),
      // #1272: a Leave on the settings screen holds this screen on its last
      // drawing, and then this screen pops both.
      departures: _householdDepartures(container),
      // #489: the count of invites awaiting approval, which the screen
      // shows on its settings button (#1272) to a viewer who may manage
      // invites.
      invites: _inviteClient(container),
      // #499: New event, opening the create form in this household. The
      // screen itself offers it only to a viewer whose role may create one,
      // and not for a household the server does not know yet; here it is
      // only whether this composition can create one.
      onNewEvent: _canCreateEvents(container)
          ? (ctx, id) => unawaited(
              ctx.push<void>(AppRoutes.eventCreateOf(householdId: id)),
            )
          : null,
      // #480, #478: the menu on a member's row, with its Make owner. The
      // screen itself decides who sees it, by the role table (#483), and for
      // a household the server does not know yet; here it is only whether
      // this composition can send the change and read the households again
      // after it. The screen offers no menu without both.
      members: _memberClient(container),
      // A role change, a removal or a transfer is sent straight to the
      // server (#122), so the household list is read again afterwards, as
      // after a join.
      onMembershipChanged: _afterMembershipChange(container),
      // #503: the household's upcoming events. The screen itself leaves the
      // block out for a household the server does not know yet; here it is
      // only whether this composition has an event cache to list from.
      eventsSection: _householdEventsSection(container),
      // #492: the household's Games entry. The screen itself leaves it out
      // for a household the server does not know yet; here it is only
      // whether this composition has a game pool cache to count from.
      gamesEntry: _householdGamesEntry(container),
    );
  }

  /// The #1272 household-settings wiring: what left the household screen to
  /// keep it to its members, its events and its games. Resolves the same
  /// user-session [HouseholdRepository] and optional
  /// [HouseholdHydrationStatus] as [_buildHouseholdDetailRoute], and guards on
  /// the repository alone for the same reason: the screen reads the local
  /// cache to show itself. Each action it offers calls the server, and is
  /// left out where its client is not registered.
  ///
  /// The route is the household's child, so the household's screen is always
  /// beneath this one, on the same navigator, including after a `go` straight
  /// here. A Leave or a Delete holds both on their last drawing through the
  /// session's [HouseholdDepartures], and the household's screen pops both
  /// once the cache is written. Without the departures nothing could take the
  /// household's screen away with this one, and it would draw the not-found
  /// page as it came back into view, so Leave and Delete are offered only
  /// with them.
  ///
  /// Captured-instance lifetime is the detail route's. A leave or a delete
  /// that lands after the screen has gone is said only while the session's
  /// lease is live (#694). The session's [HouseholdRestorer], behind the
  /// delete's Undo, outlives the screen, as the Undo does (#413).
  Widget? _buildHouseholdSettingsRoute(
    BuildContext context,
    String householdId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<HouseholdRepository>()) return null;

    final hydration = container.isRegistered<HouseholdHydrationStatus>()
        ? container.get<HouseholdHydrationStatus>().watch()
        : null;
    final departures = _householdDepartures(container);

    return HouseholdSettingsScreen(
      householdId: householdId,
      repository: container.get<HouseholdRepository>(),
      session: _sessionLease(container),
      hydration: hydration,
      onRetry: _householdRetry(container),
      // A pop, as the household screen's (#308): the household is always
      // beneath. After a Leave or a Delete the household screen pops this one
      // instead.
      onBack: (ctx) => ctx.pop(),
      // The not-found page's Back to households. The household screen
      // beneath reads the same cache and would only show that page again,
      // so both go, by pops, which keep whatever is beneath the list.
      onBackToHouseholds: (ctx) => GoRouter.of(ctx)
        ..pop()
        ..pop(),
      departures: departures,
      // #455, #489: the invites entry with its awaiting-approval count. The
      // screen itself hides it from a viewer who may not manage invites and
      // for a household the server does not know yet; here it is only
      // whether this composition can reach them.
      invites: _inviteClient(container),
      onOpenInvites: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.householdInvitesOf(id))),
      // #476: Edit. The screen itself hides it from a viewer who may not
      // edit and for a household the server does not know yet; here it is
      // only whether this composition can build the form, so a composition
      // that can't is not offered a way to a placeholder. Pushed, so it
      // lands above this screen.
      onEdit: _canEditHouseholds(container)
          ? (ctx, id) =>
                unawaited(ctx.push<void>(AppRoutes.householdEditOf(id)))
          : null,
      // #569: a member's Invite row. The screen itself offers it only to a
      // member whose household's policy lets members invite; here it is
      // only whether this composition can build the send form.
      onInvite: _canSendInvites(container)
          ? (ctx, id) =>
                unawaited(ctx.push<void>(AppRoutes.householdInviteSendOf(id)))
          : null,
      // #493: the viewer's own collection sharing and excluded games. The
      // screen itself leaves the block out for a household the server does
      // not know yet; here it is only whether this composition has a
      // sharing store and a signed-in user to write it for.
      sharingSection: _householdSharingSection(container),
      // #479: Leave, in the Danger zone. The screen itself decides who sees
      // it, by the role table (#483), and for a household the server does
      // not know yet; here it is whether this composition can send it, read
      // the households again after it, and take both screens away. A leave
      // is sent straight to the server (#122), so the household list is read
      // again afterwards, as after a join.
      members: departures == null ? null : _memberClient(container),
      onMembershipChanged: _afterMembershipChange(container),
      // #477: Delete, after Leave, offered to owners by the role table, on
      // the same terms as Leave: sent straight to the server, the households
      // read again afterwards, and both screens taken away.
      households: departures == null ? null : _householdRemote(container),
      // #413: the Undo on "Deleted ‹name›". Without the session's restorer
      // the bar says it was deleted, with no Undo.
      restorer: _householdRestorer(container),
      // #413: asked as the Undo is pressed, so an Undo offline says it needs
      // a connection at once, rather than once its request has timed out.
      isOnline: _deviceOnline,
    );
  }

  /// Whether the root's [ConnectivityService] says the device has a
  /// connection, asked at the moment it is needed. No service, or one that
  /// can't tell ([ConnectivityState.unknown]), counts as online, as the
  /// offline strip does.
  bool _deviceOnline() =>
      _rootConnectivity()?.current != ConnectivityState.offline;

  /// The session's restorer (#413), or null where [container] registers
  /// none. The household hydrate installer registers it with the user's
  /// session.
  static HouseholdRestorer? _householdRestorer(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdRestorer>()
      ? container.get<HouseholdRestorer>()
      : null;

  /// The session's households on their way out (#1272), or null where
  /// [container] registers none. The household hydrate installer registers
  /// them with the user's session.
  static HouseholdDepartures? _householdDepartures(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdDepartures>()
      ? container.get<HouseholdDepartures>()
      : null;

  /// The household screen's events block (#503), or null where [container]
  /// holds no user-session [EventRepository], which leaves the block out.
  ///
  /// Keyed on the repository, as home's section is (#613): the section reads
  /// its inputs once, so another user's session must be a new one. The sync
  /// is optional: without it the section shows the cache and reads nothing.
  HouseholdBlockBuilder? _householdEventsSection(
    DependencyContainer container,
  ) {
    if (!container.isRegistered<EventRepository>()) return null;

    final repository = container.get<EventRepository>();
    final sync = container.isRegistered<HouseholdEventsSync>()
        ? container.get<HouseholdEventsSync>()
        : null;
    return (context, householdId) => HouseholdEventsSection(
      key: ObjectKey(repository),
      repository: repository,
      householdId: householdId,
      sync: sync,
      onOpen: _openEvent,
    );
  }

  /// The household screen's Games entry (#492), or null where [container]
  /// holds no user-session [HouseholdGamePoolRepository], which leaves it
  /// out.
  ///
  /// Keyed on the repository, as the events block is: the entry reads its
  /// inputs once, so another user's session must be a new one. The sync is
  /// optional: without it the entry shows the cached count alone and reads
  /// nothing. With it, showing the entry reads the household's game pool, as
  /// the events block reads its events, and the page it opens reads too.
  HouseholdBlockBuilder? _householdGamesEntry(DependencyContainer container) {
    if (!container.isRegistered<HouseholdGamePoolRepository>()) return null;

    final repository = container.get<HouseholdGamePoolRepository>();
    final sync = _householdGamePoolSync(container);
    return (context, householdId) => HouseholdGamesEntry(
      key: ObjectKey(repository),
      householdId: householdId,
      repository: repository,
      sync: sync,
      onOpen: () => unawaited(
        context.push<void>(AppRoutes.householdGamesOf(householdId)),
      ),
    );
  }

  /// The household settings screen's "Your sharing" section (#493, #1272),
  /// or null where [container] holds no user-session
  /// [CollectionSharingRepository], no [SyncOperationSender] its writes are
  /// sent through at once, or no signed-in user whose member row it reflects,
  /// which leaves it out.
  ///
  /// Keyed on the repository, as the Games entry is: the section reads its
  /// inputs once, so another user's session must be a new one. The sync is
  /// optional: without it the section shows the store and reads nothing.
  /// With it, showing the section reads the viewer's excluded games.
  HouseholdBlockBuilder? _householdSharingSection(
    DependencyContainer container,
  ) {
    if (!container.isRegistered<CollectionSharingRepository>() ||
        !container.isRegistered<HouseholdRepository>() ||
        !container.isRegistered<SyncOperationSender>() ||
        !container.isRegistered<UserSessionScope>()) {
      return null;
    }
    final userId = container.get<UserSessionScope>().activeUserId;
    if (userId == null) return null;

    final repository = container.get<CollectionSharingRepository>();
    final households = container.get<HouseholdRepository>();
    final sender = container.get<SyncOperationSender>();
    final sync = container.isRegistered<ExcludedGamesSync>()
        ? container.get<ExcludedGamesSync>()
        : null;
    return (context, householdId) => CollectionSharingSection(
      key: ObjectKey(repository),
      householdId: householdId,
      repository: repository,
      households: households,
      sender: sender,
      sync: sync,
      currentUserId: userId,
      onExcludeGames: () => unawaited(
        context.push<void>(AppRoutes.householdExcludeGamesOf(householdId)),
      ),
    );
  }

  /// The session's game pool reads (#492), or null where this composition
  /// registers none.
  static HouseholdGamePoolSync? _householdGamePoolSync(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdGamePoolSync>()
      ? container.get<HouseholdGamePoolSync>()
      : null;

  /// What a screen runs once a change to a household's membership has
  /// answered, a join (#455), a role change or removal (#480), a transfer
  /// (#478) or a leave (#479):
  /// `refreshAfterMembershipChange` over the [HouseholdRefresher] and the
  /// optional [HouseholdHydrationStatus] the hydrate installer registers.
  /// Null where no refresher is registered, which means no drain to run, and
  /// the household list then comes with the next pass that does.
  ///
  /// Both are resolved here, as [_householdRetry] does, not when the change
  /// answers. By then the session may have ended, and a lookup would throw
  /// or reach the next user's scope.
  Future<void> Function()? _afterMembershipChange(
    DependencyContainer container,
  ) {
    if (!container.isRegistered<HouseholdRefresher>()) return null;

    final refresher = container.get<HouseholdRefresher>();
    final status = container.isRegistered<HouseholdHydrationStatus>()
        ? container.get<HouseholdHydrationStatus>()
        : null;
    return () => refreshAfterMembershipChange(refresher, status);
  }

  /// The per-server invite client (#455), or null where this composition
  /// has none.
  HouseholdInviteRemoteDataSource? _inviteClient(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdInviteRemoteDataSource>()
      ? container.get<HouseholdInviteRemoteDataSource>()
      : null;

  /// The per-server party invite client (#511), which reads and answers the
  /// invites sent to the user, and reads and withdraws those they sent, of
  /// every kind, or null where this composition has none.
  PartyInviteRemoteDataSource? _partyInviteClient(
    DependencyContainer container,
  ) => container.isRegistered<PartyInviteRemoteDataSource>()
      ? container.get<PartyInviteRemoteDataSource>()
      : null;

  /// The per-server event invite client (#1119), which sends an event's
  /// invites, lists its open ones and revokes another person's, or null
  /// where this composition has none.
  EventInviteRemoteDataSource? _eventInviteClient(
    DependencyContainer container,
  ) => container.isRegistered<EventInviteRemoteDataSource>()
      ? container.get<EventInviteRemoteDataSource>()
      : null;

  /// Whether [container] holds what the #455 send-invite form needs: the
  /// per-server invite client the invite is sent through, the user-session
  /// [HouseholdRepository] that says who is looking, and the per-server
  /// [UserRemoteDataSource] person mode searches through (#499). A session
  /// holds all three on either platform.
  ///
  /// The one gate for the form's route and every way in to it, the
  /// household screen's Invite row and the invites' Invite button, so
  /// nothing offers a way to a placeholder.
  static bool _canSendInvites(DependencyContainer container) =>
      container.isRegistered<HouseholdInviteRemoteDataSource>() &&
      container.isRegistered<HouseholdRepository>() &&
      container.isRegistered<UserRemoteDataSource>();

  /// Whether this composition can build the household edit form (#476): the
  /// per-server household remote the save is sent through, the user-session
  /// [HouseholdRepository] that holds the household and says who is looking,
  /// and the per-server [LanguageRemoteDataSource] the form's language picker
  /// reads (#123). A session holds all three on either platform.
  ///
  /// The one gate for the form's route and the household screen's Edit, so
  /// nothing offers a way to a placeholder.
  static bool _canEditHouseholds(DependencyContainer container) =>
      container.isRegistered<HouseholdRemoteDataSource>() &&
      container.isRegistered<HouseholdRepository>() &&
      container.isRegistered<LanguageRemoteDataSource>();

  /// The per-server member client (#480), or null where this composition
  /// has none. A role change or a removal is sent through it, straight to the
  /// server and never queued (#122).
  HouseholdMemberRemoteDataSource? _memberClient(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdMemberRemoteDataSource>()
      ? container.get<HouseholdMemberRemoteDataSource>()
      : null;

  /// The per-server household remote, or null where this composition has
  /// none. Home's sections read the households' game pool through it (#614,
  /// #616).
  HouseholdRemoteDataSource? _householdRemote(DependencyContainer container) =>
      container.isRegistered<HouseholdRemoteDataSource>()
      ? container.get<HouseholdRemoteDataSource>()
      : null;

  /// The #476 household-edit wiring. Null (→ `NotYetAvailableScreen`)
  /// without an active server, or where [_canEditHouseholds] says this
  /// composition lacks something the form needs.
  ///
  /// Not gated on the viewer's role: a deep link by someone who may not
  /// edit reaches the screen, which says only owners and admins can.
  /// Leaving after a save is a pop: the route is the detail screen's
  /// child, and the detail screen shows the cached answer. A household
  /// that is gone, or an edit the server refuses, runs the households'
  /// own pass, as the refresh banner's retry does.
  Widget? _buildEditHouseholdRoute(BuildContext context, String householdId) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!_canEditHouseholds(container)) return null;

    final session = _sessionLease(container);
    return EditHouseholdScreen(
      householdId: householdId,
      repository: container.get<HouseholdRepository>(),
      remote: container.get<HouseholdRemoteDataSource>(),
      languages: container.get<LanguageRemoteDataSource>(),
      session: session,
      onRefresh: _householdRetry(container),
      onSaved: (ctx) => leaveIfCurrent(ctx, session, () => ctx.pop()),
    );
  }

  /// The #492 game pool wiring. Null (→ `NotYetAvailableScreen`) without
  /// an active server, the user-session [HouseholdGamePoolRepository], or a
  /// signed-in user to say which games are the viewer's own. The repository
  /// is installed with the user's session, so where it is, so is the user.
  ///
  /// Not gated on membership: a deep link by someone outside the household
  /// shows what this device holds for it, which is nothing, and the read
  /// it starts is refused. No `onBack`: the page's one way back, where its
  /// cache can't be read and no read can run, pops its own route, and this
  /// composition always has the read.
  Widget? _buildHouseholdGamesRoute(BuildContext context, String householdId) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<HouseholdGamePoolRepository>() ||
        !container.isRegistered<UserSessionScope>()) {
      return null;
    }
    final userId = container.get<UserSessionScope>().activeUserId;
    if (userId == null) return null;

    final repository = container.get<HouseholdGamePoolRepository>();
    return HouseholdGamePoolScreen(
      // The page reads its inputs once. go_router keeps it when only the id
      // changes, so a `go` to another household's games needs the key to
      // read that household's instead; another user's session, the
      // repository, needs it too.
      key: ValueKey((householdId, repository)),
      householdId: householdId,
      repository: repository,
      sync: _householdGamePoolSync(container),
      currentUserId: userId,
    );
  }

  /// The #493 Exclude games wiring. Null (→ `NotYetAvailableScreen`)
  /// without an active server, the user-session
  /// [CollectionSharingRepository] the picks are excluded through, the
  /// [GameCollectionRepository] they are picked from, or the
  /// [SyncOperationSender] each exclusion is sent through at once. All three
  /// are installed with the user's session.
  ///
  /// Not gated on membership: a deep link by someone outside the household
  /// reaches the page, and excluding there fails and says so. The page pops
  /// its own route once the picks are excluded.
  Widget? _buildHouseholdExcludeGamesRoute(
    BuildContext context,
    String householdId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<CollectionSharingRepository>() ||
        !container.isRegistered<GameCollectionRepository>() ||
        !container.isRegistered<SyncOperationSender>()) {
      return null;
    }
    return ExcludeGamesScreen(
      householdId: householdId,
      collection: container.get<GameCollectionRepository>(),
      sharing: container.get<CollectionSharingRepository>(),
      sender: container.get<SyncOperationSender>(),
    );
  }

  /// The #455 household-invites wiring. Null (→ `NotYetAvailableScreen`)
  /// without an active server, the invite client, or the user-session
  /// [HouseholdRepository] that says who is looking. Its Invite button opens
  /// the send form where [_canSendInvites] says it builds.
  ///
  /// Not gated on the viewer's role: a deep link by someone the server
  /// refuses reaches the screen, which says only owners and admins can see
  /// the invites.
  Widget? _buildHouseholdInvitesRoute(
    BuildContext context,
    String householdId, {
    required bool awaitingApproval,
    required bool declined,
  }) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    final invites = _inviteClient(container);
    if (invites == null || !container.isRegistered<HouseholdRepository>()) {
      return null;
    }

    return HouseholdInviteListScreen(
      householdId: householdId,
      remote: invites,
      repository: container.get<HouseholdRepository>(),
      initialFilter: awaitingApproval
          ? HouseholdInviteFilter.awaitingApproval
          : declined
          ? HouseholdInviteFilter.declined
          : HouseholdInviteFilter.open,
      onInvite: _canSendInvites(container)
          ? (ctx) => unawaited(
              ctx.push<void>(AppRoutes.householdInviteSendOf(householdId)),
            )
          : null,
    );
  }

  /// The #455 send-invite wiring. Null (→ `NotYetAvailableScreen`) without
  /// an active server, or where [_canSendInvites] says this composition
  /// can't build it.
  ///
  /// The form offers roles by who is looking and, for a member, by the
  /// household's member invite policy (#569). Both are cache reads; the
  /// screen takes the answers rather than reading them, so it stays
  /// synchronous. A send refused with 403 runs the households' own pass, as
  /// an edit refused with 403 does, and the form redraws from what it
  /// brings back.
  ///
  /// The route is the detail screen's child. An owner or admin leaves after
  /// a send by a pop, back to the invites they pushed it from, which read
  /// themselves again as they come back into view, or to the household. A
  /// member, or anyone else who can't read the household's invites by the
  /// time the send lands, goes back to the household and on to the Sent
  /// screen instead, so Back from it returns to the household (#569).
  Widget? _buildSendHouseholdInviteRoute(
    BuildContext context,
    String householdId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!_canSendInvites(container)) return null;

    return _SendHouseholdInviteRoute(
      // A new household is a new read of who is looking. Without the key, a
      // `go` between two households' forms would offer the first one's
      // roles until the second read lands.
      key: ValueKey<String>(householdId),
      householdId: householdId,
      repository: container.get<HouseholdRepository>(),
      remote: container.get<HouseholdInviteRemoteDataSource>(),
      users: container.get<UserRemoteDataSource>(),
      session: _sessionLease(container),
      onRefresh: _householdRetry(container),
    );
  }

  /// The #455 invite-inbox wiring. Null (→ `NotYetAvailableScreen`)
  /// without an active server, the party invite client (#511), or the
  /// user-session [HouseholdRepository], which keeps it to a live session
  /// as the drawer entry's gate does.
  ///
  /// After a household's accept, the household arrives through the hydrate:
  /// one pass, or two when one was already running (see
  /// `refreshAfterMembershipChange`, which [_afterMembershipChange] wires).
  /// After an event's (#511), the event arrives through a pass that starts
  /// after the accept, waiting out one already running, which may have read
  /// the events before it (see [_afterAttending]). Either is skipped where
  /// the session has no such pass, and the change then comes with the next
  /// one that runs.
  ///
  /// Both are resolved here rather than when the accept answers, for
  /// [_afterMembershipChange]'s reason: by then the session may have ended.
  Widget? _buildInviteInboxRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    final invites = _partyInviteClient(container);
    if (invites == null || !container.isRegistered<HouseholdRepository>()) {
      return null;
    }

    final afterJoin = _afterMembershipChange(container);
    final afterAttend = _afterAttending(container);

    return InviteInboxScreen(
      remote: invites,
      onAccepted: afterJoin == null && afterAttend == null
          ? null
          : (accepted) => switch (accepted) {
              JoinedHousehold() => afterJoin?.call() ?? Future<void>.value(),
              JoinedEvent() => afterAttend?.call() ?? Future<void>.value(),
            },
      onOpenHousehold: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.householdDetailOf(id))),
      onOpenEvent: _openEvent,
      onOpenSent: (ctx) => unawaited(ctx.push<void>(AppRoutes.invitesSent)),
    );
  }

  /// The #1213 friends wiring, behind [_canReadFriends]: null where no active
  /// server is resolvable or its session has no friendship store.
  ///
  /// The screen opens on the tab [tab] names, the location's
  /// [AppRoutes.friendsTabParam], and on Friends where it names none. Each
  /// tab the user chooses replaces the location: see
  /// [_replaceFriendsLocation].
  ///
  /// Find people (#1212) is pushed above it where [_canFindPeople] holds,
  /// so Back returns to the tab it was opened from.
  Widget? _buildFriendsRoute(BuildContext context, String? tab) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!_canReadFriends(container)) return null;

    return FriendsScreen(
      store: container.get<FriendshipStore>(),
      tab: FriendsTab.values.asNameMap()[tab] ?? FriendsTab.friends,
      onTabChanged: _replaceFriendsLocation,
      onFindPeople: _canFindPeople(container)
          ? (ctx) => unawaited(ctx.push<void>(AppRoutes.friendsFind))
          : null,
    );
  }

  /// The #1212 Find people wiring, behind [_canFindPeople]: null where no
  /// active server is resolvable or its session lacks either half. It
  /// shares the session's [FriendshipStore] with Friends, so what is done
  /// here is on Friends when Back returns there, with no read of its own.
  Widget? _buildFindPeopleRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!_canFindPeople(container)) return null;

    return FindPeopleScreen(
      store: container.get<FriendshipStore>(),
      users: container.get<UserRemoteDataSource>(),
    );
  }

  /// The #487 sent invites, of every kind (#511): the same container
  /// lookups as [_buildInviteInboxRoute], the party invite client and the
  /// [HouseholdRepository], and null under the same conditions, so the two
  /// routes are available together. The screen never reads the
  /// [HouseholdRepository]; it is asked for as the inbox's gate is, because
  /// the user tier registers it, so the route opens only in a live session.
  Widget? _buildSentInvitesRoute(
    BuildContext context, {
    required bool declined,
  }) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    final invites = _partyInviteClient(container);
    if (invites == null || !container.isRegistered<HouseholdRepository>()) {
      return null;
    }

    return SentInvitesScreen(
      remote: invites,
      initialFilter: declined
          ? SentInviteFilter.declined
          : SentInviteFilter.openAndExpired,
    );
  }

  /// The #129 create-household wiring: resolves the [HouseholdRepository]
  /// and the [SyncOperationSender] (both per-user session scope, #135,
  /// #121) from the *active server's* scoped container — not
  /// [BgeApp.rootContainer]. Null (→ `NotYetAvailableScreen`) when no
  /// active server is resolvable or its container lacks either (tests
  /// without a scope; no active user session). Both platforms register the
  /// sender in their user tier, so a real session on either reaches this
  /// route. The inline send goes through it, the delivery path the queue
  /// drain shares, so the two can't both deliver one create.
  ///
  /// ## Captured-repository lifetime (#135)
  ///
  /// The repository instance is captured at route build. If the session
  /// ends while this screen is pushed (sign-out from another surface,
  /// token expiry), the scope pop disposes that instance and the auth
  /// redirect pops this route; a submit racing that window hits the
  /// repository's disposed guard as a StateError, which
  /// `CreateHouseholdBloc` already contains — every repository call runs
  /// under `on Object catch`, surfacing as a logged local-create failure
  /// (or a queued-pending success post-server-create), never an unhandled
  /// error. Accepted rather than resolving per-action: the outcome is
  /// identical (a post-pop resolution would throw not-registered into the
  /// same handlers) for measurably more machinery.
  Widget? _buildCreateHouseholdRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<HouseholdRepository>() ||
        !container.isRegistered<SyncOperationSender>()) {
      return null;
    }

    final session = _sessionLease(container);
    return CreateHouseholdScreen(
      repository: container.get<HouseholdRepository>(),
      sender: container.get<SyncOperationSender>(),
      session: session,
      // #271: the new household's own screen takes the place of the spent
      // form, so back can never land on it again (#162).
      //
      // `pushReplacement`, not `replace` (#271): both drop the top-most page,
      // but `replace` reuses its page key and runs no animation — that is for
      // swapping a route for a variant of itself, not for substituting an
      // unrelated screen.
      //
      // Either way in, the list route is beneath the form, so back pops onto
      // it: the pushed one on the drawer path (list → FAB → create), and the
      // one go_router builds for a `go` straight to the create route, which
      // is the list's child (#308).
      onCreated: (ctx, householdId) {
        // #300: a create makes the local set stale by definition, so the next
        // entry to the list re-hydrates rather than waiting out the remaining
        // window. Cleared here, before the navigation, and not inside the
        // household feature — the invalidation belongs to *mutation*, and this
        // is where mutations are already wired. A member's role change or
        // removal (#480, #122) does the same from the detail route, through
        // `refreshAfterMembershipChange`.
        //
        // Absent on a composition that runs no drain (a container with no
        // household client): nothing to invalidate, and a create must not
        // care.
        //
        // Only while the session that sent it is live (#928): the status is
        // the session's, resolved now, so once a user switch has ended it
        // this is the next user's, whose set the create never touched. A
        // form the user has left still invalidates, as its session's set
        // did change.
        if (session.isLive &&
            container.isRegistered<HouseholdHydrationStatus>()) {
          container.get<HouseholdHydrationStatus>().markStale();
        }
        leaveIfCurrent(
          ctx,
          session,
          () =>
              _replaceSpentForm(ctx, AppRoutes.householdDetailOf(householdId)),
        );
      },
    );
  }

  /// The collection list's retry (#44): the session-scoped
  /// [GameCollectionRefresher] the hydrate installer registers, or null
  /// where this composition runs no collection hydrate, in which case the
  /// banner offers nothing to press.
  ///
  /// The collection's own pass, not the [SessionRehydrator], for
  /// [_householdRetry]'s reason: the rehydrator drops a pass while one is
  /// running, and a button someone pressed must not do nothing.
  Future<void> Function()? _collectionRetry(DependencyContainer container) =>
      container.isRegistered<GameCollectionRefresher>()
      ? container.get<GameCollectionRefresher>().refresh
      : null;

  /// A collection pass that starts after the call, for a discard (#190) and an
  /// edit of a copy (#1134): the list's retry joins a pass in flight, which may
  /// have merged the row's page already.
  Future<void> Function()? _collectionRefreshAfterChange(
    DependencyContainer container,
  ) => container.isRegistered<GameCollectionRefresher>()
      ? container.get<GameCollectionRefresher>().refreshAfterChange
      : null;

  /// The collection list's entry trigger (#44): the session's
  /// [SessionRehydrator], through the shell's shared guard, as
  /// [_householdEntryRefresh] does. The staleness window in the registry
  /// decides whether any work happens. Once #121 registers the sync-queue
  /// drain, entering the list drives that too.
  VoidCallback? _collectionEntryRefresh(DependencyContainer container) {
    if (!container.isRegistered<SessionRehydrator>()) return null;
    final rehydrator = container.get<SessionRehydrator>();
    return () => startDetachedRehydrate(
      trigger: 'collection_entry',
      resolve: () => rehydrator,
    );
  }

  /// The collection-list wiring (#44): resolves the
  /// [GameCollectionRepository] (user-session scope) from the active
  /// server's container, plus the optional [GameCollectionHydrationStatus],
  /// the retry and the entry trigger. Null (→ `NotYetAvailableScreen`) when
  /// no active server is resolvable or its container has no repository.
  ///
  /// Everything is resolved when the route is built rather than held on
  /// this state, as [_buildHouseholdListRoute] does: a callback held across
  /// a session change would reach a disposed scope's hydrator. A mounted
  /// route needs nothing more, because the list's bloc keeps what its first
  /// build gave it, and a session ending under it closes the list's stream
  /// while the auth redirect pops the route.
  ///
  /// Rows open the entry (#46) where the container also has a
  /// [SyncOperationSender], which the entry's edit and removal send
  /// through; without one they stay inert content. The empty state browses
  /// to the catalog (#45) where the active container has one,
  /// [_catalogContainer]'s gate, and offers nothing to press where it
  /// doesn't.
  Widget? _buildCollectionListRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<GameCollectionRepository>()) return null;

    final hydration = container.isRegistered<GameCollectionHydrationStatus>()
        ? container.get<GameCollectionHydrationStatus>().watch()
        : null;

    return GameCollectionListScreen(
      repository: container.get<GameCollectionRepository>(),
      hydration: hydration,
      onOpen: _canWriteCollection(container) ? _openCollectionEntry : null,
      onBrowse: _catalogContainer() == null
          ? null
          : (ctx) => unawaited(ctx.push<void>(AppRoutes.games)),
      onRetry: _collectionRetry(container),
      onEnter: _collectionEntryRefresh(container),
      layouts: _listLayouts(container),
      headerAction: _notificationsBell(container),
    );
  }

  /// One collection entry's detail (#46): the user-session
  /// [GameCollectionRepository] and [SyncOperationSender] from the active
  /// server's container, plus the optional [GameCollectionHydrationStatus],
  /// so an entry the cache doesn't hold yet loads rather than reads as
  /// removed. Null (→ `NotYetAvailableScreen`) when no active server is
  /// resolvable or its container lacks the repository or the sender.
  ///
  /// Both are resolved at each build, as [_buildCollectionListRoute] does:
  /// a reference held across a session change is disposed and throws
  /// `StateError`. "Game details" is offered only where [_catalogContainer]
  /// has a catalog to open it in.
  Widget? _buildCollectionEntryRoute(BuildContext context, String entryId) {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !_canWriteCollection(container)) return null;

    return CollectionEntryScreen(
      // A new entry is a new bloc, which watches and writes the entry it was
      // made for. Without the key, a `go` between two entries keeps the
      // first one's screen, still showing, editing and removing it.
      key: ValueKey<String>(entryId),
      repository: container.get<GameCollectionRepository>(),
      sender: container.get<SyncOperationSender>(),
      session: _sessionLease(container),
      entryId: entryId,
      hydration: container.isRegistered<GameCollectionHydrationStatus>()
          ? container.get<GameCollectionHydrationStatus>().watch()
          : null,
      onOpenGame: _catalogContainer() == null ? null : _openGame,
      // Named by the id the entry was opened on. The copy's page finds an
      // entry that has moved since, as this one does.
      onOpenCopy: !_canOpenCopy(container)
          ? null
          : (ctx, copyId) => unawaited(
              ctx.push<void>(AppRoutes.collectionCopyOf(entryId, copyId)),
            ),
      corrections: _copyCorrections(container),
      // The copy goes with the push, as "Past copies" read it: this device's
      // store doesn't hold it (#1134).
      onOpenPastCopy: !_canOpenCopy(container)
          ? null
          : (ctx, past) => unawaited(
              ctx.push<void>(
                AppRoutes.collectionCopyOf(entryId, past.copy.id),
                extra: past,
              ),
            ),
      // Named by the id the entry has when pressed, which the history reads.
      onOpenRatingHistory: _ratingCorrections(container) == null
          ? null
          : (ctx, id) => unawaited(
              ctx.push<void>(AppRoutes.collectionRatingsOf(id)),
            ),
    );
  }

  /// The history of an entry's rating (#1134): the session's collection
  /// repository, which it only watches, and the history on the server
  /// ([_ratingCorrections]). Null (→ `NotYetAvailableScreen`) where the active
  /// container lacks either, or the entry's own route isn't available.
  Widget? _buildCollectionRatingsRoute(BuildContext context, String entryId) {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !_canWriteCollection(container)) return null;
    final corrections = _ratingCorrections(container);
    if (corrections == null) return null;

    return RatingHistoryScreen(
      // A new entry is a new bloc, as on the entry's own page.
      key: ValueKey<String>(entryId),
      repository: container.get<GameCollectionRepository>(),
      corrections: corrections,
      entryId: entryId,
    );
  }

  /// The history of an entry's rating on the server and its corrections
  /// (#1134), over the server's client. Null where [container] has none. Each
  /// request first asks that the session is still the user's.
  static RatingCorrections? _ratingCorrections(DependencyContainer container) {
    if (!container.isRegistered<GameCollectionRemoteDataSource>()) return null;
    return RatingCorrections(
      remote: container.get<GameCollectionRemoteDataSource>(),
      confirmSession: _confirmSession(container),
    );
  }

  /// The page of one copy of a collection entry (#1134), wired as the entry's
  /// is ([_buildCollectionEntryRoute]) and gated by [_canOpenCopy].
  ///
  /// An edit of the copy goes straight to the server, so the page is handed the
  /// server's client, the check that the session is still this user's, and a
  /// pass that reads the collection after it. A pass in flight may have merged
  /// the entry's page already.
  Widget? _buildCollectionCopyRoute(
    BuildContext context,
    String entryId,
    String copyId, {
    Object? extra,
  }) {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !_canOpenCopy(container)) return null;

    return CopyScreen(
      // A new copy is a new bloc, as a new entry is.
      key: ValueKey<(String, String)>((entryId, copyId)),
      repository: container.get<GameCollectionRepository>(),
      remote: container.get<GameCollectionRemoteDataSource>(),
      sender: container.get<SyncOperationSender>(),
      session: _sessionLease(container),
      entryId: entryId,
      copyId: copyId,
      closeWithEntry: _closeCopyAndEntry,
      hydration: container.isRegistered<GameCollectionHydrationStatus>()
          ? container.get<GameCollectionHydrationStatus>().watch()
          : null,
      confirmSession: _confirmSession(container),
      refresh: _collectionRefreshAfterChange(container),
      corrections: _copyCorrections(container),
      // A copy opened from "Past copies", which a reload doesn't carry.
      past: extra is PastCopy ? extra : null,
    );
  }

  /// A copy's history on the server and its corrections (#1134), over the
  /// active session's collection and game caches and the server's client:
  /// "Past copies" on the entry's page, and taking a copy back, its undo and
  /// earlier versions on the copy's. Null where [container] lacks one of them.
  /// Each request first asks that the session is still the user's.
  static CopyCorrections? _copyCorrections(DependencyContainer container) {
    if (!container.isRegistered<GameCollectionRepository>() ||
        !container.isRegistered<GameRepository>() ||
        !container.isRegistered<GameCollectionRemoteDataSource>()) {
      return null;
    }
    return CopyCorrections(
      collection: container.get<GameCollectionRepository>(),
      games: container.get<GameRepository>(),
      remote: container.get<GameCollectionRemoteDataSource>(),
      confirmSession: _confirmSession(container),
    );
  }

  /// Closes a copy's page and its entry's, which the game's last copy took with
  /// it. The entry's is under the copy's however the copy was opened: it is a
  /// child of the entry's route, and only the entry's page pushes it. So the
  /// user is back where the entry was opened from, the list or another page.
  static void _closeCopyAndEntry(BuildContext context) => Navigator.of(context)
    ..pop()
    ..pop();

  /// What the detail can do with the collection (#45, #708): watch what the
  /// user owns of the game, add it, and open an owned copy. Null, so the
  /// detail shows its platforms as plain labels and offers no add, where
  /// [container] has no [GameCollectionRepository] or no
  /// [SyncOperationSender] to send the add through at once. Both platforms
  /// register both in a user session.
  ///
  /// Nothing is held from the route's build: a reference held across a
  /// session change is disposed (#45's 2026-08-20 amendment, from #150), and
  /// a mounted route keeps these callbacks until it is rebuilt.
  ///
  /// - **The watch** resolves the repository from the server active when the
  ///   page asks for it, once its platforms are known. With none there, or one
  ///   that can't write the collection ([_canWriteCollection]), it reports
  ///   nothing owned. The cache's answer waits for the collection's first
  ///   refresh on this device, and a failed one reads as ownership unknown,
  ///   through [ownershipOnceRefreshed]. The page keeps that one stream while
  ///   it is open, and a session's end routes the page away. A game's quick
  ///   look takes this watch alone (#799), which a session's end closes.
  /// - **The add** resolves the repository and the sender again at each
  ///   press. A press once the active container lacks either does nothing.
  /// - **An owned copy** opens its entry's page, through
  ///   [openCollectionEntries]: two, the physical and the digital copy on one
  ///   platform, open the picker (#709), whose tiles open theirs. Gated at
  ///   each press as the add is.
  GameDetailCollection? _detailCollection(DependencyContainer container) {
    if (!_canWriteCollection(container)) return null;
    DependencyContainer? active() =>
        widget.bootstrapCubit.activeServerScope?.active?.container;
    return GameDetailCollection(
      watchOwned: (platformGameIds) {
        final current = active();
        if (current == null || !_canWriteCollection(current)) {
          return Stream.value(const []);
        }
        final entries = current
            .get<GameCollectionRepository>()
            .watchEntriesForPlatformGames(platformGameIds);
        return current.isRegistered<GameCollectionHydrationStatus>()
            ? ownershipOnceRefreshed(
                entries,
                current.get<GameCollectionHydrationStatus>().watch(),
              )
            : entries;
      },
      onAdd: (context, game, options, {platformGameId}) {
        final current = active();
        if (current == null || !_canWriteCollection(current)) return;
        unawaited(
          showAddToCollectionSheet(
            context,
            repository: current.get<GameCollectionRepository>(),
            sender: current.get<SyncOperationSender>(),
            session: _sessionLease(current),
            game: game,
            options: options,
            platformGameId: platformGameId,
          ),
        );
      },
      onOpenOwned: (context, items) {
        // The entry's page is built from the active container, and shows
        // nothing where it can't write the collection.
        final current = active();
        if (current == null || !_canWriteCollection(current)) return;
        unawaited(
          openCollectionEntries(
            context,
            items: items,
            onOpen: _openCollectionEntry,
            // A picker's copies follow the cache, so a badge goes when its
            // push lands (#960).
            updates: current
                .get<GameCollectionRepository>()
                .watchEntriesForPlatformGames({
                  for (final item in items) item.entry.platformGameId,
                }),
          ),
        );
      },
    );
  }

  /// Opens one collection entry's page (#46). A push, so leaving it returns
  /// to where it was opened from. From a picker's tile, the page removes the
  /// picker once it has arrived (#709).
  static void _openCollectionEntry(BuildContext context, String entryId) =>
      unawaited(context.push<void>(AppRoutes.collectionEntryOf(entryId)));

  /// Whether [container] can write the collection and send what it writes
  /// at once: it has the user-session [GameCollectionRepository] and a
  /// [SyncOperationSender]. Gates every collection write the shell offers:
  /// the detail's collection, with its add (#45, #708), and opening, editing
  /// and removing an entry (#46). Both platforms register both in a user
  /// session.
  static bool _canWriteCollection(DependencyContainer container) =>
      container.isRegistered<GameCollectionRepository>() &&
      container.isRegistered<SyncOperationSender>();

  /// Whether [container] can open a copy's page (#1134): it can write the
  /// collection, and has the server's collection client, which an edit of the
  /// copy goes to. Both platforms register one per server.
  static bool _canOpenCopy(DependencyContainer container) =>
      _canWriteCollection(container) &&
      container.isRegistered<GameCollectionRemoteDataSource>();

  /// The lease of [container]'s user session (#694): what a late outcome asks
  /// before it speaks.
  ///
  /// The registered [SessionLease]. Without one, a composition that hosts
  /// user sessions (it registers a [UserSessionScope]) has no session open,
  /// so the lease is already ended. Reading that as live would let a late
  /// outcome reach the next account, and a wiring gap that drops the lease
  /// should silence a screen's bars, where a test sees it, not leak them.
  /// Only a composition with no user-session scope at all (shell tests) gets
  /// [UnscopedSessionLease]: there is no session there to end.
  static SessionLease _sessionLease(DependencyContainer container) {
    if (container.isRegistered<SessionLease>()) {
      return container.get<SessionLease>();
    }
    return container.isRegistered<UserSessionScope>()
        ? const _NoSessionLease()
        : const UnscopedSessionLease();
  }

  /// The games cache (#42): the user-session [GameRepository], or null where
  /// no user session is active. The catalog screens read the server without
  /// it, and have nothing to show offline.
  static GameRepository? _gamesCache(DependencyContainer container) =>
      container.isRegistered<GameRepository>()
      ? container.get<GameRepository>()
      : null;

  /// The remembered list or thumbnails choice (#710): per user, so null when
  /// no user session is active, and the screens then keep it for the session
  /// only.
  static ListLayoutRepository? _listLayouts(DependencyContainer container) =>
      container.isRegistered<ListLayoutRepository>()
      ? container.get<ListLayoutRepository>()
      : null;

  /// Opens one game from a catalog screen (#42). A push, so leaving the
  /// detail returns to the list or the search the user came from.
  static void _openGame(BuildContext context, String gameId) =>
      unawaited(context.push<void>(AppRoutes.gameDetailOf(gameId)));

  /// Opens a game's quick look from its cover (#707), for a [container]
  /// holding the [GamesRemoteDataSource]. It is a pop-up over the page the
  /// cover is on, not the game's page, so the user stays where they were.
  ///
  /// The remote and the games cache are resolved when this is called, not
  /// per tap, as home resolves everything it shows once, when it builds
  /// (#456). So the quick look reads through the ones its covers were read
  /// through.
  ///
  /// A game the quick look finds gone is told to [_gamesFoundGone], so it
  /// comes down from every list showing it, the shelf it was opened from
  /// included. That holds only while the session the quick look was built
  /// for is live: a read that answers after the session ended, the quick
  /// look still open through its exit, tells no one (#734). The quick look's
  /// title pushes the detail page through [_openGame] (#798). The page
  /// arrives beneath the quick look, which sits over the navigation shell
  /// (#414) and removes itself once the page has arrived, so back from the
  /// page lands where the cover was tapped.
  ///
  /// Its platform chips say which the user owns through the detail page's
  /// watch ([_detailCollection]), so a session that can't write the
  /// collection gets none, and its chips stay plain (#799).
  void Function(BuildContext context, GameQuickLookSeed seed) _openQuickLook(
    DependencyContainer container,
  ) {
    final remote = container.get<GamesRemoteDataSource>();
    final cache = _gamesCache(container);
    final watchOwned = _detailCollection(container)?.watchOwned;
    final onGone = _goneReporter(_sessionLease(container));
    return (context, seed) => unawaited(
      showGameQuickLook(
        context,
        seed: seed,
        remote: remote,
        cache: cache,
        onGone: onGone,
        onViewDetails: _openGame,
        watchOwned: watchOwned,
      ),
    );
  }

  /// Tells the catalog lists open that a game is gone: see
  /// [_gamesFoundGone]. A read answering after the app is gone tells no one.
  ///
  /// It tells no one either once [session] has ended, though the screen that
  /// read it is still up through its exit animation. Every late report is
  /// dropped, a 404 included: that one is gone for everyone, but the screen
  /// doesn't say why, and a deleted game staying on the next user's shelf
  /// until their next read costs little (#734).
  void Function(String gameId) _goneReporter(SessionLease session) => (gameId) {
    if (session.isLive && !_gamesFoundGone.isClosed) {
      _gamesFoundGone.add(gameId);
    }
  };

  /// The active server's container, where it holds the per-server
  /// [GamesRemoteDataSource]: the gate every #42 catalog route shares. Null
  /// (→ `NotYetAvailableScreen`) when no active server is resolvable or it
  /// has no games remote.
  ///
  /// Resolved per route build, as the other screens are: anything held
  /// across a session change would reach a disposed scope's cache.
  DependencyContainer? _catalogContainer() {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !container.isRegistered<GamesRemoteDataSource>()) {
      return null;
    }
    return container;
  }

  /// The #42 browse screen: the games remote and the optional games cache,
  /// behind [_catalogContainer]'s gate, starting in [sort].
  Widget? _buildGameBrowseRoute(BuildContext context, GameSort sort) {
    final container = _catalogContainer();
    if (container == null) return null;

    return GameBrowseScreen(
      remote: container.get<GamesRemoteDataSource>(),
      cache: _gamesCache(container),
      gone: _gamesFoundGone.stream,
      onOpen: _openGame,
      onSearch: (ctx) => unawaited(ctx.push<void>(AppRoutes.gameSearch)),
      layouts: _listLayouts(container),
      onQuickLook: _openQuickLook(container),
      initialSort: sort,
      headerAction: _notificationsBell(container),
    );
  }

  /// The #42 search screen. Same gate as [_buildGameBrowseRoute], plus the
  /// DataGateways' names where the user may read them.
  ///
  /// Each result opens a quick look over the search (#713), as a cover does
  /// ([_openQuickLook]): a game the quick look finds gone is told to
  /// [_gamesFoundGone], and its title pushes the game's page through
  /// [_openGame]. A DataGateway result's quick look offers its import where
  /// the session's [CallerAccessRepository] allows `create` on `Game`, and
  /// the game the import makes opens through [_openGame] too, from the quick
  /// look's own context. The page arrives beneath the quick look, which
  /// removes itself once it has, so back from the page lands on the search.
  ///
  /// The search reads the session's [DataGatewaySearchGrant] (#795), so a
  /// refusal is remembered for the session, not the screen. Where none is
  /// registered, as with no signed-in user, the search never asks the
  /// DataGateways: an anonymous user never holds the grant to search them.
  ///
  /// The search streams over the session's [GameSearchStreamSource] when one
  /// is registered, which it is only for a signed-in user on a server with a
  /// socket (#473). Without one, the search goes over REST.
  ///
  /// A held game's quick look marks the platforms the user owns, through the
  /// detail page's watch, as a cover's does (#799).
  Widget? _buildGameSearchRoute(BuildContext context) {
    final container = _catalogContainer();
    if (container == null) return null;

    final remote = container.get<GamesRemoteDataSource>();
    return GameSearchScreen(
      remote: remote,
      cache: _gamesCache(container),
      dataGateways: _dataGatewayDirectory(container),
      grant: container.isRegistered<DataGatewaySearchGrant>()
          ? container.get<DataGatewaySearchGrant>()
          : DataGatewaySearchGrant.signedOut(),
      streamSource: container.isRegistered<GameSearchStreamSource>()
          ? container.get<GameSearchStreamSource>()
          : null,
      gone: _gamesFoundGone.stream,
      onOpen: _openGame,
      onGone: _goneReporter(_sessionLease(container)),
      access: _callerAccess(container),
      watchOwned: _detailCollection(container)?.watchOwned,
    );
  }

  /// The #42 detail screen for [gameId]. Same gate as
  /// [_buildGameBrowseRoute].
  ///
  /// Where the session has a collection, the screen's platforms say which
  /// the user owns the game on, open the copies they own, and add it on the
  /// rest, through [_detailCollection], which resolves the repository when
  /// it is used (#45, #708). Without one, as on a signed-out server, the
  /// platforms are plain labels and the screen offers no add.
  Widget? _buildGameDetailRoute(BuildContext context, String gameId) {
    final container = _catalogContainer();
    if (container == null) return null;

    return GameDetailScreen(
      gameId: gameId,
      remote: container.get<GamesRemoteDataSource>(),
      cache: _gamesCache(container),
      onGone: _goneReporter(_sessionLease(container)),
      collection: _detailCollection(container),
    );
  }

  /// The events screens' retry (#497): the session-scoped [EventRefresher]
  /// the hydrate installer registers, or null where this composition runs
  /// no event hydrate, in which case the banner offers nothing to press.
  ///
  /// The events' own pass, not the [SessionRehydrator], for
  /// [_householdRetry]'s reason: the rehydrator drops a pass while one is
  /// running, and a button someone pressed must not do nothing.
  Future<void> Function()? _eventsRetry(DependencyContainer container) =>
      container.isRegistered<EventRefresher>()
      ? container.get<EventRefresher>().refresh
      : null;

  /// What runs after an event invite's accept (#511): the session-scoped
  /// [EventRefresher]'s pass after a change, which waits out a pass already
  /// running and then starts its own. Joining that pass, as [_eventsRetry]
  /// does, could miss the new event, because it may have read the events
  /// before the accept. Null where this composition runs no event hydrate.
  ///
  /// Resolved when the route builds, not when the accept answers, for
  /// [_afterMembershipChange]'s reason.
  Future<void> Function()? _afterAttending(DependencyContainer container) =>
      container.isRegistered<EventRefresher>()
      ? container.get<EventRefresher>().refreshAfterChange
      : null;

  /// The overview's entry trigger (#497): the session's [SessionRehydrator],
  /// through the shell's shared guard, as [_collectionEntryRefresh] does.
  /// The staleness window in the registry decides whether any work happens.
  VoidCallback? _eventsEntryRefresh(DependencyContainer container) {
    if (!container.isRegistered<SessionRehydrator>()) return null;
    final rehydrator = container.get<SessionRehydrator>();
    return () => startDetachedRehydrate(
      trigger: 'events_entry',
      resolve: () => rehydrator,
    );
  }

  /// The active server's container, where it holds the user-session
  /// [EventRepository]: the gate both #497 routes share. Null (→
  /// `NotYetAvailableScreen`) when no active server is resolvable or it has
  /// no repository.
  ///
  /// Resolved per route build, as [_buildCollectionListRoute] does: a
  /// callback held across a session change would reach a disposed scope's
  /// hydrator. A mounted route needs nothing more, because its bloc keeps
  /// what its first build gave it, and a session ending under it closes the
  /// event stream while the auth redirect pops the route.
  DependencyContainer? _eventsContainer() {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !container.isRegistered<EventRepository>()) {
      return null;
    }
    return container;
  }

  /// The cached households, for each event row's household name (#497), the
  /// households the create form offers (#499) and home's sections (#614, #616),
  /// or null where the session has no household cache.
  static Stream<List<Household>>? _eventHouseholds(
    DependencyContainer container,
  ) => container.isRegistered<HouseholdRepository>()
      ? container.get<HouseholdRepository>().watchHouseholds()
      : null;

  /// What the event hydrate is doing, or null where none runs.
  static Stream<Hydration>? _eventHydration(DependencyContainer container) =>
      container.isRegistered<EventHydrationStatus>()
      ? container.get<EventHydrationStatus>().watch()
      : null;

  /// Opens an event's detail (#498), pushed above the list it was opened
  /// from so that back returns there. One callback for the overview, the
  /// group pages and home's section (#613), which all list the same rows,
  /// and for the invite inbox's Open event after an accept (#511).
  static void _openEvent(BuildContext context, String eventId) =>
      unawaited(context.push<void>(AppRoutes.eventDetailOf(eventId)));

  /// Whether [container] holds what the #499 create form needs: the
  /// user-session [EventRepository] the event is written to, the
  /// [SyncOperationSender] the create is sent through, and the per-server
  /// [UserRemoteDataSource] its invitee search reads. A session holds all
  /// three on either platform.
  ///
  /// The one gate for the form's route and every way in to it, so nothing
  /// offers a way to a placeholder.
  static bool _canCreateEvents(DependencyContainer container) =>
      container.isRegistered<EventRepository>() &&
      container.isRegistered<SyncOperationSender>() &&
      container.isRegistered<UserRemoteDataSource>();

  /// Opens the create form (#499), pushed above the list it was opened from
  /// so that back returns there, or null where [_canCreateEvents] says no.
  /// One callback for the overview and the group pages.
  static void Function(BuildContext context)? _eventCreate(
    DependencyContainer container,
  ) => _canCreateEvents(container)
      ? (ctx) => unawaited(ctx.push<void>(AppRoutes.eventCreate))
      : null;

  /// The #497 events overview, behind [_eventsContainer]'s gate, with the
  /// optional households, status, retry and entry trigger.
  ///
  /// Rows open the event's detail (#498), and New event opens the create
  /// form where this composition can create one (#499).
  Widget? _buildEventOverviewRoute(BuildContext context) {
    final container = _eventsContainer();
    if (container == null) return null;

    return EventOverviewScreen(
      repository: container.get<EventRepository>(),
      households: _eventHouseholds(container),
      hydration: _eventHydration(container),
      onOpen: _openEvent,
      onOpenGroup: (ctx, group) =>
          unawaited(ctx.push<void>(AppRoutes.eventGroupOf(group.name))),
      onCreate: _eventCreate(container),
      onRetry: _eventsRetry(container),
      onEnter: _eventsEntryRefresh(container),
      headerAction: _notificationsBell(container),
    );
  }

  /// The #497 page for the group named [segment]. Same gate as
  /// [_buildEventOverviewRoute], and null for a segment that names no group.
  ///
  /// No entry trigger: the page is pushed above the overview, which fired
  /// one on its own entry.
  Widget? _buildEventGroupRoute(BuildContext context, String segment) {
    final group = EventGroup.values.where((g) => g.name == segment).firstOrNull;
    final container = _eventsContainer();
    if (group == null || container == null) return null;

    return EventGroupScreen(
      group: group,
      repository: container.get<EventRepository>(),
      households: _eventHouseholds(container),
      hydration: _eventHydration(container),
      onOpen: _openEvent,
      onCreate: _eventCreate(container),
      onRetry: _eventsRetry(container),
    );
  }

  /// The #499 create form, behind [_canCreateEvents]'s gate. [householdId]
  /// is the household a link to the form names, unchecked: the form starts
  /// in it only if it is offered.
  ///
  /// The form offers the cached households the user may create an event in,
  /// as [eventCreateHouseholds] filters them. The cache emits again on every
  /// membership change, so a role that changes while the form is open
  /// changes what it offers. Where the session has no household cache it
  /// offers none, and the event joins no household. A 403 for a create in a
  /// household runs the household pass, as a refused household edit does,
  /// so the picker learns of a role that changed elsewhere.
  ///
  /// A created event's detail takes the place of the spent form, as a
  /// created household's does, so back can never land on the form again
  /// (#162): `pushReplacement` for the household create's reason (#271).
  /// Back from the detail returns to what the form was opened over: the
  /// list it was pushed from, the household whose New event opened it, or
  /// the overview go_router builds beneath it for a `go` straight here.
  Widget? _buildEventCreateRoute(BuildContext context, String? householdId) {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null || !_canCreateEvents(container)) return null;

    final households = _eventHouseholds(container);
    final roleOf = _eventHouseholdRole(container);
    final session = _sessionLease(container);
    return CreateEventScreen(
      // A new household is a new form, which reads its household once (#466).
      key: ValueKey<String?>(householdId),
      repository: container.get<EventRepository>(),
      sender: container.get<SyncOperationSender>(),
      users: container.get<UserRemoteDataSource>(),
      session: session,
      households: households == null || roleOf == null
          ? null
          : eventCreateHouseholds(households, roleOf),
      householdId: householdId,
      onRefresh: _householdRetry(container),
      onCreated: (ctx, eventId) => leaveIfCurrent(
        ctx,
        session,
        () => _replaceSpentForm(ctx, AppRoutes.eventDetailOf(eventId)),
      ),
    );
  }

  /// The #498 detail for the event [eventId], behind [_eventsContainer]'s
  /// gate.
  ///
  /// The remote is optional: a composition without one shows the cached event
  /// and offers no retry, as the screen's own doc says. The viewer's household
  /// role is looked up from the cached memberships, so it is available
  /// offline, and only where this composition has a household repository.
  /// Back is a pop: the route is the list's child, so there is always a list
  /// beneath it.
  ///
  /// *Who answered* pushes the poll's page above the detail (#507), so back
  /// returns here and web shows the page's own address (#321).
  ///
  /// Edit pushes the edit page above it the same way (#500), and the detail
  /// reads the event again once the push completes, as the page closes.
  /// Offered only where the server has the event client the save is sent
  /// through, so a composition that can't send it is not offered a way to a
  /// placeholder.
  ///
  /// *Invite* pushes the invite page above it the same way (#1119), with
  /// what the page offers as the push's `extra`, and the detail sends the
  /// invite the page pops with. Offered only where the server has the user
  /// search the page finds people through, and both invite clients: the
  /// event's, which sends an invite, lists the open ones and revokes another
  /// person's, and the party one, which withdraws the viewer's own. The
  /// screen offers neither Invite nor the list without both.
  ///
  /// The viewer, who says whose rows on the list are their own, is the
  /// session scope's user: see [_eventViewer], which the screen asks again
  /// with each thing the event shows. While it names nobody, the screen
  /// reads the viewer from their own row on the event.
  ///
  /// *Offer games*, on the Games tab, pushes the Offer games page above it
  /// the same way (#516), with what the page leaves out as the push's
  /// `extra`, and the detail sends the games the page pops with. Offered
  /// only where the session has the collection the page lists.
  ///
  /// A Games tab quick look's *View game* (#957) opens the game's page
  /// through [_openGame], from the quick look's own context, behind
  /// [_catalogContainer]'s gate, as any catalog screen does. The page
  /// arrives beneath the quick look, which sits over the navigation shell
  /// and goes once the page has arrived.
  ///
  /// The screen opens on the tab its location's [AppRoutes.eventTabParam]
  /// names, [tab], with the date its [AppRoutes.eventDateParam] names,
  /// [date], and each tab it settles on replaces the location, with the date
  /// beside it (#856, #1042): see [_replaceEventLocation], which replaces it
  /// only while the router's top location is still this event's detail.
  Widget? _buildEventDetailRoute(
    BuildContext context,
    String eventId,
    String? tab,
    String? date,
  ) {
    final container = _eventsContainer();
    if (container == null) return null;

    return EventDetailScreen(
      eventId: eventId,
      tab: tab,
      date: date,
      onLocationChanged: (ctx, chosen, chosenDate) =>
          _replaceEventLocation(ctx, eventId, chosen, chosenDate),
      repository: container.get<EventRepository>(),
      session: _sessionLease(container),
      remote: _eventRemote(container),
      confirmSession: _confirmSession(container),
      households: _eventHouseholds(container),
      householdRole: _eventHouseholdRole(container),
      onBack: (ctx) => ctx.pop(),
      onWhoAnswered: (ctx) =>
          unawaited(ctx.push<void>(AppRoutes.eventAvailabilityOf(eventId))),
      onEdit: _eventRemote(container) == null
          ? null
          : (ctx) => ctx.push<void>(AppRoutes.eventEditOf(eventId)),
      inviteRemote: _eventInviteClient(container),
      partyInvites: _partyInviteClient(container),
      viewerUserId: _eventViewer(container),
      onInvite: container.isRegistered<UserRemoteDataSource>()
          ? (ctx, args) => ctx.push<EventInviteRequest>(
              AppRoutes.eventInviteOf(eventId),
              extra: args,
            )
          : null,
      onOfferGames: container.isRegistered<GameCollectionRepository>()
          ? (ctx, args) => ctx.push<List<OfferPick>>(
              AppRoutes.eventOfferGamesOf(eventId, date: args.date),
              extra: args,
            )
          : null,
      onOpenGame: _catalogContainer() == null ? null : _openGame,
    );
  }

  /// The #507 page of who answered the poll of the event [eventId], behind
  /// [_eventsContainer]'s gate, as the detail beneath it is.
  ///
  /// The remote is optional, as the detail's is: without one the page says
  /// it can't show the answers. Back is a pop: the route is the detail's
  /// child, so the event is always beneath it.
  Widget? _buildEventAvailabilityRoute(BuildContext context, String eventId) {
    final container = _eventsContainer();
    if (container == null) return null;

    return EventAvailabilityScreen(
      eventId: eventId,
      repository: container.get<EventRepository>(),
      remote: _eventRemote(container),
      confirmSession: _confirmSession(container),
    );
  }

  /// The #500 page for editing the event [eventId]. Null (→
  /// `NotYetAvailableScreen`) without [_eventsContainer]'s gate or the event
  /// client the save is sent through, as the detail's way to it is.
  ///
  /// Not gated on the viewer's role: a deep link by someone who may not
  /// edit reaches the page, which says they can't. The viewer's household
  /// role is looked up as the detail's is. Leaving after a save is a pop:
  /// the route is the detail's child, so the event is always beneath it,
  /// and the detail reads it again as the page closes.
  Widget? _buildEventEditRoute(BuildContext context, String eventId) {
    final container = _eventsContainer();
    if (container == null) return null;
    final remote = _eventRemote(container);
    if (remote == null) return null;

    final session = _sessionLease(container);
    return EditEventScreen(
      eventId: eventId,
      repository: container.get<EventRepository>(),
      remote: remote,
      session: session,
      confirmSession: _confirmSession(container),
      householdRole: _eventHouseholdRole(container),
      onLeave: (ctx) => leaveIfCurrent(ctx, session, () => ctx.pop()),
    );
  }

  /// The #510, #1119 invite page of the event [eventId], behind
  /// [_eventsContainer]'s gate and the user search it finds people through,
  /// as the detail's way to it is. [args] is what the detail pushed it with:
  /// anything else, which nothing pushes, falls back to the placeholder.
  ///
  /// Back, or Send invite, pops it with its answer to the detail beneath it,
  /// which sends it.
  Widget? _buildEventInviteRoute(
    BuildContext context,
    String eventId,
    Object args,
  ) {
    final container = _eventsContainer();
    if (container == null ||
        args is! InviteToEventArgs ||
        !container.isRegistered<UserRemoteDataSource>()) {
      return null;
    }

    return InviteToEventScreen(
      users: container.get<UserRemoteDataSource>(),
      args: args,
    );
  }

  /// The #516 Offer games page of the event [eventId], behind
  /// [_eventsContainer]'s gate and the collection it lists, as the detail's
  /// way to it is. [args] is what the detail pushed it with: anything else,
  /// which nothing pushes, falls back to the placeholder.
  ///
  /// Back, or its Offer button, pops it with its answer to the detail
  /// beneath it, which sends the games.
  Widget? _buildEventOfferGamesRoute(
    BuildContext context,
    String eventId,
    Object args,
  ) {
    final container = _eventsContainer();
    if (container == null ||
        args is! OfferGamesArgs ||
        !container.isRegistered<GameCollectionRepository>()) {
      return null;
    }

    return OfferGamesScreen(
      collection: container.get<GameCollectionRepository>(),
      args: args,
    );
  }

  /// The server's event client, or null where this composition has none.
  static EventRemoteDataSource? _eventRemote(DependencyContainer container) =>
      container.isRegistered<EventRemoteDataSource>()
      ? container.get<EventRemoteDataSource>()
      : null;

  /// Asks the server's [SessionIdentityGuard] whether the session is still
  /// the user whose scope the screen was built in (#432), as the event
  /// hydrate asks for its pass: the event screens before their reads and
  /// writes, the profile and a copy before their saves, and the sign-in
  /// methods before each action (#587). Null where the server has no guard, as
  /// on native.
  ///
  /// The user is the session scope's when the route is built, which is the
  /// screen's repository's: a user switch tears that scope down, and ends the
  /// screen's cache with it.
  ///
  /// A route built while that scope is still being installed has the
  /// session's lease, but no user yet, and nothing builds it again once there
  /// is one. So it takes the user from the scope at the first ask that finds
  /// one, and only while the lease it was built under is live: a later
  /// session's user is never taken for this one's. Until then, and with no
  /// session to name a user at all, every answer is no.
  static Future<bool> Function()? _confirmSession(
    DependencyContainer container,
  ) {
    if (!container.isRegistered<SessionIdentityGuard>()) return null;
    final guard = container.get<SessionIdentityGuard>();
    if (!container.isRegistered<UserSessionScope>()) return () async => false;
    final scope = container.get<UserSessionScope>();
    final lease = _sessionLease(container);
    var userId = scope.activeUserId;
    return () async {
      final user = userId ??= lease.isLive ? scope.activeUserId : null;
      return user != null &&
          await guard.confirm(user) == SessionConfirmation.confirmed;
    };
  }

  /// Answers who the event screen's viewer is (#1119): the session scope's
  /// user when the route is built, as [_confirmSession] takes it. Null where
  /// the composition has no user session to name one.
  ///
  /// A route built while that scope is still being installed finds no user
  /// yet, and nothing builds it again once there is one. So the answer is
  /// taken from the scope at the first ask that finds one, and only while
  /// the lease the route was built under is live: a later session's user is
  /// never taken for this one's. Until then it is null.
  static String? Function()? _eventViewer(DependencyContainer container) {
    if (!container.isRegistered<UserSessionScope>()) return null;
    final scope = container.get<UserSessionScope>();
    final lease = _sessionLease(container);
    var userId = scope.activeUserId;
    return () => userId ??= lease.isLive ? scope.activeUserId : null;
  }

  /// The user's role in a household, from the cached memberships, or null
  /// where the session has no household cache.
  static Future<HouseholdRole?> Function(String householdId)?
  _eventHouseholdRole(DependencyContainer container) {
    if (!container.isRegistered<HouseholdRepository>()) return null;
    final repository = container.get<HouseholdRepository>();
    return (id) async => (await repository.getCurrentUserMember(id))?.role;
  }

  /// Reads the DataGateways for the search screen: every one's name, by id
  /// (#42), and the ids a search may ask by name (#634). Null where the
  /// session's access doesn't allow read on DataGateways (#456), including
  /// while it is unknown. Ordinary users may not read them: their search
  /// results then carry no DataGateway name, and its Sources section offers
  /// the DataGateways as one choice.
  ///
  /// Decided when the route is built. A user whose access answers after they
  /// opened search sees names the next time they open it.
  ///
  /// A refused read asks the session's access again, as every DataGateway
  /// screen's does: the answer that allowed it is out of date. The refusal
  /// still goes to the search, which shows its results unnamed.
  static Future<DataGatewayDirectory> Function()? _dataGatewayDirectory(
    DependencyContainer container,
  ) {
    final access = _callerAccess(container);
    if (access == null ||
        !access.current.allows(ResourceType.dataGateway, AccessAction.read) ||
        !container.isRegistered<DataGatewayRemoteDataSource>()) {
      return null;
    }
    final remote = container.get<DataGatewayRemoteDataSource>();
    return () async {
      try {
        return await readDataGatewayDirectory(remote);
      } on DataGatewayForbiddenException {
        unawaited(access.refresh());
        rethrow;
      }
    };
  }

  /// Whether [container] holds what the #190 retry-or-discard screen needs:
  /// the session's queue, the three repositories a discard undoes through,
  /// and the drain a retry goes through. The user tier registers the first
  /// four. [SyncQueueDrainInstaller] registers the drain only when a sender,
  /// queue and collection repository are all registered, so this holds while
  /// a session is active with all of those, on both platforms.
  static bool _canRecoverStuckChanges(DependencyContainer container) =>
      container.isRegistered<SyncQueueRepository>() &&
      container.isRegistered<GameCollectionRepository>() &&
      container.isRegistered<HouseholdRepository>() &&
      container.isRegistered<EventRepository>() &&
      container.isRegistered<SyncQueueDrain>();

  /// The #190 retry-or-discard wiring. Null (→ `NotYetAvailableScreen`)
  /// when no active server is resolvable or [_canRecoverStuckChanges] says
  /// no.
  ///
  /// A retry goes through the session's [SyncQueueDrain]. A discard refreshes
  /// the cache it undid through that cache's refresher, the pass a retry
  /// button runs, so the undone row comes back as the server has it. A
  /// collection sharing op is discarded through the session's
  /// [CollectionSharingRepository] (#493).
  ///
  /// Resolved per route build, like every route here, so nothing is held
  /// across a session change.
  Widget? _buildStuckChangesRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!_canRecoverStuckChanges(container)) return null;

    return StuckSyncOpsScreen(
      recovery: SyncRecovery(
        queue: container.get<SyncQueueRepository>(),
        collection: container.get<GameCollectionRepository>(),
        households: container.get<HouseholdRepository>(),
        events: container.get<EventRepository>(),
        drain: container.get<SyncQueueDrain>().drainAfterChange,
        sharing: container.isRegistered<CollectionSharingRepository>()
            ? container.get<CollectionSharingRepository>()
            : null,
        refreshCollection: _collectionRefreshAfterChange(container),
        refreshHouseholds: _householdRetry(container),
        refreshEvents: _eventsRetry(container),
        refreshExcludedGames: _excludedGamesRefreshAfterChange(container),
      ),
    );
  }

  /// An excluded games pass over one household that starts after the call,
  /// for a discard of an exclusion or a restore (#493): a pass in flight may
  /// have read the list before the discard, so the section's own retry, which
  /// joins it, is not the call. Null where the session registers no
  /// [ExcludedGamesSync], which skips that step of the discard.
  ///
  /// Resolved here, as [_collectionRefreshAfterChange] is, not when the
  /// discard answers: by then the session may have ended.
  Future<void> Function(String householdId)? _excludedGamesRefreshAfterChange(
    DependencyContainer container,
  ) => container.isRegistered<ExcludedGamesSync>()
      ? container.get<ExcludedGamesSync>().refreshAfterChange
      : null;

  /// The session's [CallerAccessRepository] (#456), or null where the session
  /// has none to ask, which offers no action that needs it.
  static CallerAccessRepository? _callerAccess(DependencyContainer container) =>
      container.isRegistered<CallerAccessRepository>()
      ? container.get<CallerAccessRepository>()
      : null;

  /// The #41 DataGateway list: the per-server [DataGatewayRemoteDataSource]
  /// and the session's [CallerAccessRepository] from the active server's
  /// container. Null (→ `NotYetAvailableScreen`) when no active server is
  /// resolvable or it has no DataGateway client.
  ///
  /// Guarded on the client alone, not on access: a deep link by a user the
  /// server refuses reaches the screen, which says so (#41).
  ///
  /// The forms and a DataGateway's own page are pushed. The list reads itself
  /// again whenever it comes back into view, including the list go_router
  /// builds beneath one reached by a `go` straight to it.
  Widget? _buildDataGatewayListRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<DataGatewayRemoteDataSource>()) return null;

    return DataGatewayListScreen(
      remote: container.get<DataGatewayRemoteDataSource>(),
      access: _callerAccess(container),
      onAdd: (ctx) => unawaited(ctx.push<void>(AppRoutes.dataGatewayAdd)),
      onEdit: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.dataGatewayEditOf(id))),
      onOpen: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.dataGatewayDetailOf(id))),
    );
  }

  /// The #41 DataGateway add form, or the edit form for [dataGatewayId].
  /// Same resolution and null contract as [_buildDataGatewayListRoute].
  ///
  /// Leaving after a save is a pop either way in: the forms are children of
  /// the list route, so a `go` straight to one builds the list beneath it.
  Widget? _buildDataGatewayFormRoute(
    BuildContext context,
    String? dataGatewayId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<DataGatewayRemoteDataSource>()) return null;

    final session = _sessionLease(container);
    return DataGatewayFormScreen(
      remote: container.get<DataGatewayRemoteDataSource>(),
      session: session,
      access: _callerAccess(container),
      editingId: dataGatewayId,
      // Runs after the frame the save lands in, so it asks the lease then
      // (#928).
      onDone: (ctx) => leaveIfCurrent(ctx, session, () => ctx.pop()),
    );
  }

  /// One DataGateway's own page (#457). Same resolution and null contract as
  /// [_buildDataGatewayListRoute], and null as well without the
  /// [LanguageRemoteDataSource] its worklist's language picker reads (#123).
  Widget? _buildDataGatewayDetailRoute(
    BuildContext context,
    String dataGatewayId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<DataGatewayRemoteDataSource>() ||
        !container.isRegistered<LanguageRemoteDataSource>()) {
      return null;
    }

    return DataGatewayDetailScreen(
      remote: container.get<DataGatewayRemoteDataSource>(),
      languages: container.get<LanguageRemoteDataSource>(),
      access: _callerAccess(container),
      id: dataGatewayId,
    );
  }

  /// The admin dashboard's sections (#684) on the server whose [container]
  /// this is, in the order the dashboard lists them: each where the server
  /// registers the client its screens read through. Which of them show is
  /// for the session's access to say ([visibleAdminSections]), in the drawer
  /// and on the dashboard alike.
  ///
  /// A section's screens are pushed over the dashboard, so leaving them is a
  /// pop back to it.
  static List<AdminSection> _adminSections(
    BuildContext context,
    DependencyContainer container,
  ) {
    final shellL10n = ShellLocalizations.of(context);
    return [
      if (container.isRegistered<DataGatewayRemoteDataSource>())
        AdminSection(
          id: 'data_gateways',
          icon: Icons.hub_outlined,
          title: DataGatewayLocalizations.of(context).dataGatewayListTitle,
          summary: shellL10n.adminSectionDataGatewaysSummary,
          resourceType: ResourceType.dataGateway,
          onOpen: (ctx) =>
              unawaited(ctx.push<void>(AppRoutes.adminDataGateways)),
        ),
      if (container.isRegistered<AdminHouseholdRemoteDataSource>())
        AdminSection(
          id: 'households',
          icon: Icons.groups_outlined,
          title: adminHouseholdsTitle(HouseholdLocalizations.of(context)),
          summary: shellL10n.adminSectionHouseholdsSummary,
          resourceType: ResourceType.household,
          onOpen: (ctx) => unawaited(ctx.push<void>(AppRoutes.adminHouseholds)),
        ),
      // Both clients, as its route needs them.
      if (container.isRegistered<SystemSettingsRemoteDataSource>() &&
          container.isRegistered<NotificationRemoteDataSource>())
        AdminSection(
          id: 'server_settings',
          icon: Icons.settings_outlined,
          title: ServerSettingsLocalizations.of(context).serverSettingsTitle,
          summary: shellL10n.adminSectionServerSettingsSummary,
          resourceType: ResourceType.systemSetting,
          onOpen: (ctx) => unawaited(ctx.push<void>(AppRoutes.adminSettings)),
        ),
    ];
  }

  /// The admin dashboard (#684): the sections [_adminSections] offers on the
  /// active server, and the session's [CallerAccessRepository], which says
  /// which of them show. Null (→ `NotYetAvailableScreen`) when no active
  /// server is resolvable.
  ///
  /// Not guarded on access, as no section's route is: a deep link by a user
  /// it shows no section reaches the dashboard, which says so. Its way home
  /// is a `go`, since a deep link builds nothing beneath it to pop to.
  Widget? _buildAdminDashboardRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    return AdminDashboardScreen(
      sections: _adminSections(context, container),
      access: _callerAccess(container),
      onGoHome: (ctx) => ctx.go(AppRoutes.home),
    );
  }

  /// The #685 staff households list: the per-server
  /// [AdminHouseholdRemoteDataSource] and the session's
  /// [CallerAccessRepository] from the active server's container. Null
  /// (→ `NotYetAvailableScreen`) when no active server is resolvable or it
  /// has no staff households client.
  ///
  /// Guarded on the client alone, not on access, as the DataGateway list is:
  /// a deep link by a user the server refuses reaches the list, which says
  /// so. A live household's detail is pushed.
  Widget? _buildAdminHouseholdListRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<AdminHouseholdRemoteDataSource>()) return null;

    return AdminHouseholdListScreen(
      remote: container.get<AdminHouseholdRemoteDataSource>(),
      access: _callerAccess(container),
      onOpen: (ctx, id) =>
          unawaited(ctx.push<void>(AppRoutes.adminHouseholdDetailOf(id))),
    );
  }

  /// The current user's own profile (#547), under the menu entry's gate: the
  /// profile remote, and the household repository, which keeps it to a live
  /// user session, as the invite inbox is kept. The remote is registered
  /// per server, so without the session the screen would read as a failure
  /// rather than not yet available. Null otherwise, which the route shows
  /// as not yet available.
  ///
  /// The save goes to whoever the session is, so it confirms the session
  /// first, as the event screens' writes do (#432).
  Widget? _buildProfileRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<UserProfileRemoteDataSource>() ||
        !container.isRegistered<HouseholdRepository>()) {
      return null;
    }

    return ProfileScreen(
      remote: container.get<UserProfileRemoteDataSource>(),
      confirmSession: _confirmSession(container),
    );
  }

  /// The Notifications page (#475), under the menu entry's gate
  /// ([_canReadNotifications]); null otherwise, which the route shows as not
  /// yet available. It reads the session's unread count from the shell's host
  /// above it.
  ///
  /// Keyed by the server and the user session's lease, as the API key list
  /// is ([_buildApiKeysRoute]): on native the server's remote is the same
  /// object for every user who signs in to it, so the page's own key, the
  /// remote, can't tell their sessions apart, and a new session must never
  /// see the last one's rows.
  Widget? _buildNotificationsRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    final remote = _notificationsRemote(container);
    if (remote == null) return null;

    return NotificationsScreen(
      key: ValueKey((active, _sessionLease(container))),
      remote: remote,
      onOpen: _notificationOpener(container),
    );
  }

  /// The #807 server settings: the per-server
  /// [SystemSettingsRemoteDataSource] and [NotificationRemoteDataSource], and
  /// the session's [CallerAccessRepository], from the active server's
  /// container. Null (→ `NotYetAvailableScreen`) when no active server is
  /// resolvable or it has no client for either.
  ///
  /// Guarded on the clients alone, not on access, as the households list is:
  /// a deep link by a user the server refuses reaches the screen, which says
  /// so.
  Widget? _buildServerSettingsRoute(BuildContext context) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<SystemSettingsRemoteDataSource>() ||
        !container.isRegistered<NotificationRemoteDataSource>()) {
      return null;
    }

    return ServerSettingsScreen(
      remote: container.get<SystemSettingsRemoteDataSource>(),
      notifications: container.get<NotificationRemoteDataSource>(),
      access: _callerAccess(container),
    );
  }

  /// One household's #685 staff detail. Same resolution and null contract as
  /// [_buildAdminHouseholdListRoute].
  Widget? _buildAdminHouseholdDetailRoute(
    BuildContext context,
    String householdId,
  ) {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;

    final container = active.container;
    if (!container.isRegistered<AdminHouseholdRemoteDataSource>()) return null;

    return AdminHouseholdDetailScreen(
      remote: container.get<AdminHouseholdRemoteDataSource>(),
      access: _callerAccess(container),
      id: householdId,
    );
  }

  /// The #107 user-initiated feedback wiring: resolves the device-global
  /// [FeedbackService] from the root container (#72) — decoupled from
  /// [BgeApp.feedbackReporter], which may legitimately be absent — and
  /// hosts the compose → review flow. Null (→ `NotYetAvailableScreen`)
  /// when no container or no registered service exists (tests; a platform
  /// composition without feedback wiring).
  ///
  /// Not logged, unlike [_buildServerAddRoute]: this route is *pushed*
  /// from the navigation menu rather than pinned by a bootstrap redirect, so
  /// the fallback is a screen the user chose to open and the app is still
  /// working — and `NotYetAvailableScreen`'s app bar gives it the same back
  /// button as the real flow (#308).
  Widget? _buildFeedbackRoute(BuildContext context) {
    final feedbackService = _rootService<FeedbackService>();
    if (feedbackService == null) return null;
    return FeedbackFlowScreen(feedbackService: feedbackService);
  }

  /// The #36 server-add wiring, resolved at navigation time (#189).
  ///
  /// Resolution has to happen at navigation time because the
  /// [ServerOrchestrator] does not exist when the router is built —
  /// `AppBootstrapCubit` only publishes it once bootstrap has succeeded,
  /// so an availability check in `initState` would capture null forever
  /// (the same reason the auth/home builders resolve late).
  ///
  /// The root-scope collaborators are one registered unit,
  /// [ServerOnboardingDeps] (#216), resolved in one lookup. A member that
  /// cannot resolve makes the bundle's factory throw, and `tryGet` logs
  /// that with the container's error, which names the member. The
  /// orchestrator stays a separate check because it is late-bound.
  ///
  /// Bootstrap resolves the same bundle before it pins the app here, and
  /// fails boot when it cannot (#218), so this route is normally reached
  /// with the set in hand. Null (→ the server-add `ShellPlaceholderScreen`)
  /// is the backstop: no container at all (tests), a bundle that cannot
  /// resolve on a cubit built without the check, or no orchestrator.
  ///
  /// A device with no server that opened a link holds it in the slot, at
  /// this route. When the held link is a server link with an address, the
  /// form starts with that address, and the add is checked against the
  /// server the link names (#971). The link stays in the slot, so once the
  /// added server is signed in it lands, or shows the unknown-server screen
  /// if the server added isn't the link's. Nothing is handed back.
  ///
  /// A link with an address that arrives while the screen shows replaces
  /// the form, address, check and all ([_FirstRunServerAdd]): the person
  /// who installs the app because of a link most often opens it again from
  /// the first-run screen.
  Widget? _buildServerAddRoute(BuildContext context) {
    final flow = _serverAddFlow(
      onUnavailable: _logServerAddUnavailable,
      onSucceeded: (_, _) => widget.bootstrapCubit.onServerRegistered(),
    );
    if (flow == null) return null;
    final holder = widget.pendingDeepLinkHolder;
    if (holder == null) return flow(null);
    return _FirstRunServerAdd(holder: holder, flow: flow);
  }

  /// The #36 flow as the server manager opens it (#134), over the manager
  /// and with an app bar, signed in or not. Null (→ the router's not-found
  /// page) on the same terms as [_buildServerAddRoute], unlogged: on the web
  /// there is no orchestrator, and the location reads as unknown, as the
  /// manager's does.
  ///
  /// A success goes home, and the redirect takes the app to the new
  /// server's sign-in screen: the server is active, and signed out.
  /// [AppBootstrapCubit.onServerRegistered] would do nothing here, since a
  /// server already exists. When the switch has already changed the
  /// bootstrap state, the redirect has taken the route away, and it goes
  /// nowhere.
  ///
  /// [link] is the server link the unknown-server screen opened this with
  /// (#971). With an address, the form starts with it, and the add is
  /// checked against the server the link names. After a success the link
  /// goes back to [_deepLinkConsumer], held until the added server is signed
  /// in, so it opens there rather than landing at once on a server with no
  /// session. If the server added isn't the link's, the unknown-server
  /// screen shows after that sign-in. It goes back whether or not the route
  /// is still showing. A newer link that has arrived since stays in the
  /// slot instead, and waits for that sign-in too when it is for the added
  /// server, unless the add has left the server that newer link was
  /// switched to ([DeepLinkConsumer.holdUntilSignedIn]).
  Widget? _buildManagerServerAddRoute(
    BuildContext context,
    ServerDeepLink? link,
  ) => _serverAddFlow(
    title: Text(ServerOnboardingLocalizations.of(context).serverAddTitle),
    onSucceeded: (context, succeeded) {
      // The bloc reports success once the added server is the active one,
      // which is when the consumer may start waiting on its sign-in.
      if (link != null) {
        _deepLinkConsumer?.holdUntilSignedIn(link, succeeded.serverId);
      }
      if (!(ModalRoute.isActiveOf(context) ?? false)) return;
      GoRouter.of(context).go(AppRoutes.home);
    },
  )?.call(link);

  /// The #36 add-server screen over its bloc, built from the root-scope
  /// [ServerOnboardingDeps] and the late-bound orchestrator, with
  /// [onSucceeded] run, in the screen's context, once the server is added
  /// and active. Null, after [onUnavailable] names what is missing, when
  /// either is absent.
  ///
  /// Given a link with an address, the flow's form starts with that
  /// address, and the bloc refuses an add from it whose server answers with
  /// a different id than the link names (#971). Without one, it is an
  /// ordinary add. The flow tells `onBusy` when an add starts and when it
  /// fails: from the start until a failure, its bloc must not be replaced.
  _ServerAddFlow? _serverAddFlow({
    required void Function(
      BuildContext context,
      ServerOnboardingSucceeded succeeded,
    )
    onSucceeded,
    void Function(List<String> missing)? onUnavailable,
    Widget? title,
  }) {
    final deps = _rootService<ServerOnboardingDeps>();
    final orchestrator = widget.bootstrapCubit.orchestrator;
    if (deps == null || orchestrator == null) {
      onUnavailable?.call([
        if (deps == null) 'ServerOnboardingDeps',
        if (orchestrator == null) 'ServerOrchestrator',
      ]);
      return null;
    }
    return (link, {onBusy}) {
      final expected = switch (link) {
        ServerDeepLink(:final serverId, :final String address) =>
          ExpectedServer(address: address, bgeServerId: serverId),
        _ => null,
      };
      return BlocProvider<ServerOnboardingBloc>(
        create: (_) => ServerOnboardingBloc(
          wellKnownClient: deps.wellKnownClient,
          versionNegotiator: deps.versionNegotiator,
          connectivityService: deps.connectivityService,
          buildInfo: deps.buildInfo,
          orchestrator: orchestrator,
          expectedServer: expected,
        ),
        child: MultiBlocListener(
          listeners: [
            BlocListener<ServerOnboardingBloc, ServerOnboardingState>(
              listenWhen: (_, current) => current is ServerOnboardingSucceeded,
              listener: (context, state) {
                if (state is ServerOnboardingSucceeded) {
                  onSucceeded(context, state);
                }
              },
            ),
            if (onBusy != null)
              BlocListener<ServerOnboardingBloc, ServerOnboardingState>(
                listenWhen: (previous, current) =>
                    _addBusy(previous) != _addBusy(current),
                listener: (_, state) => onBusy(_addBusy(state)),
              ),
          ],
          child: ServerAddScreen(
            title: title,
            initialAddress: expected?.address,
          ),
        ),
      );
    };
  }

  /// Whether an add in [state] is under way or done: its server may be
  /// saved, or about to be, so the bloc reporting it must stay.
  static bool _addBusy(ServerOnboardingState state) =>
      state is ServerOnboardingInProgress || state is ServerOnboardingSucceeded;

  /// Builds the server manager (#134) for [AppRoutes.servers], or null (→
  /// the router's not-found page) without an orchestrator or a registry of
  /// the device's servers: on the web, and before bootstrap has succeeded.
  ///
  /// Both are read here, at navigation time, as [_buildServerAddRoute] reads
  /// its own: the router is built before bootstrap publishes them. The
  /// screen makes its list's cubit and closes it.
  Widget? _buildServersRoute(BuildContext context) {
    final orchestrator = widget.bootstrapCubit.orchestrator;
    final registered = widget.bootstrapCubit.registeredServers;
    if (orchestrator == null || registered == null) return null;
    return ServersScreen(
      create: () => ServerListCubit(
        registered: registered,
        orchestrator: orchestrator,
      ),
    );
  }

  /// Reports a server-add composition that cannot back the route (#189),
  /// naming each absent piece: the [ServerOnboardingDeps] bundle, the
  /// orchestrator, or both. Which bundle member failed is in `tryGet`'s
  /// record (#216). The diagnostic exists to spare whoever reads it from
  /// bisecting the composition by hand.
  ///
  /// Error, not warning, and unconditional: this route is reachable in
  /// exactly one bootstrap state. [AppBootstrapNeedsServer] pins every
  /// location to it and every other state redirects away
  /// ([AppRoutes.bootstrapLocations] bounces a ready app to `/home`), so
  /// reaching the fallback means the user is *stuck* on a placeholder with
  /// no retry and no exit. There is no shipped quiet case to filter out:
  /// web never enters that state (its `initialize` always reports
  /// `hasServer: true`), so it never builds this route at all. Tests that
  /// drive the state deliberately are the one caller that reaches the
  /// fallback on purpose, and they assert on this record.
  void _logServerAddUnavailable(List<String> missing) => _log.error(
    'Server-add is unavailable: the composition could not supply '
    '${missing.join(', ')}.',
    context: {'missing': missing},
  );

  /// Reports an auth route with no active server behind it (#217), naming
  /// the [cause]: `noScope` when bootstrap published no active-server
  /// scope, `noActiveServer` when the scope has none.
  ///
  /// Error, for the reason [_logServerAddUnavailable] gives: the redirect
  /// pins the user to this route, so the placeholder is a dead end.
  void _logAuthUnavailable(String cause) =>
      _log.error('Auth is unavailable: $cause.', context: {'cause': cause});

  /// True once bootstrap has left the initializing/failed legs for a state
  /// that only follows successful hydrated-storage init inside
  /// `AppBootstrapCubit` — i.e. `HydratedBloc.storage` is guaranteed
  /// available. `Failed` is excluded: storage init is the first bootstrap
  /// step, so a storage failure surfaces as `Failed` with storage NOT
  /// ready, and this must stay false there.
  static bool _isStorageReady(AppBootstrapState state) =>
      state is AppBootstrapNeedsServer ||
      state is AppBootstrapNeedsAuth ||
      state is AppBootstrapReady;

  /// Constructs the app-level settings controllers exactly once, seeding
  /// their defaults from [BgeApp.themeMode]/[BgeApp.locale] (so an embedder
  /// default is honored on a fresh install, then overridden by any
  /// persisted user selection). In production a storage-ready state
  /// guarantees `HydratedBloc.storage` exists so construction succeeds;
  /// the guard is a defensive net for tests (or an unforeseen state) that
  /// reach a storage-ready state without initializing storage. On failure
  /// it closes any partially constructed pair (no leaked cubit) and leaves
  /// [_settingsControllersCreated] false so [_onBootstrapStateForSettings]
  /// can retry on a later storage-ready state; until then theme/locale fall
  /// back to the widget defaults rather than crashing.
  void _createSettingsControllers() {
    if (_settingsControllersCreated) return;
    ThemeModeCubit? themeModeCubit;
    LocaleCubit? localeCubit;
    try {
      themeModeCubit = ThemeModeCubit(initialThemeMode: widget.themeMode);
      localeCubit = LocaleCubit(initialLocale: widget.locale);
    } on Object {
      // Close whatever was built (e.g. theme succeeded, locale threw) so a
      // failed attempt never leaks a live cubit; the flag stays false to
      // allow a retry.
      unawaited(themeModeCubit?.close());
      unawaited(localeCubit?.close());
      return;
    }
    _settingsControllersCreated = true;
    _themeModeCubit = themeModeCubit;
    _localeCubit = localeCubit;
    // Rebuild MaterialApp in place when either preference changes.
    _themeModeSub = themeModeCubit.stream.listen((_) {
      if (mounted) setState(() {});
    });
    _localeSub = localeCubit.stream.listen((_) {
      if (mounted) setState(() {});
    });
  }

  /// Retry-capable bootstrap-state handler for lazy settings-controller
  /// creation. Runs on each emission until creation succeeds: ignores
  /// non-storage-ready states, attempts creation on storage-ready ones, and
  /// tears down the subscription (and rebuilds to bind the new values) only
  /// once the controllers exist. A failed attempt keeps the subscription
  /// alive so a later storage-ready state can retry.
  void _onBootstrapStateForSettings(AppBootstrapState state) {
    if (_settingsControllersCreated || !_isStorageReady(state)) return;
    _createSettingsControllers();
    if (!_settingsControllersCreated) return;
    unawaited(_settingsControllerSub?.cancel());
    _settingsControllerSub = null;
    if (mounted) setState(() {});
  }

  /// Renders the #120 settings surface at navigation time. Null (→
  /// `NotYetAvailableScreen`, matching the feedback guard) until the
  /// controllers exist. Composes the app-level section (theme; language
  /// only when >1 supported locale) and passes the active server's alias
  /// so the per-server section is shown/omitted correctly. The per-server
  /// section holds the sign-in methods entry (#582) while
  /// [_signInMethodsDeps] answers, the API keys entry (#1028) while
  /// [_apiKeysDeps] does, and the export entry (#93) while [_dataExportDeps]
  /// does, and is otherwise empty and omitted by [SettingsScreen].
  Widget? _buildSettingsRoute(BuildContext context) {
    final themeModeCubit = _themeModeCubit;
    final localeCubit = _localeCubit;
    if (themeModeCubit == null || localeCubit == null) return null;
    final signInMethods = _signInMethodsDeps();
    final apiKeys = _apiKeysDeps();
    final export = _dataExportDeps();
    return SettingsScreen(
      sections: buildSettingsSections(
        themeModeCubit: themeModeCubit,
        localeCubit: localeCubit,
        supportedLocales: ShellLocalizations.supportedLocales,
        perServerEntries: [
          if (signInMethods != null)
            SignInMethodsSettingsEntry(
              serverName: signInMethods.active.identity.name,
            ),
          if (apiKeys != null)
            ApiKeysSettingsEntry(serverName: apiKeys.active.identity.name),
          if (export != null)
            DataExportSettingsEntry(serverName: export.active.identity.name),
        ],
      ),
      activeServerAlias:
          widget.bootstrapCubit.activeServerScope?.active?.displayName,
    );
  }

  /// What the export screen (#93) needs, or null when it cannot be offered:
  /// no active server, or the root container lacks the registry, the bundler
  /// or the sink. One check for the Settings entry and the route, so the
  /// entry is never offered for a route that would fall back.
  ({
    ActiveServer active,
    UserDataExportRegistry registry,
    UserDataExportBundler bundler,
    UserDataExportSink sink,
  })?
  _dataExportDeps() {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    final registry = _rootService<UserDataExportRegistry>();
    final bundler = _rootService<UserDataExportBundler>();
    final sink = _rootService<UserDataExportSink>();
    if (active == null || registry == null || bundler == null || sink == null) {
      return null;
    }
    return (active: active, registry: registry, bundler: bundler, sink: sink);
  }

  /// The export-your-data screen (#93), keyed by the server and the user
  /// session's lease ([_sessionLease]), so each starts a fresh cubit, which
  /// holds the server it was built with and the last bundle it assembled.
  ///
  /// Both are needed. The server's container is the same object for the
  /// server's whole life, across every user who signs in to it, so only the
  /// lease tells their sessions apart. With no session open the lease is a
  /// `const` one, the same on every server, so only the server tells those
  /// apart. [ActiveServer]'s equality covers its identity too, so a newer
  /// snapshot of the same server is a fresh screen rather than a page naming
  /// one server over a cubit holding another.
  Widget? _buildDataExportRoute(BuildContext context) {
    final deps = _dataExportDeps();
    if (deps == null) return null;
    return DataExportScreen(
      key: ValueKey((deps.active, _sessionLease(deps.active.container))),
      server: deps.active,
      exporters: deps.registry.exporters,
      assemble: deps.bundler.assemble,
      sink: deps.sink,
      labelResolvers: bgeExportCategoryLabelResolvers,
    );
  }

  /// What the sign-in methods screen (#582) needs, or null when it cannot be
  /// offered: no active server, or its container lacks the [AuthRepository].
  /// One check for the Settings entry and the route, so the entry is never
  /// offered for a route that would fall back.
  ({ActiveServer active, AuthRepository auth})? _signInMethodsDeps() {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;
    final container = active.container;
    if (!container.isRegistered<AuthRepository>()) return null;
    return (active: active, auth: container.get<AuthRepository>());
  }

  /// The sign-in methods screen (#582), keyed by the server and the user
  /// session's lease ([_sessionLease]) for [_buildDataExportRoute]'s reasons:
  /// each session on each server starts a fresh screen and bloc, holding
  /// nothing the last one read or started. Its requests go through the auth
  /// repository, over the server's own Dio, which is not gated, so it asks
  /// [_confirmSession] itself (#587).
  Widget? _buildSignInMethodsRoute(BuildContext context) {
    final deps = _signInMethodsDeps();
    if (deps == null) return null;
    return SignInMethodsScreen(
      key: ValueKey((deps.active, _sessionLease(deps.active.container))),
      repository: deps.auth,
      strategies: deps.active.identity.oidcStrategies,
      passwordSignInOffered:
          deps.active.identity.emailAndPasswordStrategy != null,
      returnPath: AppRoutes.settingsSignInMethods,
      confirmSession: _confirmSession(deps.active.container),
    );
  }

  /// What the API key screens (#1028) need, or null when they cannot be
  /// offered: no active server, or its container lacks the
  /// [ApiKeyRemoteDataSource]. One check for the Settings entry and the
  /// routes, so the entry is never offered for a route that would fall back.
  ({ActiveServer active, ApiKeyRemoteDataSource remote})? _apiKeysDeps() {
    final active = widget.bootstrapCubit.activeServerScope?.active;
    if (active == null) return null;
    final container = active.container;
    if (!container.isRegistered<ApiKeyRemoteDataSource>()) return null;
    return (active: active, remote: container.get<ApiKeyRemoteDataSource>());
  }

  /// The API key list (#1028), keyed by the server and the user session's
  /// lease ([_sessionLease]) for [_buildDataExportRoute]'s reasons. On native
  /// the server's remote is the same object for every user who signs in to
  /// it, so the list's own key, the remote, can't tell their sessions apart.
  /// On web each session has its own remote, which sends only while the
  /// session cookie is still that user's (#587), and the lease is still the
  /// key that holds on both.
  ///
  /// A key's page, and the page that makes one, are pushed, and the list
  /// reads itself again once either has gone.
  Widget? _buildApiKeysRoute(BuildContext context) {
    final deps = _apiKeysDeps();
    if (deps == null) return null;
    // Taken now: the push happens later, from a tap on the list.
    final router = GoRouter.of(context);
    return ApiKeyListScreen(
      key: ValueKey((deps.active, _sessionLease(deps.active.container))),
      remote: deps.remote,
      openKey: (id) => router.push<void>(AppRoutes.settingsApiKeyOf(id)),
      createKey: () => router.push<void>(AppRoutes.settingsApiKeyNew),
    );
  }

  /// The page that makes an API key (#1028), keyed as [_buildApiKeysRoute]
  /// keys the list. Once a key is made the page holds its secret, so a new
  /// session gets a new page, and never the last user's key.
  ///
  /// It is a child of the list route, so leaving it lands on the list, a
  /// page reached directly too.
  ///
  /// The page answers [_apiKeyCreateGuard], which the router asks before it
  /// takes the page's route away: the browser's Back and a move elsewhere
  /// pop nothing, so the page can't refuse them itself. With the session's
  /// lease, the page lets its route go unasked once that session has ended.
  Widget? _buildApiKeyCreateRoute(BuildContext context) {
    final deps = _apiKeysDeps();
    if (deps == null) return null;
    final lease = _sessionLease(deps.active.container);
    return ApiKeyCreateScreen(
      key: ValueKey((deps.active, lease)),
      remote: deps.remote,
      leaveGuard: _apiKeyCreateGuard,
      sessionLease: lease,
    );
  }

  /// One API key's own page (#1028), keyed as [_buildApiKeysRoute] keys the
  /// list. It is a child of the list route, so its pop after a delete, and
  /// its Back once the key is found gone, land on the list, a list reached
  /// directly too.
  Widget? _buildApiKeyDetailRoute(BuildContext context, String apiKeyId) {
    final deps = _apiKeysDeps();
    if (deps == null) return null;
    final lease = _sessionLease(deps.active.container);
    return ApiKeyDetailScreen(
      key: ValueKey((deps.active, lease)),
      remote: deps.remote,
      id: apiKeyId,
      sessionLease: lease,
    );
  }

  @override
  void dispose() {
    // Ahead of the router, which a drain in flight would otherwise route
    // through. The holder is not this widget's to dispose: `runBgeApp`
    // creates it.
    _deepLinkConsumer?.dispose();
    _router.dispose();
    _refreshListenable.dispose();
    final reporter = widget.feedbackReporter;
    if (reporter != null) {
      reporter.pendingCrashReport.removeListener(_handlePendingCrashChanged);
    }
    _promptDismissDisarmTimer?.cancel();
    _promptDismissArmed.dispose();
    _reviewPreview.dispose();
    _crashFocus.dispose();
    _homeSession.dispose();
    _syncWaiting.dispose();
    unawaited(_settingsControllerSub?.cancel());
    unawaited(_themeModeSub?.cancel());
    unawaited(_localeSub?.cancel());
    unawaited(_themeModeCubit?.close());
    unawaited(_localeCubit?.close());
    unawaited(_gamesFoundGone.close());
    final deepLinkHandler = widget.deepLinkHandler;
    if (widget.disposeDeepLinkHandlerOnDispose && deepLinkHandler != null) {
      unawaited(deepLinkHandler.dispose());
    }
    final activeLocaleController = widget.activeLocaleController;
    if (widget.disposeActiveLocaleControllerOnDispose &&
        activeLocaleController != null) {
      activeLocaleController.dispose();
    }
    final teardown = widget.teardown;
    if (teardown != null) unawaited(teardown());
    BgeFocusLease.detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The tree shape is INVARIANT across the settings-controller lifecycle:
    // `MaterialApp.router` is always the direct child of the bootstrap
    // provider, whether or not the controllers exist yet. Reactivity comes
    // from `setState` (the controllers' stream subscriptions), not from a
    // conditionally-inserted `BlocBuilder` — inserting a wrapper when the
    // cubits appear would remount the whole `MaterialApp.router` subtree
    // and discard in-flight Navigator/overlay state. Once a controller
    // exists it owns the value (seed = embedder default, then any persisted
    // selection); before then the widget fallback applies. `locale` uses an
    // explicit null check, not `??`, because a null controller *value*
    // means "follow system" and must not fall back to [BgeApp.locale].
    return BlocProvider.value(
      value: widget.bootstrapCubit,
      child: _buildMaterialApp(
        themeMode: _themeModeCubit?.state ?? widget.themeMode,
        locale: _localeCubit != null ? _localeCubit!.state : widget.locale,
      ),
    );
  }

  /// Whether a frame has been laid out, so the region may mount. See
  /// [_selectable] — this is not a readiness nicety, it is a crash fix.
  bool _selectionRegionReady = false;

  /// Carries the router across [_selectable]'s frame-two wrap. See
  /// "Keeping the router" there.
  final GlobalKey _routerSlotKey = GlobalKey(
    debugLabel: 'BgeApp router slot',
  );

  /// The app-wide text-selection region (#322), on the platforms that get one.
  ///
  /// Wraps the router's content — so every route, dialog and SnackBar inside
  /// it is selectable — rather than the whole builder output, which would
  /// also swallow the crash overlay. That overlay keeps its own opt-in; see
  /// [FeedbackReviewScreen].
  ///
  /// The region itself is [BgeSelectionRegion], which the tests that host a
  /// screen under it render too (#338). Its doc says why the `Overlay.wrap`
  /// inside it is load-bearing, why that makes it the app's root overlay,
  /// and what anything drag-interactive under it must do (a rule nothing
  /// enforces yet; #857). What stays here is where and when the region
  /// mounts.
  ///
  /// ## Why it waits a frame
  ///
  /// Mounting the region on the first frame crashed the web app on load,
  /// every load, before any interaction (#322 follow-up). The sequence:
  /// `SelectableRegion` registers a focus node → `applyFocusChangesIfNeeded`
  /// notifies `View`'s scope listener → the web engine calls
  /// `requestViewFocusChange` → the browser fires focus **synchronously** →
  /// `didChangeViewFocus` → `findFirstFocus` → the traversal policy sorts
  /// every focus node and reads `FocusNode.rect` on each. That runs during
  /// the build phase, before layout, so `rect` asserts `hasSize` on a render
  /// object that has not been laid out — and the region's own node is the
  /// one it hits, because the nearest render object below its `Focus` is
  /// inside `SelectableRegion` itself.
  ///
  /// It only bites on the *first* view-focus acquisition, which is why one
  /// post-frame callback is enough: by the second frame the view already
  /// holds focus, so registering the node no longer triggers a view-focus
  /// change, and the subtree is laid out anyway.
  ///
  /// Deferred on every platform rather than just web. The bug is web-only,
  /// but one code path is worth more here than a platform branch nobody
  /// tests — and the cost is a single extra rebuild while the splash screen
  /// is up. `bge_app_selection_test.dart` pins both halves.
  ///
  /// Arguably a framework bug — reading `rect` mid-build is not something a
  /// caller can defend against — and worth removing if Flutter guards it.
  ///
  /// ## Platform gating
  ///
  /// Unlike the rest of this builder, the tree shape here does depend on a
  /// condition — and the gate reads the *resolved* theme, which `MaterialApp`
  /// swaps on a brightness or high-contrast change. Four themes that
  /// disagreed on `platform` would therefore add or drop the region
  /// mid-session, on an OS appearance change. The router keeps its State
  /// through that (see "Keeping the router"), but text selection would come
  /// and go with the OS appearance, a selection in progress would be lost,
  /// and the app's root overlay would move (see [BgeSelectionRegion]), with
  /// everything below the router reparented and rebuilt.
  ///
  /// [_debugThemePlatformsAgree] rules that out rather than trusting it: all
  /// four are built by `BgeTheme` from one `_build` and agree by
  /// construction, and an embedder that hand-rolls them and gets it wrong
  /// fails loudly in debug instead of shipping a region that comes and goes.
  ///
  /// The gate is checked here as well as in [BgeSelectionRegion], and before
  /// the readiness check, so a platform without a region never changes this
  /// slot's tree shape on frame two. A region mounted then only to decline
  /// would still change the widget type in the slot. On every touch platform
  /// the router would then be reparented under a region that does nothing,
  /// and everything below it rebuilt, for no gain.
  /// `bge_app_selection_gate_test.dart` pins that frame two leaves those
  /// platforms alone.
  ///
  /// ## Keeping the router
  ///
  /// Where the region does mount, frame two puts it above the router. The
  /// router's slot carries a GlobalKey, so the router moves under the region
  /// with its State. Without the key the `Router` got a new State, which
  /// restores the location the old one last reported. When bootstrap moved
  /// in that same frame, the old State's redirect was lost and the new one
  /// never applied its own, so the app stayed on the splash screen. The
  /// gate test pins that the State survives and that the app follows a
  /// bootstrap change made in that frame.
  Widget _selectable(BuildContext context, Widget content) {
    final router = KeyedSubtree(key: _routerSlotKey, child: content);
    if (!BgeSelection.isEnabledOn(Theme.of(context).platform)) return router;
    if (!_selectionRegionReady) return router;
    return BgeSelectionRegion(child: router);
  }

  /// Whether every theme this app can resolve reports the same `platform`.
  ///
  /// Debug-only, and it exists for [_selectable]: that gate reads the
  /// resolved theme, so a disagreement here is not a cosmetic inconsistency
  /// but text selection appearing or vanishing mid-session, with everything
  /// below the router reparented and rebuilt. Cheap to assert, effectively
  /// impossible to notice otherwise.
  bool _debugThemePlatformsAgree() {
    final platforms = <TargetPlatform>{
      (widget.theme ?? BgeTheme.light()).platform,
      (widget.darkTheme ?? BgeTheme.dark()).platform,
      (widget.highContrastTheme ?? BgeTheme.highContrastLight()).platform,
      (widget.highContrastDarkTheme ?? BgeTheme.highContrastDark()).platform,
    };
    return platforms.length == 1;
  }

  /// The provider for a game image at [url] (#449): from the active
  /// session's [BgeImageLoader], or null, which leaves it to the network,
  /// when no session registers one (web, a native server whose cache
  /// couldn't open, or no one signed in).
  ///
  /// Reads the active server on every call, so a user or server switch
  /// takes effect at the next resolve without a new resolver. What one user
  /// loaded never draws for the next: the native loader's providers are
  /// keyed by user.
  ///
  /// Total, because it runs during build: a server's container throws
  /// [StateError] once its context is disposed, and the orchestrator disposes
  /// contexts while one may still be the active server. A cover built in
  /// that window falls back to the network rather than throwing, which would
  /// bring up the crash prompt.
  ImageProvider<Object>? _resolveGameImage(String url) {
    try {
      return _activeImageLoader()?.load(url);
      // A disposed context's container, not a fault: see above.
      // ignore: avoid_catching_errors
    } on StateError {
      return null;
    }
  }

  /// The active session's [BgeImageLoader], or null when there is none, or
  /// its server's container is already disposed ([_resolveGameImage]).
  ///
  /// The image source's `source`: a scope whose loader changes tells every
  /// image below to resolve again, so a cover already on screen moves to
  /// the next session's loader, or to the network, rather than keep a
  /// provider over a cache that session has closed.
  BgeImageLoader? _activeImageLoader() {
    final container =
        widget.bootstrapCubit.activeServerScope?.active?.container;
    if (container == null) return null;
    try {
      if (!container.isRegistered<BgeImageLoader>()) return null;
      return container.get<BgeImageLoader>();
      // A disposed context's container, not a fault: see above.
      // ignore: avoid_catching_errors
    } on StateError {
      return null;
    }
  }

  Widget _buildMaterialApp({required ThemeMode themeMode, Locale? locale}) {
    assert(
      _debugThemePlatformsAgree(),
      'BgeApp was given themes that disagree on ThemeData.platform. The '
      'text-selection region (#322) is gated on the resolved theme, so the '
      'app would gain or lose text selection the moment the OS switched '
      'appearance, dropping any selection and moving the root overlay. '
      'Override all four themes or none.',
    );
    return MaterialApp.router(
      onGenerateTitle: (context) =>
          ShellLocalizations.of(context).shellAppTitle,
      theme: widget.theme ?? BgeTheme.light(),
      darkTheme: widget.darkTheme ?? BgeTheme.dark(),
      highContrastTheme:
          widget.highContrastTheme ?? BgeTheme.highContrastLight(),
      highContrastDarkTheme:
          widget.highContrastDarkTheme ?? BgeTheme.highContrastDark(),
      themeMode: themeMode,
      locale: locale,
      routerConfig: _router,
      scaffoldMessengerKey: _rootMessenger,
      builder: (context, child) {
        // #49: the offline strip, and the connectivity scope every screen's
        // controls read. Above the Navigator, so both reach every route,
        // the bootstrap screens and sign-in included. Part of `content`, so a
        // pending crash draft's barrier covers the strip like the rest of
        // the app. Outside the selection region, whose first-frame swap
        // would otherwise remount the host. Unconditional, as
        // `SessionRehydrateTrigger` is: the host handles a null service.
        // #47: and, while offline, how many of the session's changes are
        // waiting, which the session's host reports up from below.
        final content = OfflineStripHost(
          connectivity: _rootConnectivity(),
          waiting: _syncWaiting,
          child: _selectable(context, child ?? const SizedBox.shrink()),
        );
        final reporter = widget.feedbackReporter;
        // #302: mounted below, above the Navigator, so it survives every
        // route change, whichever screen shows a re-hydrated cache and the
        // "couldn't refresh" that goes with it. The widget tracks the active
        // server itself; wrapping this subtree in a StreamBuilder instead
        // would remount the whole app whenever a server came or went.
        Widget body = reporter == null
            ? content
            : ValueListenableBuilder<FeedbackReport?>(
                valueListenable: reporter.pendingCrashReport,
                builder: (context, draft, _) {
                  return ValueListenableBuilder<FeedbackReportPreview?>(
                    valueListenable: _reviewPreview,
                    builder: (context, reviewPreview, _) {
                      return Stack(
                        children: [
                          BlockSemantics(
                            key: BgeApp.contentSemanticsBlockerKey,
                            blocking: draft != null,
                            child: ExcludeFocus(
                              excluding: draft != null,
                              child: content,
                            ),
                          ),
                          if (draft != null) ...[
                            // #106: while the crash flow is up, take
                            // priority on the router's back dispatcher so
                            // system back never pops the hidden route
                            // under the barrier. Unmounts (and detaches)
                            // with the overlay.
                            RouterBackInterceptor(
                              dispatcher: _router.backButtonDispatcher,
                              onBack: () => _handleCrashBack(reporter),
                            ),
                            ModalBarrier(
                              dismissible: false,
                              // `scrim` rather than a literal black54. The
                              // schemes author this role as a warm near-black
                              // on the walnut hue, so the veil belongs to the
                              // palette instead of being neutral; a palette
                              // swap carries it. It does NOT vary by
                              // brightness or high contrast — every scheme
                              // authors the same value, and the alpha below is
                              // fixed — so do not read more into it than that.
                              color: Theme.of(context).colorScheme.scrim
                                  .withValues(alpha: 0.54),
                            ),
                            // The builder slot sits ABOVE the router's
                            // Navigator, so the Navigator's Overlay is not
                            // an ancestor here — but both the compact
                            // prompt's comment field and the review
                            // surface's selectable trace require one
                            // (EditableText/SelectableText host their
                            // selection handles/toolbar in an Overlay).
                            // Without it, focusing throws, the hooks
                            // capture the throw, and the refilled draft
                            // slot re-summons the flow — making it
                            // undismissable.
                            //
                            // The selection region [_selectable] mounts,
                            // [BgeSelectionRegion], wraps itself for the
                            // same reason, one level up. It is a separate
                            // Overlay on purpose: this one must unmount
                            // with the crash flow, and the content below
                            // must stay selectable whether or not a draft
                            // is pending.
                            //
                            // One focus scope holds whichever surface is
                            // showing (see the class docs), filling the
                            // Stack as each surface did on its own. The
                            // keys keep a swap remounting the overlay, as
                            // it did when each was the Stack's own child.
                            Positioned.fill(
                              child: FocusScope(
                                node: _crashFocus,
                                onFocusChange: _keepCrashFocus,
                                child: reviewPreview == null
                                    // #69 compact "ask each time" prompt.
                                    ? Overlay.wrap(
                                        key: const ValueKey(
                                          'bge_app.crash_flow.prompt',
                                        ),
                                        child: Align(
                                          alignment: Alignment.bottomCenter,
                                          child: Padding(
                                            padding: EdgeInsets.all(
                                              BgeTokens.of(context).spaceMd,
                                            ),
                                            child: ValueListenableBuilder<bool>(
                                              valueListenable:
                                                  _promptDismissArmed,
                                              builder: (context, armed, _) {
                                                return CrashReportPrompt(
                                                  report: draft,
                                                  // #106: after a first
                                                  // intercepted back, surface
                                                  // the localized live-region
                                                  // dismiss hint.
                                                  showDismissHint: armed,
                                                  onSubmit:
                                                      reporter.service.submit,
                                                  // #76: seed the review slot
                                                  // from the draft plus the
                                                  // typed comment; the overlay
                                                  // then swaps to the full
                                                  // surface below.
                                                  onReviewDetails: (comment) =>
                                                      _openReview(
                                                        draft,
                                                        comment,
                                                      ),
                                                  onDiscard: () =>
                                                      _discardCrashDraft(
                                                        reporter,
                                                      ),
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                      )
                                    // #76 full review & redaction surface.
                                    : Overlay.wrap(
                                        key: const ValueKey(
                                          'bge_app.crash_flow.review',
                                        ),
                                        child: FeedbackReviewScreen(
                                          preview: reviewPreview,
                                          onSubmit: reporter.service.submit,
                                          // Back out of review → compact
                                          // prompt.
                                          onCancel: _closeReview,
                                          // Dismiss after a terminal outcome →
                                          // clear every slot.
                                          onClose: () =>
                                              _discardCrashDraft(reporter),
                                        ),
                                      ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  );
                },
              );
        // #428: the notice of a server database rebuilt, during boot or
        // when a known server is reconnected later (#134). Above the
        // router, so a redirect cannot remove it, and unconditional, so the
        // tree shape never changes.
        body = DatabaseRecoveryNotice(
          bootstrapCubit: widget.bootstrapCubit,
          backButtonDispatcher: _router.backButtonDispatcher,
          onShown: () => _recoveryNoticeUp = true,
          // A crash flow under the notice couldn't take focus while it was
          // up; see the class docs.
          onAcknowledged: () {
            _recoveryNoticeUp = false;
            if (_crashFlowUp) _focusCrashFlow();
          },
          fallbackFocus: () =>
              _router.routerDelegate.navigatorKey.currentState?.focusNode,
          child: body,
        );
        final activeLocaleController = widget.activeLocaleController;
        if (activeLocaleController != null) {
          body = ActiveLocaleCapture(
            controller: activeLocaleController,
            child: body,
          );
        }
        // Unconditional, so the tree shape never changes: the widget
        // handles a null scope and a null connectivity service itself, and
        // an `if` here would remount everything below it the moment either
        // arrived.
        body = SessionRehydrateTrigger(
          scopeSource: () => widget.bootstrapCubit.activeServerScope,
          connectivity: _rootConnectivity(),
          child: body,
        );
        // #449: where every game image below comes from, the root pop-ups
        // (quick looks, the add-to-lineup dialog) and the crash flow's
        // overlay included, so it is the outermost thing the builder
        // returns. The resolver is a method tear-off, equal on every
        // rebuild, and reads the active session on each call. The scope
        // tells its dependents to resolve again only when the session's
        // loader changes: rebuilt on [_homeSession], which moves once a
        // session is live or ends, and so once its loader is registered or
        // its cache closed.
        return ValueListenableBuilder<_HomeSession>(
          valueListenable: _homeSession,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: BgeTextScale.maxScaleFactor,
            child: body,
          ),
          builder: (context, _, child) => BgeImageSource(
            resolve: _resolveGameImage,
            source: _activeImageLoader(),
            child: child!,
          ),
        );
      },
      localizationsDelegates: [
        ...ShellLocalizations.localizationsDelegates,
        ...bgeFeatureLocalizationsDelegates,
        ...widget.additionalLocalizationsDelegates,
      ],
      supportedLocales: ShellLocalizations.supportedLocales,
    );
  }
}

/// Provides the active server's [AuthBloc] above the router and drives the
/// bootstrap gate from its state (#37).
///
/// Rebuilds on each [ActiveServer] emission; the [BlocProvider] is keyed
/// on `serverId` so a server switch tears down the old bloc and builds a
/// new one bound to the new server's repository. When [scope] is null
/// (bootstrap has not succeeded) or has no active server, the child
/// renders without an auth bloc; the router's placeholder builders then
/// apply, and `onAuthenticated`/`onSignedOut` are simply never invoked.
///
/// ## User-session scope (#135)
///
/// This listener is also the single authority for the per-(server, user)
/// dependency scope. On any transition into [AuthAuthenticated] it
/// activates the [UserSessionScope] resolved from the active server's
/// container for the session's user id; on any transition into
/// [AuthUnauthenticated] — explicit sign-out *or* a mid-session
/// authentication loss surfaced by the repository — it deactivates it, so
/// per-user singletons and their live queries never outlive a user change.
///
/// Ordering differs by direction. **Sign-in**: activation completes
/// *before* `onAuthenticated()`, so by the time the router advances to
/// home the user's services are installed; if activation fails, the gate
/// does **not** advance — the shell logs the failure and dispatches
/// [AuthSessionStartFailed], converging the system to a coherent
/// unauthenticated state (an "authenticated" session whose per-user
/// services can never resolve must not persist silently; signing back in
/// retries from clean state). On web that ends the session in this tab only,
/// since another tab may be using it, and the sign-in screen says why (#541).
/// The gate also does not advance when the world changed *during* the
/// activation, in any of three ways: the user switched servers, auth was
/// superseded (a revalidation rejecting the token, a sign-out, a fresh
/// sign-in attempt), or the session scope this handler built was torn down
/// and not yet replaced — the last of which a fast sign-out → sign-back-in
/// produces while the user id still matches.
/// The state that justified advancing has been superseded, nothing would
/// re-emit to correct a wrong advance, and whatever superseded it owns the
/// convergence, so this leg takes no corrective action either (#176). That
/// makes the sign-in leg conditional on the world still holding when the
/// await returns, not merely on activation succeeding. For the same
/// reason the failure leg's recovery is conditional too: it exists to stop a
/// live authenticated session being stranded without services, and
/// dispatches only while there is still such a session.
/// **Sign-out**: `onSignedOut()` runs first — synchronously, in the listener —
/// and the scope pop follows, so the home subtree is already unmounting when
/// its repositories are disposed and no live widget can dispatch into a
/// disposed service; the pop still closes vended streams regardless of UI
/// disposal, which is what the #135 acceptance relies on. A container with no
/// registered [UserSessionScope] (shell tests that don't provide one; any
/// composition with no per-user services) skips the scope step entirely,
/// keeping the prior behavior.
///
/// The same two transitions are reported to [unsentChanges] (#142), which
/// keeps the record behind the sign-in screen's unsent-changes notice.
///
/// ## A user switched in place (#432)
///
/// A third transition runs both legs: another user's session arriving over
/// a live one, which on web is another tab's sign-in moving the shared
/// cookie. The first user's session ends — not deliberately, and without
/// routing to the sign-in screen — and the second's starts, with a
/// one-time notice once it is live.
///
/// ## A server switched to (#134)
///
/// A switch ends the session on the server it leaves: the orchestrator
/// backgrounds that server, which tears its user scope down. Nothing of
/// that reaches the departed bloc's listener, which unmounts with its
/// provider, so the scope watches the active server itself and puts home
/// behind the splash until the new server's bloc has an outcome
/// ([_AuthScopeState._onActiveServer]). Each outcome ends the splash:
/// signed in rebuilds home for that session, signed out routes to the
/// sign-in screen, and a session check that failed routes there too, for
/// its retry view.
class _AuthScope extends StatefulWidget {
  const _AuthScope({
    required this.scope,
    required this.onAuthenticated,
    required this.onSignedOut,
    required this.onSignedInServer,
    required this.unsentChanges,
    required this.homeSession,
    required this.child,
    this.connectivity,
  });

  final ActiveServerScope? scope;
  final VoidCallback onAuthenticated;
  final VoidCallback onSignedOut;

  /// Told the server the mounted bloc is signed in on, just before
  /// [onAuthenticated], and null when that bloc is replaced, signs out, or
  /// goes with no server left active (#985). Null too when a switch leaves
  /// its server, which ends the session there, until a way back opens it
  /// again (#1021). Called during build, and on the active-server stream's
  /// event, so the receiver must not rebuild on it.
  final ValueChanged<String?> onSignedInServer;

  /// Device-global connectivity from the root container (#98); null on
  /// compositions without it. Handed to the [AuthBloc], which owns every
  /// decision made on it.
  final ConnectivityService? connectivity;

  /// Told when a session starts and ends (#142).
  final _UnsentChanges unsentChanges;

  /// Told when a user or a server switch begins and when a session goes
  /// live (#432, #134); see `_BgeAppState._homeSession`.
  final ValueNotifier<_HomeSession> homeSession;

  final Widget child;

  @override
  State<_AuthScope> createState() => _AuthScopeState();
}

/// Stateful only to hold [_authEpoch] (#383), the listener's record of
/// sessions (#432) and the watch on the active server (#134); nothing here
/// affects build.
class _AuthScopeState extends State<_AuthScope> {
  static final BgeLogger _log = BgeLogger('bge.shell.auth_scope');

  /// Counts the auth transitions this scope's listener has acted on.
  ///
  /// The supersession token for a handler that outlived its listener
  /// frame, and the only one available: server and user id describe the
  /// *world*, and a sign-out followed by a same-user sign-in leaves both
  /// reading exactly as they did, so neither can tell this handler's
  /// session from its successor's. `AuthResponse` carries no per-sign-in
  /// field to compare either — `token` is null on web by design (#291) and
  /// `expiresAt` is null until the session endpoint confirms it.
  ///
  /// Same mechanism as `WebAuthRepositoryImpl._sessionEpoch` (#146, #285),
  /// one layer up: bumped before dispatch, captured by the handler,
  /// re-compared on resume.
  ///
  /// Mutated without [setState] deliberately — it is not build-affecting
  /// state, and a rebuild here would re-subscribe the [StreamBuilder]
  /// below for nothing.
  int _authEpoch = 0;

  /// The session the listener last started and has not seen end (#432).
  ///
  /// The listener is handed only the new state, so this is how it knows a
  /// session is open when another user's arrives. Keyed by server as well:
  /// on native a server switch builds a new bloc whose first session is a
  /// different user on a different server, which is not a switch on this
  /// one.
  ({String serverId, String userId})? _openSession;

  /// The session the listener last started, kept past its end (#432).
  ///
  /// A tab another tab signed out shows the sign-in form, and a sign-in
  /// there later reaches this tab over no open session. This is how the
  /// listener tells whether that sign-in is a different user from the one
  /// the tab last showed.
  ({String serverId, String userId})? _lastSession;

  /// The state the transition the listener is acting on came from.
  ///
  /// The listener is handed only the new state, so `listenWhen` records the
  /// old one for it; `BlocListener` calls the listener straight after
  /// `listenWhen` answers true, for the same transition.
  AuthBlocState? _arrivedFrom;

  /// The home session a server switch ended, while the bloc it was live
  /// under is still the one mounted (#134).
  ///
  /// Two switches can land before a frame builds: away, and back. The
  /// provider is keyed by server and builds once, for the server it started
  /// on, so that server's bloc stays and no sign-in outcome is coming to
  /// take home off the splash. Nor is the session still open: the switch
  /// away backgrounded its server, which ends the user session there, and
  /// making the server active again doesn't open it (#1021). So the way
  /// back opens it again, as a sign-in does, and home comes back once it
  /// is live ([_onActiveServer]).
  ///
  /// Kept while it opens, and cleared once it is live
  /// ([_handleAuthenticated]). A switch away again before then ends what
  /// the opening opens, and home, still behind the splash, has no session
  /// of its own to leave, so this is what the next way back opens. An
  /// opening that fails signs the bloc out, so the record it leaves opens
  /// nothing ([_reopenLeftSession]). Cleared too once another bloc is
  /// created, or none is mounted, after which every outcome is a new one.
  ///
  /// Not only home's session: one the listener is still opening when the
  /// switch lands ends with it too ([_sessionOnMountedServer]).
  _HomeSession? _leftSession;

  /// Whether [_leftSession] is being opened again, so the stream's repeat of
  /// the way back starts no second opening (#1021). Ended by a switch away,
  /// which ends that opening with its server, or by the opening landing to
  /// a session that switch ended ([_recordEndedOpening]), and cleared with
  /// [_leftSession].
  bool _reopening = false;

  /// The bloc the keyed provider created last, while it is mounted (#1021).
  ///
  /// What [_leftSession] is opened again under. The listener reads its bloc
  /// from its own context, below the provider, but the way back is seen on
  /// the active-server stream, up here, with no context that reaches it.
  /// Null while no server is active and no bloc is mounted.
  AuthBloc? _mountedBloc;

  /// The server [_mountedBloc] signs in on.
  String? _mountedServerId;

  StreamSubscription<ActiveServer?>? _activeSubscription;

  @override
  void initState() {
    super.initState();
    _watchActive();
  }

  @override
  void didUpdateWidget(_AuthScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scope != widget.scope) _watchActive();
  }

  @override
  void dispose() {
    unawaited(_activeSubscription?.cancel());
    super.dispose();
  }

  void _watchActive() {
    unawaited(_activeSubscription?.cancel());
    _activeSubscription = widget.scope?.watchActive().listen(
      _onActiveServer,
      onError: (Object error, StackTrace stackTrace) => _log.warn(
        'The active-server stream failed; home keeps the session it has',
        error: error,
        stackTrace: stackTrace,
      ),
    );
  }

  /// Puts home behind the splash when the server its session is live on
  /// stops being the active one (#134).
  ///
  /// That session is over: the switch backgrounded its server, which ends
  /// the user session there. Home would otherwise go on showing it, built
  /// from services already torn down, until the new server's session went
  /// live, and the shell around it would offer the new server's screens
  /// with no session to read. [_handleAuthenticated] brings home back, for
  /// the new session.
  ///
  /// Back on the server it left before a frame built, the bloc there is
  /// still the one mounted, and no sign-in outcome is coming. Its session is
  /// opened again instead, not put back: the switch away ended it (#1021,
  /// [_leftSession]).
  ///
  /// The stream re-reads the active server as it delivers, so a round trip
  /// whose two switches both commit before the first delivery arrives as
  /// this server twice, with no other in between. Home's session is checked
  /// against its scope then, and opened again if the round trip ended it.
  ///
  /// Runs on the stream's event, never during build: home rebuilds on the
  /// notifier.
  void _onActiveServer(ActiveServer? active) {
    // With no server active at all, home stays as it was.
    if (active == null) return;
    final left = _leftSession;
    if (left != null) {
      if (left.serverId != active.serverId) {
        // Away again: the opening ends with its server, so the next way
        // back opens it again.
        _reopening = false;
      } else if (!_reopening) {
        _reopenLeftSession(active, left);
      }
      return;
    }
    final session = _sessionOnMountedServer();
    // No session to leave.
    if (session == null) return;
    final returned = session.serverId == active.serverId;
    // Still on its server: the stream replays the active server to each
    // listener, and may repeat it. Unless a round trip ended it unseen.
    if (returned && !_homeSessionEnded(active)) return;
    _leftSession = session;
    // That session is over, so no server has one a link can land on until
    // it is open again (#1021). Otherwise a link that switches back lands
    // at once, and its page builds before the session it reads.
    widget.onSignedInServer(null);
    widget.homeSession.value = (serverId: null, userId: null, switching: true);
    // A pop-up over home reads through the session that just ended, and
    // home's page stays, so nothing else takes it down: a deep link's
    // switch navigates nowhere until it lands.
    _closePopUps(context);
    if (returned) _reopenLeftSession(active, session);
  }

  /// The session a switch away from the mounted bloc's server ends (#1021):
  /// home's once it is live, or else the one the listener is still opening
  /// there, as a sign-in or an in-place user switch does. Backgrounding the
  /// server ends that opening too, and the listener sees no new outcome to
  /// open it again, so the way back must.
  ///
  /// Home's while it has a server and no user, as an in-place switch leaves
  /// it, if nothing is opening there. Null with neither.
  _HomeSession? _sessionOnMountedServer() {
    final home = widget.homeSession.value;
    if (home.userId != null) return home;
    final opening = _openSession;
    final bloc = _mountedBloc;
    if (opening != null &&
        bloc != null &&
        opening.serverId == _mountedServerId &&
        _stillAuthenticatedAs(bloc, opening.userId)) {
      return (
        serverId: opening.serverId,
        userId: opening.userId,
        switching: false,
      );
    }
    return home.serverId == null ? null : home;
  }

  /// Whether home's live session on [active] has ended under it while its
  /// bloc still reports that user, as backgrounding the server ends it.
  /// Only a switch away does that with no transition for the listener.
  bool _homeSessionEnded(ActiveServer active) {
    final userId = widget.homeSession.value.userId;
    final bloc = _mountedBloc;
    if (userId == null || bloc == null) return false;
    if (!_hasUserSessionScope(active)) return false;
    if (!_stillAuthenticatedAs(bloc, userId)) return false;
    try {
      return active.container.get<UserSessionScope>().activeUserId != userId;
    } on Object catch (error, stackTrace) {
      // A scope that won't resolve fails the opening too; leave home to
      // what already governs it.
      _log.warn(
        "The user-session scope didn't resolve; home keeps its session",
        error: error,
        stackTrace: stackTrace,
        context: {'serverId': active.serverId},
      );
      return false;
    }
  }

  /// Opens [left]'s user session again on [active], the server a switch
  /// left and came straight back to before a frame built (#1021).
  ///
  /// Through [_handleAuthenticated], the way a sign-in opens one, so it
  /// lands the way one does. Home stays behind the splash until the
  /// session is live, and is rebuilt for it then. An activation that fails
  /// ends the session, and the sign-in screen shows. The epoch is bumped
  /// first, so a handler still in flight from before the switch is a
  /// superseded one.
  ///
  /// One opening at a time ([_reopening]): the stream's repeat of the way
  /// back starts no other. A switch away ends it, and the next way back
  /// starts another.
  ///
  /// Only while the mounted bloc still reports [left]'s user. Otherwise
  /// auth moved while the app was away: a sign-out, a session the server
  /// ended, another user's session. The bloc's transition is the
  /// listener's, and the listener owns what follows. A session opened here
  /// would be one for a user auth no longer reports, left open under the
  /// sign-in screen.
  void _reopenLeftSession(ActiveServer active, _HomeSession left) {
    final userId = left.userId;
    final bloc = _mountedBloc;
    if (userId == null || bloc == null) return;
    if (!_stillAuthenticatedAs(bloc, userId)) return;
    _reopening = true;
    final epoch = ++_authEpoch;
    unawaited(_handleAuthenticated(active, bloc, userId, epoch));
  }

  /// Records an opening that a switch away from [active] ended as a left
  /// session, once the opening lands to find its session gone (#1021).
  ///
  /// Backgrounding a server waits for the opening there, then ends the
  /// session it opened, and only then does the switch land. So the opening
  /// lands first, while its server still reads as active. The stream can
  /// deliver the round trip that follows as this server alone, which
  /// [_onActiveServer] would otherwise take for a repeat: of a reopen still
  /// going, or of home's server while a sign-in or an in-place user switch
  /// opens there. Home would then wait behind the splash for good.
  ///
  /// Recorded as [_onActiveServer] records a session a switch ends, so the
  /// way back opens it again, whichever way it is delivered. Not opened
  /// here: its server is still being left.
  ///
  /// Only while this opening is still the newest, under the bloc still
  /// mounted and still signed in as [userId], and only if the scope was
  /// torn down rather than taken by another user. A sign-out, another
  /// user's session or a new server is the listener's to act on.
  void _recordEndedOpening(
    ActiveServer active,
    AuthBloc authBloc,
    String userId,
    int epoch,
    UserSessionScope? sessionScope,
  ) {
    if (!mounted || _authEpoch != epoch) return;
    if (!identical(authBloc, _mountedBloc)) return;
    if (_mountedServerId != active.serverId) return;
    if (!_stillAuthenticatedAs(authBloc, userId)) return;
    if (sessionScope == null || sessionScope.activeUserId != null) return;
    _leftSession = (
      serverId: active.serverId,
      userId: userId,
      switching: false,
    );
    _reopening = false;
    widget.onSignedInServer(null);
    widget.homeSession.value = (serverId: null, userId: null, switching: true);
  }

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    if (scope == null) return widget.child;

    return StreamBuilder<ActiveServer?>(
      stream: scope.watchActive(),
      initialData: scope.active,
      builder: (context, snapshot) {
        final active = snapshot.data;
        if (active == null) {
          // The last active server went and none replaced it: no bloc is
          // mounted to be signed in, and the one that was is gone (#985).
          widget.onSignedInServer(null);
          // Nor can a session a switch ended be opened again under it
          // (#1021). Its close is still settling, so it would go on
          // answering as signed in (see [_serverStillActive]).
          _mountedBloc = null;
          _mountedServerId = null;
          _leftSession = null;
          _reopening = false;
          return widget.child;
        }

        return BlocProvider<AuthBloc>(
          // Keyed on serverId: a switch unmounts the old bloc (closing it
          // and its repository subscription) and builds a fresh one. The
          // close is asynchronous — `AuthBloc.close` awaits its
          // subscriptions — so a handler still in flight over the old bloc
          // must not read `isClosed` as "did the server change" (#176). The
          // startup
          // session check is dispatched on creation so every freshly-keyed
          // bloc restores its own server's session.
          key: ValueKey('auth_bloc_${active.serverId}'),
          create: (_) {
            // A fresh bloc has signed in nowhere yet (#985). The listener
            // below reads the bloc in this same build, so this runs on
            // every key change, during build.
            widget.onSignedInServer(null);
            // And whatever session a switch ended can't come back under
            // it (#134).
            _leftSession = null;
            _reopening = false;
            _mountedServerId = active.serverId;
            return _mountedBloc = AuthBloc(
              // Required, so unguarded: every active server has one, and
              // both compositions register it unconditionally (native
              // through its network scope installer, web in
              // registerServerNetworkWeb), as network_scope_installer_test
              // and bootstrap_web_server_scope_test pin.
              // A throw here means the active server's network scope is
              // gone: a composition that never installed it, or a context
              // torn down while still active. The orchestrator's command
              // queue keeps a backgrounding timer's suspend off an active
              // server (#174), so either is a bug, and degrading it to a
              // placeholder would hide it (#219).
              authRepository: active.container.get<AuthRepository>(),
              connectivity: widget.connectivity,
            )..add(const AuthSessionCheckRequested());
          },
          child: BlocListener<AuthBloc, AuthBlocState>(
            // Entry/exit transitions only. `current is AuthAuthenticated`
            // alone was sufficient while equal Authenticated states never
            // re-emitted; #98's verification field makes
            // unverifiedOffline → verified a REAL state change, and this
            // listener re-firing on it would re-run user-session scope
            // activation and re-advance the bootstrap gate on every
            // successful revalidation. Requiring previous to be
            // non-authenticated keeps this listener to what it owns —
            // session start and session end — while verification-only
            // changes flow to presentation via BlocBuilder below.
            //
            // The same reasoning on the way out (#142): unauthenticated
            // carries a cause, so a cause-only change would be a real
            // state change too, and must not re-run the sign-out work.
            //
            // And one transition between two authenticated states (#432):
            // another user's session over a live one. On web every tab
            // shares one cookie, so a sign-in in another tab moves this
            // tab's session to another user with no sign-out in between.
            // Keyed on the user id, so a new session for the same user is
            // not a change.
            //
            // The unauthenticated arm stays `previous is!
            // AuthUnauthenticated` rather than narrowing to `previous is
            // AuthAuthenticated` (#208): a sign-out passes through
            // `AuthLoading` first, so the narrower test would miss every
            // ordinary one.
            //
            // And a session check that failed (#134), for a server
            // switched to while the app is past the auth leg.
            listenWhen: (previous, current) {
              final acts =
                  (current is AuthAuthenticated &&
                      previous is! AuthAuthenticated) ||
                  (current is AuthUnauthenticated &&
                      previous is! AuthUnauthenticated) ||
                  (current is AuthSessionCheckFailed &&
                      previous is! AuthSessionCheckFailed) ||
                  (current is AuthAuthenticated &&
                      previous is AuthAuthenticated &&
                      current.session.user.id != previous.session.user.id);
              if (acts) _arrivedFrom = previous;
              return acts;
            },
            listener: (context, state) {
              // Bumped for every transition this listener acts on, before
              // anything is dispatched, so a handler's captured value is
              // stale the moment the next one starts (#383).
              var epoch = ++_authEpoch;
              if (state is AuthAuthenticated) {
                final userId = state.session.user.id;
                final departing = _openSession;
                final switching =
                    departing != null &&
                    departing.serverId == active.serverId &&
                    departing.userId != userId;
                if (switching) {
                  _endSessionInPlace(context, active);
                  // A second bump: the end and the start are two
                  // transitions, and a handler from either must see the
                  // other as newer.
                  epoch = ++_authEpoch;
                }
                // Another user's session reaching a tab resting signed out:
                // this tab's own sign-in passes through `AuthLoading`, so
                // one arriving straight from the sign-in form came from
                // another tab (#432). The same user signing back in is no
                // change of account, and needs no notice.
                final arrivedFrom = _arrivedFrom;
                final lastSession = _lastSession;
                final replacing =
                    departing == null &&
                    (arrivedFrom is AuthUnauthenticated ||
                        arrivedFrom is AuthOperationFailure) &&
                    lastSession != null &&
                    lastSession.serverId == active.serverId &&
                    lastSession.userId != userId;
                _openSession = (serverId: active.serverId, userId: userId);
                _lastSession = _openSession;
                // Before activation, so the count a failed one's recovery
                // leads to waits for this record (#142).
                widget.unsentChanges.sessionStarted(active, userId);
                // Captured synchronously — the async handler outlives this
                // listener frame and needs the bloc for the fallback on
                // activation failure.
                final authBloc = context.read<AuthBloc>();
                // Fire-and-forget from the framework's perspective; the
                // ordering that matters (activation before the gate
                // callback) is owned inside the handler, and the context
                // serializes scope operations, so overlapping handlers
                // cannot interleave scope mutations (#135).
                unawaited(
                  _handleAuthenticated(
                    active,
                    authBloc,
                    userId,
                    epoch,
                    onLive: switching || replacing
                        ? _switchNotice(context, state.session.user)
                        : null,
                  ),
                );
              } else if (state is AuthUnauthenticated) {
                _openSession = null;
                // So it never names a server that is signed out (#985).
                widget.onSignedInServer(null);
                widget.unsentChanges.sessionEnded(
                  active,
                  deliberately: state.cause == SignOutCause.user,
                );
                // Route first: the gate callback is synchronous here (its
                // original pre-#135 semantics — a throw surfaces through
                // the listener, not as an unhandled zone error), and the
                // home subtree starts unmounting before the scope pop
                // disposes its repositories.
                _closePopUps(context);
                widget.onSignedOut();
                unawaited(_deactivateSessionScope(active));
              } else if (state is AuthSessionCheckFailed) {
                // Only a bloc's first check, or a retry of it, fails this
                // way, so no session is open here to end. At startup the
                // gate is already on the auth leg and this does nothing.
                // After a switch from a signed-in server it is still past
                // it, with home behind the splash (#134): going back to the
                // auth leg is what shows this server's retry view, and its
                // way to the server manager.
                widget.onSignedOut();
              }
            },
            // #141: app resume, the third revalidation trigger. A dispatch
            // trigger rather than chrome, hence a sibling of the banner
            // host; rationale lives on the widget.
            child: AuthLifecycleRevalidationTrigger(
              child: _UnverifiedSessionBannerHost(child: widget.child),
            ),
          ),
        );
      },
    );
  }

  /// Whether [active]'s composition registers a [UserSessionScope]. Both
  /// platforms register one now (#135 native, #137 web); a composition
  /// without per-user services still legitimately has none.
  ///
  /// Presence only, not `tryGet`: once registered the scope is required, so
  /// callers resolve it with `get` inside their own failure handling. A
  /// factory that throws is then a failed activation, recovered by ending
  /// the session, rather than one going live without its per-user services
  /// (#219).
  bool _hasUserSessionScope(ActiveServer active) =>
      active.container.isRegistered<UserSessionScope>();

  /// Whether [active] is still the server the app is living in.
  ///
  /// The authoritative staleness signal for a handler that outlived its
  /// listener frame, and *not* interchangeable with `authBloc.isClosed`: a
  /// server switch unmounts the old provider, but [AuthBloc.close] awaits
  /// two subscription cancellations before `super.close()`, so the departed
  /// bloc goes on answering `isClosed == false` — and `state` goes on
  /// answering with the departed server's session — well past the unmount
  /// (measured in a widget test: still false a second later). The scope
  /// answers synchronously and is never behind (#176).
  bool _serverStillActive(ActiveServer active) =>
      widget.scope?.active?.serverId == active.serverId;

  /// Whether [authBloc] still reports an authenticated session for
  /// [userId]. Checked alongside [_serverStillActive], never instead of it.
  bool _stillAuthenticatedAs(AuthBloc authBloc, String userId) {
    if (authBloc.isClosed) return false;
    final current = authBloc.state;
    return current is AuthAuthenticated && current.session.user.id == userId;
  }

  /// Activates the user-session scope for [userId], then advances the
  /// bootstrap gate. On activation failure the gate does **not** advance:
  /// the failure is logged and [AuthSessionStartFailed] is dispatched so the
  /// system converges to unauthenticated instead of stranding an
  /// authenticated session whose per-user services can never resolve (#135)
  /// — signing back in retries activation from a clean scope.
  ///
  /// [onLive] runs once the session is live and the gate has been told, and
  /// not at all if it never goes live.
  Future<void> _handleAuthenticated(
    ActiveServer active,
    AuthBloc authBloc,
    String userId,
    int epoch, {
    VoidCallback? onLive,
  }) async {
    UserSessionScope? sessionScope;
    if (_hasUserSessionScope(active)) {
      try {
        sessionScope = active.container.get<UserSessionScope>();
        await sessionScope.activate(userId);
      } on Object catch (error, stackTrace) {
        // Recovery is this handler's to dispatch only while it still owns
        // the session. Three ways it stops owning it:
        //
        // Superseded: another transition has been acted on since. This is
        // the only one that catches a sign-out followed by a same-user
        // sign-back-in — server and user id both read live for the *newer*
        // session, so without the epoch this leg ends a session that has
        // just been activated successfully (#383). The scope cannot
        // answer it either: by the time this runs the re-activation has
        // typically landed, so `activeUserId` reads as this user.
        //
        // Server gone: the switch closed the bloc's subtree, and nothing
        // over there is waiting on a recovery.
        //
        // Auth moved on: a sign-out that landed while the activation was
        // failing has already converged the system, and a fresh sign-in
        // still in `AuthLoading` will converge on its own — its own
        // handler owns whatever follows. Dispatching into either costs a
        // second onSignedOut/deactivate pair, and on native a network round
        // trip, for a session that is already gone (#176).
        final superseded = _authEpoch != epoch;
        final serverLive = _serverStillActive(active);
        final authLive = _stillAuthenticatedAs(authBloc, userId);
        final recovering = !superseded && serverLive && authLive;
        _log.error(
          recovering
              ? 'User-session scope activation failed; ending the session to '
                    'recover'
              : 'User-session scope activation failed; a newer session owns '
                    'the recovery',
          error: error,
          stackTrace: stackTrace,
          // Predicates, never user ids — the success leg's log channel
          // holds to the same rule.
          context: {
            'serverId': active.serverId,
            'superseded': superseded,
            'serverStillActive': serverLive,
            'authStillLive': authLive,
          },
        );
        if (recovering) {
          // Not the user's request, so the sign-in screen keeps the notice
          // if they have changes waiting (#142). Nor a sign-out: the session
          // may have started in another tab of this browser (#541).
          authBloc.add(const AuthSessionStartFailed());
        }
        return;
      }
    }
    // The activation above is awaited, and three things can go stale under
    // it. The gate advances only if all three still hold, and it takes
    // no corrective action either way — whatever superseded this handler
    // owns the convergence (#176).
    //
    // The server: the user can switch servers, which unmounts this
    // handler's whole auth subtree. Its captured bloc does not notice
    // promptly (see [_serverStillActive]), so advancing here would route
    // to home on behalf of a server nobody is looking at.
    //
    // Auth: a revalidation can reject the restored token, or a sign-out
    // can land. Advancing on a superseded state routes to home for a
    // session the server has already disowned, and nothing re-emits to
    // correct it — a value-equal AuthUnauthenticated is deduped by bloc
    // state equality.
    //
    // The scope: a sign-out queued behind this activation tears the
    // session scope down, and `activeUserId` is null *before* this line
    // runs. Not because the teardown finishes first — it does not — but
    // because both implementations null the id in the first synchronous
    // statement of teardown (`ContainerUserSessionScope._teardown`,
    // `ServerContextImpl._teardownUserScope`), and the serialization
    // chain runs that prefix before the activation caller resumes. The
    // re-activation that would restore the id is queued behind the
    // teardown and lands after it (measured, not assumed). The read
    // below sits in the window between them, which is why there is no
    // deactivation here. But on a fast sign-out → sign-back-in that
    // same queueing means auth alone reads "authenticated, same user"
    // while no user scope exists at all; routing home there mounts the
    // per-user subtree over services nobody has installed. The second
    // handler advances the gate itself once its own activation lands.
    final serverLive = _serverStillActive(active);
    final authLive = _stillAuthenticatedAs(authBloc, userId);
    final scopeLive =
        sessionScope == null || sessionScope.activeUserId == userId;
    if (!serverLive || !authLive || !scopeLive) {
      _log.warn(
        'Auth or its user scope changed during user-session activation; '
        'leaving the bootstrap gate on the auth leg',
        // Which of the three failed, and whether the bloc outlived the
        // activation at all, are different diagnoses with different
        // follow-up — a bare "something changed" breadcrumb cannot tell
        // them apart. Reported as predicates rather than ids: no user id
        // has ever been written to this log channel.
        context: {
          'serverId': active.serverId,
          'serverStillActive': serverLive,
          'authStillLive': authLive,
          'scopeStillLive': scopeLive,
          'authBlocClosed': authBloc.isClosed,
        },
      );
      _recordEndedOpening(active, authBloc, userId, epoch, sessionScope);
      return;
    }
    // Ahead of the gate callback, so a home it routes to is built for this
    // session. A user switched in place is already on home, and so may be a
    // server switched to, and this is what rebuilds it (#432, #134). The
    // server is part of the value because two servers can sign in users
    // with the same id. Not once this scope has unmounted: the app may be
    // gone, and the notifier with it, while a route builds home afresh
    // anyway.
    if (mounted) {
      _leftSession = null;
      _reopening = false;
      widget.homeSession.value = (
        serverId: active.serverId,
        userId: userId,
        switching: false,
      );
    }
    // After the checks above, so this publishes only while the server is
    // still active, its bloc still signed in as this user and that user's
    // scope live, and only while this scope is mounted. The epoch isn't
    // checked: a handler a same-user sign-in superseded publishes the same
    // server, which is still true. Ahead of the gate callback, whose drain
    // may read it (#985).
    if (mounted) widget.onSignedInServer(active.serverId);
    try {
      widget.onAuthenticated();
    } on Object catch (error, stackTrace) {
      // The callback runs in an unawaited async continuation; without
      // this guard a throw (e.g. the bootstrap cubit closed during the
      // await above) becomes an unhandled zone error.
      _log.error(
        'Bootstrap gate callback threw after sign-in',
        error: error,
        stackTrace: stackTrace,
        context: {'serverId': active.serverId},
      );
    }
    if (mounted) onLive?.call();
  }

  /// Ends the open session without leaving the signed-in shell, because
  /// another user's session has replaced it (#432).
  ///
  /// The unauthenticated arm's work minus its routing: no `onSignedOut()`,
  /// which would flash the sign-in screen for a session the user never left.
  /// Not a deliberate sign-out, so the departing user's unsent-changes
  /// record stays (#142).
  ///
  /// Screens opened under the departing user are closed first, for the
  /// reason the sign-out arm routes first: they hold repositories the scope
  /// pop is about to dispose. Going home does that: the `go` leaves home
  /// alone on the navigation shell's stack, whatever was pushed or gone to
  /// before, and [_closePopUps] closes the modals open over it.
  /// Home itself shows the splash until the new user's scope is live, and is
  /// rebuilt for them then (see `_BgeAppState._homeSession`).
  ///
  /// The deactivation starts before the move, not after. It ends the
  /// session's lease in this turn and queues the teardown, so the move
  /// still comes before any repository is disposed. But a page asked whether
  /// it may go, as the page showing a new API key's secret is, has to see
  /// that its session is over (#1028). Otherwise it asks the departing user
  /// to stay, the second pass of [_closePopUps] takes that question down,
  /// and the move is refused, which keeps the page.
  void _endSessionInPlace(BuildContext context, ActiveServer active) {
    widget.unsentChanges.sessionEnded(active, deliberately: false);
    widget.homeSession.value = (
      serverId: active.serverId,
      userId: null,
      switching: true,
    );
    _closePopUps(context);
    unawaited(_deactivateSessionScope(active));
    GoRouter.maybeOf(context)?.go(AppRoutes.home);
  }

  /// Closes the pop-ups and dialogs open on the root navigator as a session
  /// ends, such as a game's quick look over home (#707).
  ///
  /// Every modal goes on the root navigator, above the navigation shell, and
  /// `ShellModalGuard` takes one down once the shell page it was opened over
  /// leaves, or the shell does (#414). A user switched in place goes home
  /// ([_endSessionInPlace]), and home's page stays, so one over home would
  /// outlive the session: over the next user's home, still showing the
  /// departing user's game, and reading through repositories the scope pop
  /// is about to dispose. Sign-out closes them here too, at once, where the
  /// guard would wait for the frame to end.
  ///
  /// Closed twice. Now, and again after the next frame, once the routing
  /// has landed: `go` and the bootstrap redirect are synchronous, and the
  /// router builds its new pages in that frame. Popping stops at the first
  /// page, so the second pass is for a modal under a page on the root
  /// navigator itself. A page opened from a pop-up arrives beneath it, on
  /// the shell's navigator, so it never hides one from the first pass.
  static void _closePopUps(BuildContext context) {
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator == null) return;
    bool isPage(Route<dynamic> route) => route.settings is Page<Object?>;
    navigator.popUntil(isPage);
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (navigator.mounted) navigator.popUntil(isPage);
      }, debugLabel: '_AuthScope.closePopUps')
      // A post-frame callback asks for no frame of its own.
      ..ensureVisualUpdate();
  }

  /// The one-time notice that this tab now shows [user]'s account (#432),
  /// or null where there is nowhere to show it.
  ///
  /// The messenger and the copy are taken now, while [context] is current;
  /// the notice itself waits until the new session is live.
  VoidCallback? _switchNotice(BuildContext context, AuthUser user) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return null;
    final message = ShellLocalizations.of(context)
        .shellSessionSwitchedNotice(user.username);
    return () => messenger.replaceSnackBar(message);
  }

  /// Pops the user-session scope after the gate has routed away (#135):
  /// the departing user's services are disposed and their live streams
  /// closed while the home subtree unmounts. Failures are logged — the
  /// user is already signed out; a scope bug must not resurface as an
  /// unhandled zone error.
  Future<void> _deactivateSessionScope(ActiveServer active) async {
    if (!_hasUserSessionScope(active)) return;
    try {
      await active.container.get<UserSessionScope>().deactivate();
    } on Object catch (error, stackTrace) {
      _log.error(
        'User-session scope deactivation failed',
        error: error,
        stackTrace: stackTrace,
        context: {'serverId': active.serverId},
      );
    }
  }
}

/// The lease `_BgeAppState._sessionLease` hands a screen built while no user
/// session is open in a composition that hosts them: ended from the start
/// (#694).
final class _NoSessionLease implements SessionLease {
  const _NoSessionLease();

  @override
  bool get isLive => false;

  @override
  Future<void> get ended => Future<void>.value();
}

/// Whose session home is built for and on which server, and whether a
/// switch to another user (#432) or another server (#134) is under way.
typedef _HomeSession = ({String? serverId, String? userId, bool switching});

/// Resolves an **optional** service from [active]'s per-server container,
/// or null where the composition registers none or its factory throws. A
/// throwing factory is logged by `tryGet` and reads as absent (#218). The
/// per-server counterpart of `_BgeAppState._rootService`.
T? _serverService<T extends Object>(ActiveServer active) =>
    active.container.tryGet<T>();

/// The shell's half of the unsent-changes notice (#142).
///
/// Keeps the per-server [UnsentChangesNoticeRepository] told whose session
/// is open, and reads its count for the sign-in screen. Session start
/// records the user. A sign-out the user asked for retires them. Every
/// other ending leaves them recorded, so the sign-in screen can say how many
/// of their changes are waiting. That covers the server rejecting the
/// session, the shell's recovery from a failed activation, and the app
/// being killed while they were signed in.
///
/// Recorded at the start rather than the end because one ending has no
/// user in memory: a stored session rejected at the next launch never
/// reaches [AuthAuthenticated].
///
/// ## Order
///
/// The writes are fire-and-forget, since neither may hold up routing. They
/// run one after another, though, and a count waits for every write asked
/// for before it. So a deliberate sign-out's retire lands before the
/// sign-in screen reads, and so does the record of a session whose
/// activation failed, whatever order the database runs statements in.
///
/// Failures are logged with the server and never the user id, the rule the
/// auth scope's channel has always kept, and never thrown. A failed write
/// logs its error by type alone, since the error's own text can carry the
/// id the write bound. Both platforms register the repository in their
/// server-scope storage install, over the same `ServerDatabase`; where a
/// composition registers none, all of this is a no-op.
class _UnsentChanges {
  static final BgeLogger _log = BgeLogger('bge.shell.unsent_changes');

  /// How long the sign-in screen may hold its splash for the count. A cold
  /// read opens the server database first, and that takes well under this.
  /// A read that runs past it is a fault: it's logged, and the screen shows
  /// without the notice rather than keeping the user from signing in.
  static const Duration _countBudget = Duration(seconds: 2);

  /// The user whose session last started, until it ends.
  ///
  /// Not keyed by server. A server switch can carry it over, but on the new
  /// server a session has to start before one can end deliberately, and the
  /// start replaces it.
  String? _openUserId;

  /// The last record write asked for; each one waits for the one before.
  Future<void> _writes = Future<void>.value();

  void sessionStarted(ActiveServer active, String userId) {
    _openUserId = userId;
    _write(
      active,
      'Recording the session start for unsent changes failed',
      (notice) => notice.recordSessionStarted(userId),
    );
  }

  void sessionEnded(ActiveServer active, {required bool deliberately}) {
    final userId = _openUserId;
    _openUserId = null;
    if (!deliberately || userId == null) return;
    _write(
      active,
      'Recording the sign-out for unsent changes failed',
      (notice) => notice.recordSignedOut(userId),
    );
  }

  /// The sign-in screen's count of unsent changes on [active], or null
  /// where there's nothing to count them with. A failed or overdue read is
  /// logged and counts zero: the user came to sign in, and an error there
  /// would be about a notice they never saw.
  Future<int> Function()? countOf(ActiveServer active) {
    final notice = _serverService<UnsentChangesNoticeRepository>(active);
    if (notice == null) return null;
    Future<int> afterWrites() async {
      await _writes;
      return notice.unsentChangesCount();
    }

    return () async {
      try {
        return await afterWrites().timeout(_countBudget);
      } on Object catch (error, stackTrace) {
        _log.error(
          'Unsent-changes count failed; the sign-in screen shows no notice',
          error: error,
          stackTrace: stackTrace,
          context: {'serverId': active.serverId},
        );
        return 0;
      }
    };
  }

  void _write(
    ActiveServer active,
    String failure,
    Future<void> Function(UnsentChangesNoticeRepository notice) write,
  ) {
    final notice = _serverService<UnsentChangesNoticeRepository>(active);
    if (notice == null) return;
    _writes = _writes.then((_) async {
      try {
        await write(notice);
      } on Object catch (error, stackTrace) {
        // The type only: a database error's text lists the statement's bound
        // values, and both writes bind the user id.
        _log.error(
          failure,
          stackTrace: stackTrace,
          context: {
            'serverId': active.serverId,
            'cause': error.runtimeType.toString(),
          },
        );
      }
    });
  }
}

/// Hosts the #98 unverified-session banner above the auth shell's
/// navigator, so it shows on every route inside the auth [ShellRoute]
/// without any route opting in: the sign-in route, and the navigation shell
/// that holds every signed-in route (#414), settings, feedback and
/// create-household among them (#145). The banner spans the window above
/// the shell's rail, and a dismissal holds across every screen, since the
/// host stays put while the pages beneath it change.
///
/// Owns TWO things that must never disagree (#98 review):
///
/// 1. **Dismissal**, per-episode: dismissing hides the banner until the
///    unverified condition next transitions false→true (a new episode).
/// 2. **Inset compensation**: the banner's own SafeArea consumes the top
///    window inset while it shows, so the content below must have that
///    inset REMOVED — otherwise every route's app bar adds a second
///    status-bar-height gap under the banner. When the banner is hidden
///    (condition cleared OR dismissed), the content keeps its inset.
///
/// A banner-internal dismissal (the earlier design) breaks invariant 2:
/// the banner hides itself while the host, unaware, keeps the inset
/// removed, and content underlaps the status bar. Both decisions live
/// here so they cannot diverge.
///
/// The banner also steps aside while the offline strip (#49) is on screen,
/// its "Back online" included, so one notice at a time talks about the
/// connection. It returns once the strip collapses if the session is still
/// unverified. Stepping aside is not a dismissal: the episode's dismissal
/// state is untouched.
///
/// The content below the banner sits in its own semantics container. Every
/// route carries a modal barrier whose [BlockSemantics] drops the semantics
/// of whatever was painted before it, up to the nearest container. Without
/// one here the banner, painted before the shell's routes, never reached a
/// screen reader: neither its message nor its dismiss control (#98). The
/// offline strip's host carries the same container for the same reason
/// (#49).
class _UnverifiedSessionBannerHost extends StatefulWidget {
  const _UnverifiedSessionBannerHost({required this.child});

  final Widget child;

  @override
  State<_UnverifiedSessionBannerHost> createState() =>
      _UnverifiedSessionBannerHostState();
}

class _UnverifiedSessionBannerHostState
    extends State<_UnverifiedSessionBannerHost> {
  bool _dismissedThisEpisode = false;

  static bool _isUnverified(AuthBlocState state) =>
      state is AuthAuthenticated && state.isUnverifiedOffline;

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<AuthBloc, AuthBlocState>(
      listenWhen: (previous, current) =>
          !_isUnverified(previous) && _isUnverified(current),
      // A new episode rearms dismissal — the condition re-occurring is new
      // information even if the user dismissed the last occurrence.
      listener: (_, _) => setState(() => _dismissedThisEpisode = false),
      buildWhen: (previous, current) =>
          _isUnverified(previous) != _isUnverified(current),
      builder: (context, state) {
        final shellL10n = ShellLocalizations.of(context);
        final showBanner =
            _isUnverified(state) &&
            !_dismissedThisEpisode &&
            !BgeConnectivityScope.noticeShowingOf(context);
        return Column(
          children: [
            UnverifiedSessionBanner(
              visible: showBanner,
              message: shellL10n.shellUnverifiedSessionMessage,
              dismissLabel: shellL10n.shellUnverifiedSessionDismiss,
              onDismiss: () => setState(() => _dismissedThisEpisode = true),
            ),
            Expanded(
              // Present whether or not the banner shows; see the class docs.
              child: Semantics(
                container: true,
                explicitChildNodes: true,
                // The banner consumed the top inset while it shows; strip
                // it from the content or app bars below inset a second time.
                // Always wrapped, so showing or hiding the banner only
                // switches `removeTop` and never reshapes the tree above
                // the shell's routes.
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: showBanner,
                  child: widget.child,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Resolves who is looking and the household's member invite policy, then
/// shows the send-invite form (#455, #569).
///
/// Cache reads that take a frame or two. Until both have answered once the
/// page shows a spinner under the form's own title, so the route does not
/// flash a different screen first. A failed role read is a viewer the cache
/// cannot place, and a household list that fails before it answers is a
/// policy nobody knows; the form answers either with its not-allowed text.
///
/// Asked again whenever the household's roster or the households change,
/// the household detail screen's way: on a deep link the cache may be cold
/// when the route opens, and the hydrate's rows are what let the form open.
/// A role or a policy changed under the open form reaches it the same way,
/// so a switch to `Off` replaces a member's form with the reason. Once a
/// stream has answered, an error on it leaves the last answer standing.
class _SendHouseholdInviteRoute extends StatefulWidget {
  const _SendHouseholdInviteRoute({
    required this.householdId,
    required this.repository,
    required this.remote,
    required this.users,
    required this.session,
    this.onRefresh,
    super.key,
  });

  final String householdId;
  final HouseholdRepository repository;
  final HouseholdInviteRemoteDataSource remote;
  final UserRemoteDataSource users;

  /// The user session [repository] and [remote] came from, for the form's
  /// late outcome (#694).
  final SessionLease session;

  /// Runs the households' own pass after a send refused with 403.
  final Future<void> Function()? onRefresh;

  @override
  State<_SendHouseholdInviteRoute> createState() =>
      _SendHouseholdInviteRouteState();
}

class _SendHouseholdInviteRouteState extends State<_SendHouseholdInviteRoute> {
  StreamSubscription<List<HouseholdMember>>? _members;
  StreamSubscription<List<Household>>? _households;

  /// The newest household list, once [_householdsAnswered].
  List<Household>? _latestHouseholds;
  bool _householdsAnswered = false;

  /// Who is looking under which policy, once both have answered. A record,
  /// so a null role or policy still reads as an answer.
  ({HouseholdRole? role, MemberInvitePolicy? policy})? _viewer;

  /// Role reads started, and the newest one applied. Each event starts a
  /// read, and one that resolves after a newer one is dropped.
  int _readsStarted = 0;
  int _readApplied = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reread());
    _members = widget.repository
        .watchMembers(widget.householdId)
        .listen(
          (_) => unawaited(_reread()),
          // The last answer stands.
          onError: (Object _) {},
        );
    _households = widget.repository.watchHouseholds().listen(
      (households) {
        _latestHouseholds = households;
        _householdsAnswered = true;
        unawaited(_reread());
      },
      onError: (Object _) {
        // The last answer stands, or with none yet, no policy is known.
        if (_householdsAnswered) return;
        _householdsAnswered = true;
        unawaited(_reread());
      },
    );
  }

  @override
  void dispose() {
    unawaited(_members?.cancel());
    unawaited(_households?.cancel());
    super.dispose();
  }

  /// Reads the role again, and shows it with the newest policy, so the two
  /// change on screen together.
  Future<void> _reread() async {
    final read = ++_readsStarted;
    final role = await _readRole();
    if (!mounted || read < _readApplied || !_householdsAnswered) return;
    _readApplied = read;
    final household = _latestHouseholds
        ?.where((household) => household.id == widget.householdId)
        .firstOrNull;
    setState(
      () => _viewer = (
        role: role,
        policy: household?.settings?.memberInvitePolicy,
      ),
    );
  }

  Future<HouseholdRole?> _readRole() async {
    try {
      final member = await widget.repository.getCurrentUserMember(
        widget.householdId,
      );
      return member?.role;
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewer = _viewer;
    if (viewer == null) {
      return BgePage(
        title: Text(HouseholdLocalizations.of(context).inviteSendTitle),
        width: BgePageWidth.pane,
        centerVertically: true,
        child: Center(
          child: BgeLoadingState(
            label: ShellLocalizations.of(context).shellInviteSendLoading,
          ),
        ),
      );
    }
    return SendHouseholdInviteScreen(
      householdId: widget.householdId,
      viewerRole: viewer.role,
      memberInvitePolicy: viewer.policy,
      remote: widget.remote,
      users: widget.users,
      session: widget.session,
      onRefresh: widget.onRefresh,
      onSent: (ctx) => leaveIfCurrent(ctx, widget.session, () => ctx.pop()),
      // Back from Sent returns to where the form was opened from: the
      // household's settings (#1272) or the household, even under a form
      // opened from its invites by a viewer who has since lost them (#569).
      // Pops, rather than a `go`, keep that page and what is beneath it.
      onMemberSent: (ctx) => leaveIfCurrent(ctx, widget.session, () {
        final router = GoRouter.of(ctx);
        while (!_memberSentLandings.contains(router.state.fullPath) &&
            router.canPop()) {
          router.pop();
        }
        unawaited(router.push<void>(AppRoutes.invitesSent));
      }),
    );
  }
}

/// The pages a member's sent invite pops back to, beneath Sent (#569): the
/// household's settings, where the Invite row is (#1272), or the household,
/// where a deep link to the form opens it.
const Set<String> _memberSentLandings = {
  AppRoutes.householdSettings,
  AppRoutes.householdDetail,
};

/// Puts [location], what a create made, in place of the spent create form
/// at [context], so back can never land on the form again (#162, #271).
///
/// Under [Router.neglect] because on web a pushed route reaches the address
/// bar (#321), and the replacement would otherwise be a new browser history
/// entry after the form's, which browser Back returns to. Neglected, it
/// takes the form's entry instead. Native keeps no browser history, so it
/// changes nothing there.
void _replaceSpentForm(BuildContext context, String location) =>
    Router.neglect(context, () => context.pushReplacement(location));

/// Puts [tab], the tab the screen of the event [eventId] at [context] has
/// settled on, and [date], the date beside it, in the event's location in
/// place of the ones it has (#856, #1042). A change of either keeps the
/// other, since the screen tells both each time.
///
/// A replace keeps the event's page and its key, so the screen, its blocs
/// and the stack beneath it stay, and Back still returns to wherever the
/// event was opened from. A `go` would build the stack anew from the
/// location. Under [Router.neglect], so on the web it takes the event's
/// browser history entry rather than adding one, and Back leaves the event.
///
/// Only while the router's top location is still this event's detail: its
/// route, and the id its path carries, compared decoded, so a link that
/// spells the id another way than [AppRoutes.eventDetailOf] does still
/// counts. The screen tells a tab only while its route is on top of its own
/// navigator, which is the navigation shell's. While a page outside the
/// shell comes in over the whole of it, such as the not-found page, the
/// event's route is still on top there, and a replace would put the event's
/// location in place of wherever the app went. The top is read from the
/// router's current configuration: [GoRouterState.of] at [context] is the
/// event's own route's, not the top one's.
void _replaceEventLocation(
  BuildContext context,
  String eventId,
  EventScreenTab tab,
  String? date,
) {
  final router = GoRouter.of(context);
  // The not-found page matches no route, so there is no top to read.
  if (router.routerDelegate.currentConfiguration.isEmpty) return;
  final top = router.state;
  if (top.fullPath != AppRoutes.eventDetail ||
      top.pathParameters[AppRoutes.eventIdParam] != eventId) {
    return;
  }
  Router.neglect(
    context,
    () => context.replace(
      AppRoutes.eventDetailOf(eventId, tab: tab.query, date: date),
    ),
  );
}

/// Puts [tab], the tab the friends screen at [context] has settled on, in
/// its location in place of the one it has (#1213), leaving the parameter
/// out for Friends, its first.
///
/// A replace keeps the screen's page and its key, so the screen and its
/// cubit stay, and Back still returns to wherever it was opened from. Under
/// [Router.neglect], so on the web it takes the screen's browser history
/// entry rather than adding one, and Back leaves the screen.
///
/// Only while the router's top location is still the friends screen: the
/// screen tells a tab whenever its tab controller moves, and a replace while
/// another page is on top would put the friends location in its place. The
/// top is read from the router's current configuration, as
/// [_replaceEventLocation] reads it.
void _replaceFriendsLocation(BuildContext context, FriendsTab tab) {
  final router = GoRouter.of(context);
  // The not-found page matches no route, so there is no top to read.
  if (router.routerDelegate.currentConfiguration.isEmpty) return;
  if (router.state.fullPath != AppRoutes.friends) return;
  Router.neglect(
    context,
    () => context.replace(
      AppRoutes.friendsOf(tab: tab == FriendsTab.friends ? null : tab.name),
    ),
  );
}

/// The #36 add-server screen for one [ServerDeepLink], or none, built by
/// `_BgeAppState._serverAddFlow`. `onBusy` hears when an add starts, and
/// when it fails.
typedef _ServerAddFlow = Widget Function(
  ServerDeepLink? link, {
  ValueChanged<bool>? onBusy,
});

/// First run's add flow, for the server link with an address that the slot
/// holds (#971).
///
/// The flow is built for the link held when the screen first shows. A
/// newer one with an address replaces it, with a new form and bloc, so the
/// form fills in and the add is checked against the server that link names.
/// A link with no address, or an app link, leaves the form alone: it has
/// nothing to fill in, and still waits in the slot.
///
/// Not while an add is under way or has succeeded: closing the bloc then
/// would drop its success, with the server saved. A link that arrived then
/// is taken up if the add fails.
class _FirstRunServerAdd extends StatefulWidget {
  const _FirstRunServerAdd({required this.holder, required this.flow});

  final PendingDeepLinkHolder holder;
  final _ServerAddFlow flow;

  @override
  State<_FirstRunServerAdd> createState() => _FirstRunServerAddState();
}

class _FirstRunServerAddState extends State<_FirstRunServerAdd> {
  ServerDeepLink? _link;
  bool _busy = false;

  static ServerDeepLink? _withAddress(NormalizedDeepLink? held) =>
      switch (held) {
        final ServerDeepLink link when link.address != null => link,
        _ => null,
      };

  @override
  void initState() {
    super.initState();
    _link = _withAddress(widget.holder.peek);
    widget.holder.addListener(_takeUp);
  }

  @override
  void didUpdateWidget(_FirstRunServerAdd oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.holder, widget.holder)) return;
    oldWidget.holder.removeListener(_takeUp);
    widget.holder.addListener(_takeUp);
  }

  @override
  void dispose() {
    widget.holder.removeListener(_takeUp);
    super.dispose();
  }

  void _takeUp() {
    if (_busy || !mounted) return;
    final held = _withAddress(widget.holder.peek);
    if (held == null || held == _link) return;
    setState(() => _link = held);
  }

  void _onBusy(bool busy) {
    _busy = busy;
    if (!busy) _takeUp();
  }

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: ValueKey<ServerDeepLink?>(_link),
    child: widget.flow(_link, onBusy: _onBusy),
  );
}
