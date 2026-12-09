import 'package:auth/l10n/auth_localizations.dart';
import 'package:auth/src/bloc/auth_bloc.dart';
import 'package:auth/src/bloc/auth_bloc_state.dart';
import 'package:auth/src/bloc/auth_event.dart';
import 'package:auth/src/rate_limited_message.dart';
import 'package:auth/src/widgets/login_form.dart';
import 'package:auth/src/widgets/manage_servers_button.dart';
import 'package:auth/src/widgets/oidc_strategy_button.dart';
import 'package:auth/src/widgets/register_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:interfaces/repositories.dart'
    show
        ProviderSignInAddressMismatch,
        ProviderSignInAvailability,
        ProviderSignInAvailable,
        ProviderSignInFailureReason,
        ProviderSignInUnsupportedDevice;
import 'package:models/domain.dart' hide ConnectionState;
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Top-level authentication screen.
///
/// Strategy-aware: renders exactly the forms and buttons that the server
/// advertises via [identity]. If the server disables registration,
/// the registration form and toggle link are suppressed, and the same goes
/// once the server refuses a registration while the screen is up (#443).
///
/// Accessibility:
/// - Operation failures surface in a banner directly above the submit that
///   produced them, through the form's [BgeFormActions] (#211). It announces
///   itself on appearance. The screen stays put through a failure, so the
///   message belongs on it rather than in a SnackBar (#191).
/// - A provider sign-in's failure has its own banner, directly above the
///   provider buttons, so a server that offers only providers still has a
///   surface for it, and the email form never shows it (#583).
/// - A session that ended because this tab couldn't start it says so in the
///   form's banner, or in the provider one where there is no form (#541).
/// - While a provider sign-in is open in the browser, the provider buttons
///   stay focusable and ignore presses, so a screen-reader user coming back
///   lands on the button they pressed (#583). Where this device or this
///   server can't offer provider sign-in, they are disabled, and say why.
/// - Focus is managed between sign-in/register mode switches
/// - Server name displayed so screen readers can identify which server
///   the user is authenticating against
/// - The unsent-changes notice (#142) sits above the forms in reading order
///   and announces itself once when it appears, without taking focus.
/// - Where a list of servers can be opened, a link to it ends the page
///   (#134), after every way in.
///
/// i18n (#37): all copy comes from [AuthLocalizations]; the bloc emits
/// semantic failure kinds ([AuthOperationFailure]) which
/// `_localizedFailure` maps to localized messages here — never in the
/// bloc.
///
/// Callers are responsible for navigating away when the bloc emits
/// [AuthAuthenticated] — typically via a [BlocListener] in the router.
class AuthScreen extends StatefulWidget {
  const AuthScreen({
    required this.identity,
    required this.serverDisplayName,
    super.key,
    this.unsentChangesCount,
    this.splash,
    this.onManageServers,
  });

  /// Key on the operation-failure banner, for tests.
  static const Key failureBannerKey = Key('auth_failure_banner');

  /// Key on the provider section's failure banner, for tests (#583).
  static const Key providerFailureBannerKey = Key(
    'auth_provider_failure_banner',
  );

  /// Key on the unsent-changes notice, for tests.
  static const Key unsentChangesNoticeKey = Key('auth_unsent_changes_notice');

  /// The server identity for this auth context. Drives which strategies
  /// are shown and which endpoints are used.
  final ServerIdentity identity;

  /// Human-readable server name shown above the form for context.
  final String serverDisplayName;

  /// How many changes made on this device haven't reached the server, for a
  /// session that ended without the user signing out (#142). Read once when
  /// the screen appears; above zero, a notice says so above the forms.
  ///
  /// Null where nothing can count them: compositions without the per-server
  /// count. Native and web both register one. The screen never learns whose
  /// changes they are.
  final Future<int> Function()? unsentChangesCount;

  /// Shown in place of the page while [unsentChangesCount] is read, so the
  /// notice arrives with the forms rather than pushing them down after they
  /// have painted (#142). Blank where none is given.
  ///
  /// `AuthGate` passes its own splash, so a cold start reads as one
  /// continuous splash. The caller bounds the read; this screen waits for
  /// it.
  final Widget? splash;

  /// Opens the device's list of servers (#134). Given, the page ends with a
  /// **Manage servers** link to it, so someone on the sign-in screen of a
  /// wrong server has a way off it. Null where there is no such list: the
  /// web, which has one server.
  final VoidCallback? onManageServers;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  /// Whether the user is in sign-in or register mode.
  /// Only relevant while registration is offered: when
  /// [EmailAndPasswordStrategy.signUpDisabled] is false and
  /// [_registrationClosed] is not set.
  bool _isSignIn = true;

  /// Whether the server has refused a registration on this screen.
  ///
  /// Discovery was read before the form was shown, and a server can close
  /// registration after that (#443). Once it refuses, the register form
  /// stays up to show the refusal, and its submit still works: another try
  /// gets the same refusal. Once the user switches to sign-in, the screen
  /// no longer offers registration. Set once and never cleared, so it lasts
  /// only as long as the screen. A newly built one reads the cached identity
  /// again and offers registration until #87 refreshes it.
  bool _registrationClosed = false;

  /// Whether provider sign-in can run here (#583). It follows from the device
  /// and the server's discovery, so it is read when the screen appears and
  /// again whenever the gate rebuilds it, which it does for a new
  /// [AuthScreen.identity] as well as on every auth state. The provider
  /// buttons come from the identity as it is now, so their availability has
  /// to as well.
  late ProviderSignInAvailability _providerAvailability;

  /// How many provider sign-ins this screen has started. The provider banner
  /// is keyed by it, so each attempt's failure is a banner of its own (#583).
  ///
  /// An attempt can fail before the next frame: web offline, or a platform
  /// channel that fails at once. The clear and the attempt's progress then
  /// never reach the screen, and a repeat of the same failure would rebuild
  /// the old banner with the same copy. It would be neither announced nor
  /// revealed, and the press would seem to have done nothing.
  int _providerAttempt = 0;

  /// Read when the screen appears rather than in build: the page rebuilds on
  /// every failure, and the count only changes when a session starts. That
  /// normally takes the user off this screen, and the one that comes back
  /// reads afresh. A session that starts and ends before the next frame
  /// never shows the gate's splash, so this screen stays up and reads again
  /// itself (#142).
  Future<int>? _unsentChangesCount;

  @override
  void initState() {
    super.initState();
    _readProviderAvailability();
    _readUnsentChangesCount();
  }

  @override
  void didUpdateWidget(AuthScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _readProviderAvailability();
  }

  void _readProviderAvailability() {
    _providerAvailability = context.read<AuthBloc>().providerSignInAvailability;
  }

  // A block body: as an arrow, it would hand setState the future.
  void _readUnsentChangesCount() {
    _unsentChangesCount = widget.unsentChangesCount?.call();
  }

  @override
  Widget build(BuildContext context) {
    return MultiBlocListener(
      listeners: [
        BlocListener<AuthBloc, AuthBlocState>(
          listenWhen: (previous, current) =>
              previous is AuthAuthenticated && current is! AuthAuthenticated,
          listener: (_, _) => setState(_readUnsentChangesCount),
        ),
        BlocListener<AuthBloc, AuthBlocState>(
          listenWhen: (_, current) =>
              current is AuthFailureRegistrationDisabled,
          listener: (_, _) => setState(() => _registrationClosed = true),
        ),
      ],
      child: _buildCounted(context),
    );
  }

  Widget _buildCounted(BuildContext context) {
    final count = _unsentChangesCount;
    if (count == null) return _buildPage(context, unsentChanges: 0);
    return FutureBuilder<int>(
      future: count,
      builder: (context, snapshot) =>
          snapshot.connectionState == ConnectionState.done
          // A count that can't be read shows no notice rather than an error:
          // the user came here to sign in, and the shell logs the failure.
          ? _buildPage(context, unsentChanges: snapshot.data ?? 0)
          : widget.splash ?? const SizedBox.shrink(),
    );
  }

  Widget _buildPage(BuildContext context, {required int unsentChanges}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    // Scoped to the failure surface: the OIDC section and both forms hold
    // their own narrower builders, and an unscoped rebuild here would make
    // those pointless by rebuilding the whole page on every tick. An email
    // failure is rendered by the form, above its submit; this screen owns the
    // copy, the title and the key, and hands them down. A provider failure is
    // the provider section's, which its own builder rebuilds for (#583).
    return BlocBuilder<AuthBloc, AuthBlocState>(
      buildWhen: (previous, current) =>
          previous is AuthOperationFailure || current is AuthOperationFailure,
      builder: (context, state) => BgePage(
        centerVertically: true,
        // Wider vertical breathing room than the default: this is the first
        // screen after server-add and carries no app bar, so the form would
        // otherwise sit hard against the status bar.
        padding: EdgeInsets.symmetric(
          horizontal: BgeTokens.of(context).spaceLg,
          vertical: BgeTokens.of(context).spaceXl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(context, colorScheme),
            const BgeGap.xl(),
            if (unsentChanges > 0) ...[
              _buildUnsentChangesNotice(context, unsentChanges),
              const BgeGap.lg(),
            ],
            if (widget.identity.hasEmailAndPassword)
              _buildEmailPasswordSection(context, state),
            if (widget.identity.hasEmailAndPassword &&
                widget.identity.hasOidc) ...[
              const BgeGap.lg(),
              _buildDivider(context),
              const BgeGap.lg(),
            ],
            if (widget.identity.hasOidc) _buildOidcSection(context),
            if (!widget.identity.hasEmailAndPassword &&
                !widget.identity.hasOidc) ...[
              // A web page back from a provider the server has since dropped,
              // on a server with nothing else left, still says why (#583). So
              // does a session that couldn't start, which a reload may still
              // start (#541).
              if (state case final AuthOperationFailure failure
                  when _isProviderSectionFailure(failure))
                ..._buildProviderFailure(context, failure),
              _buildNoStrategiesMessage(context),
            ],
            // Last on the page, and so last in the focus order: it leaves
            // the server, so every way in comes first. Enabled while a
            // sign-in runs or has failed: that may be how someone finds out
            // this is the wrong server (#134).
            if (widget.onManageServers case final onManageServers?) ...[
              const BgeGap.lg(),
              ManageServersButton(onPressed: onManageServers),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, ColorScheme colorScheme) {
    final l10n = AuthLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Server attribution — important when user manages multiple servers
        Semantics(
          label: '${l10n.authServerLabel}: ${widget.serverDisplayName}',
          // The label carries the name; the visible text would repeat it (#50).
          excludeSemantics: true,
          child: Row(
            children: [
              Icon(
                Icons.dns_outlined,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
              const BgeGap.xs(axis: Axis.horizontal),
              Flexible(
                child: Text(
                  widget.serverDisplayName,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colorScheme.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const BgeGap.sm(),
        // A live region rather than a `SemanticsService` announcement: this
        // heading IS the thing that changes when the user switches modes, so
        // the change announces itself. Android deprecated announcement events
        // because they clear TalkBack's speech queue mid-utterance — the
        // style guide's standing rule, which the old `_switchMode` call
        // predated.
        //
        // The screen has no app bar, so its title is the level 1 heading
        // (#1101); the live region and the heading stay one node.
        Semantics(
          liveRegion: true,
          child: BgeHeading(
            _isSignIn ? l10n.authSignInTitle : l10n.authRegisterTitle,
            headingLevel: 1,
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  /// The #142 notice. Says how many changes are waiting and that signing in
  /// with the same account sends them; never whose they are, nor that
  /// anything failed or was lost.
  ///
  /// [BgeBannerTone.warning]: it needs the user's attention, and nothing has
  /// failed.
  Widget _buildUnsentChangesNotice(BuildContext context, int waiting) =>
      BgeInlineBanner(
        key: AuthScreen.unsentChangesNoticeKey,
        tone: BgeBannerTone.warning,
        // Furniture for as long as the screen stays up, already near its
        // top: announced on arrival, but not an outcome to scroll to.
        reveal: false,
        message: AuthLocalizations.of(context).authUnsentChangesNotice(waiting),
      );

  Widget _buildEmailPasswordSection(BuildContext context, AuthBlocState state) {
    final strategy = widget.identity.emailAndPasswordStrategy!;
    final canRegister = !strategy.signUpDisabled && !_registrationClosed;
    final l10n = AuthLocalizations.of(context);

    // Apart from a provider sign-in's, and a session's that couldn't start,
    // every operation failure answers sign-in or register, so the form that
    // is showing is the one whose submit it answers. A provider sign-in's
    // failure is the provider section's: exactly one surface shows a given
    // failure (#583). Where the server lists no providers there is no such
    // section, so the form shows it. A web page that comes back with a
    // refusal from a provider the server has since dropped still says why. A
    // session that couldn't start answers no submit, and is a failed sign-in
    // whichever form is up (#541).
    BgeFormFailure? failureTitled(String title) => switch (state) {
      AuthFailureProviderSignIn() when widget.identity.hasOidc => null,
      final AuthOperationFailure kind => BgeFormFailure(
        key: AuthScreen.failureBannerKey,
        // Titled because some of the messages give only a cause: "Could not
        // reach the server" never says that signing in failed (#211).
        title: kind is AuthFailureSessionNotStarted
            ? l10n.authSignInErrorTitle
            : title,
        message: _localizedFailure(l10n, kind),
      ),
      _ => null,
    };

    if (_isSignIn) {
      return LoginForm(
        failure: failureTitled(l10n.authSignInErrorTitle),
        onSwitchToRegister: canRegister
            ? () => _switchMode(signIn: false)
            : null,
      );
    } else {
      return RegisterForm(
        failure: failureTitled(l10n.authRegisterErrorTitle),
        onSwitchToSignIn: () => _switchMode(signIn: true),
      );
    }
  }

  /// The provider buttons, with a provider sign-in's failure above them and,
  /// where the server's address doesn't match, a note below (#583). Where
  /// there is no email form to say that a session couldn't start, it is said
  /// here too (#541).
  Widget _buildOidcSection(BuildContext context) {
    final availability = _providerAvailability;
    final available = availability is ProviderSignInAvailable;
    final unavailableOnDevice = availability is ProviderSignInUnsupportedDevice;

    // What this section shows: which sign-in is open, a provider failure, and
    // a session that couldn't start. Every other change leaves it as it was.
    // The last counts where the form shows it too, so this section has the
    // state by the time a new identity leaves it the only surface.
    bool shows(AuthBlocState state) =>
        state is AuthLoading ||
        state is AuthFailureProviderSignIn ||
        state is AuthFailureSessionNotStarted;

    return BlocBuilder<AuthBloc, AuthBlocState>(
      buildWhen: (previous, current) => shows(previous) || shows(current),
      builder: (context, state) {
        final l10n = AuthLocalizations.of(context);
        // While a provider's sign-in is open, its button is busy and the
        // others are inert with it. None drops the focus of a user on it, so
        // one back from the browser lands where they were.
        final openProvider = state is AuthLoading ? state.providerId : null;
        // An email sign-in or a sign-out is in flight. The buttons are
        // unavailable for a press that isn't theirs, so they have no focus
        // to keep, and are disabled (STYLE_GUIDE §5).
        final otherInFlight = state is AuthLoading && openProvider == null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (state case final AuthOperationFailure failure
                when _isProviderSectionFailure(failure))
              ..._buildProviderFailure(context, failure),
            for (final oidcStrategy in widget.identity.oidcStrategies) ...[
              OidcStrategyButton(
                // Keyed, so a banner arriving above keeps each button, and
                // the focus on it.
                key: ValueKey(oidcStrategy.providerId),
                strategy: oidcStrategy,
                busy: openProvider == oidcStrategy.providerId,
                inert: openProvider != null,
                unavailableOnDevice: unavailableOnDevice,
                onPressed: available && !otherInFlight
                    ? () => _signInWithProvider(oidcStrategy)
                    : null,
              ),
              const BgeGap.sm(),
            ],
            // Built only in this state: a note always in the tree would
            // leave its gap everywhere else.
            if (availability case ProviderSignInAddressMismatch(
              :final configuredAddress,
            ))
              Semantics(
                container: true,
                child: Text(
                  // A URL, inserted as the server reports it.
                  l10n.authProviderAddressMismatch(configuredAddress),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// Whether the provider section shows [failure]: a provider sign-in's
  /// (#583), or, where there is no email form to show it, a session that
  /// couldn't start (#541).
  bool _isProviderSectionFailure(AuthOperationFailure failure) =>
      switch (failure) {
        AuthFailureProviderSignIn() => true,
        AuthFailureSessionNotStarted() => !widget.identity.hasEmailAndPassword,
        _ => false,
      };

  /// The provider section's failure, and the gap below it (#583).
  List<Widget> _buildProviderFailure(
    BuildContext context,
    AuthOperationFailure failure,
  ) {
    final l10n = AuthLocalizations.of(context);
    return [
      // A new banner for each attempt, so a repeated failure is announced and
      // revealed again. See [_providerAttempt].
      KeyedSubtree(
        key: ValueKey(_providerAttempt),
        child: BgeInlineBanner(
          key: AuthScreen.providerFailureBannerKey,
          tone: BgeBannerTone.error,
          // Titled because some of the messages give only a cause: "Could not
          // reach the server" never says that signing in failed (#211).
          title: l10n.authSignInErrorTitle,
          message: _localizedFailure(l10n, failure),
        ),
      ),
      // The gap `BgeFormActions` puts between a banner and its submit.
      const BgeGap.md(),
    ];
  }

  Widget _buildDivider(BuildContext context) {
    return Row(
      children: [
        const Expanded(child: Divider()),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: BgeTokens.of(context).spaceMd,
          ),
          child: Text(
            AuthLocalizations.of(context).authOrDivider,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const Expanded(child: Divider()),
      ],
    );
  }

  Widget _buildNoStrategiesMessage(BuildContext context) {
    return BgeEmptyState(
      title: AuthLocalizations.of(context).authNoStrategiesMessage,
    );
  }

  /// The single place the sealed failure kinds become user-facing copy.
  /// Exhaustive: a new kind fails compilation here until it gets a
  /// localized message.
  String _localizedFailure(
    AuthLocalizations l10n,
    AuthOperationFailure f,
  ) => switch (f) {
    AuthFailureInvalidCredentials() => l10n.authErrorInvalidCredentials,
    AuthFailureEmailAlreadyExists() => l10n.authErrorEmailExists,
    AuthFailureRegistrationDisabled() => l10n.authRegistrationDisabled,
    AuthFailureNetwork() => l10n.authErrorNetwork,
    AuthFailureLocalDecode() => l10n.authErrorLocalDecode,
    AuthFailureSessionNotGranted() => l10n.authErrorSessionNotGranted,
    AuthFailureDeviceStorage() => l10n.authErrorDeviceStorage,
    AuthFailureTwoFactorRequired() => l10n.authErrorTwoFactorRequired,
    AuthFailureEmailNotVerified() => l10n.authErrorEmailNotVerified,
    AuthFailureSessionNotStarted() => l10n.authErrorSessionNotStarted,
    AuthFailureServer() => l10n.authErrorServer,
    AuthFailureRateLimited(:final retryAfter) => rateLimitedMessage(
      l10n,
      retryAfter,
    ),
    AuthFailureProviderSignIn(:final reason, :final retryAfter) =>
      switch (reason) {
        ProviderSignInFailureReason.registrationDisabled =>
          l10n.authProviderErrorRegistrationDisabled,
        ProviderSignInFailureReason.emailUnverified =>
          l10n.authProviderErrorEmailUnverified,
        // The server's linking policy (#791) decides whether the copy says
        // an unconfirmed email is why it wasn't linked automatically. A
        // saved identity without the policy reads as unknown, which gets
        // signedIn's copy.
        ProviderSignInFailureReason.accountNotLinked =>
          switch (widget.identity.providerLinkingPolicy) {
            ProviderLinkingPolicy.automaticWhenVerified =>
              l10n.authProviderErrorAccountNotLinkedAutomatic,
            ProviderLinkingPolicy.signedIn || ProviderLinkingPolicy.unknown =>
              l10n.authProviderErrorAccountNotLinked,
          },
        ProviderSignInFailureReason.accessDenied =>
          l10n.authProviderErrorAccessDenied,
        ProviderSignInFailureReason.providerUnavailable =>
          l10n.authProviderErrorUnavailable,
        ProviderSignInFailureReason.startAgain =>
          l10n.authProviderErrorStartAgain,
        ProviderSignInFailureReason.rateLimited => rateLimitedMessage(
          l10n,
          retryAfter,
        ),
        ProviderSignInFailureReason.network => l10n.authErrorNetwork,
        ProviderSignInFailureReason.deviceStorage =>
          l10n.authProviderErrorDeviceStorage,
        ProviderSignInFailureReason.generic => l10n.authProviderErrorGeneric,
      },
  };

  void _switchMode({required bool signIn}) {
    // Retire any failure first: it describes a submission to the form the
    // user is leaving, so carrying it over would pin a credentials
    // complaint above the registration form. The banner is bound to bloc
    // state and does not fade the way the SnackBar it replaced did (#191).
    //
    // The clear lands before the next frame, which is what keeps the
    // incoming form from mounting with the outgoing form's failure — each
    // form holds its own banner, so a stale one would render under the
    // wrong title and announce itself as new. The screen suite pins this
    // against a real bloc.
    context.read<AuthBloc>().add(const AuthFailureCleared());
    // The heading is a live region, so changing it announces the new mode.
    setState(() => _isSignIn = signIn);
  }

  void _signInWithProvider(OidcStrategy strategy) {
    setState(() => _providerAttempt++);
    final bloc = context.read<AuthBloc>();
    // Retire a standing failure first, the provider banner's or the form's:
    // it answers an attempt the user is starting over (#583). The banner is
    // bound to bloc state and does not fade on its own (#191).
    if (bloc.state is AuthOperationFailure) {
      bloc.add(const AuthFailureCleared());
    }
    bloc.add(AuthProviderSignInRequested(strategy));
  }
}
