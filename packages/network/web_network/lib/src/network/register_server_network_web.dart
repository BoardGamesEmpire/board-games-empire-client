import 'dart:async';

import 'package:di/di.dart' show ServerSkewClockService;
import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart'
    show
        ClockSkewInterceptor,
        DioFactory,
        FeedbackDioTransport,
        MergedSessionRevalidation,
        NetworkLogInterceptor,
        RealtimeEndpoint,
        SessionRejectionInterceptor,
        sessionAuthBase;
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/services.dart'
    show ClockService, SessionRejectionSignal;
import 'package:models/domain.dart';
import 'package:observability/observability.dart' show FeedbackTransport;

import 'package:web_network/src/auth/provider_sign_in_bindings.dart';
import 'package:web_network/src/auth/session_channel.dart';
import 'package:web_network/src/auth/web_auth_repository_impl.dart';
import 'package:web_network/src/auth/web_session_monitor.dart';
import 'package:web_network/src/network/register_session_remotes.dart';
import 'package:web_network/src/network/session_gate_interceptors.dart';
import 'package:web_network/src/network/web_clock_skew_diagnostic_interceptor.dart';
import 'package:web_network/src/network/web_dio_factory.dart';

/// Registers the web network stack for the origin's server into [container].
///
/// Web has no MetaDB and no persisted `ServerConfig`: the browser can only
/// talk to the origin in the address bar, and [identity] is fetched from
/// that origin's well-known document at runtime — so this helper takes the
/// [ServerIdentity] directly.
///
/// The browser owns the session cookie, so there is no `TokenStorageService`
/// and no `TokenInterceptor`, and the [RealtimeEndpoint] carries no token
/// (#473). The base URL comes from [originProvider], which defaults to the
/// browser's current origin ([Uri.base] has no origin on the VM, which is also
/// why tests inject a fixed one).
///
/// The skew-corrected clock (#118) is registered here rather than in a
/// clock-specific installer, for the same reason as the native leg: the
/// estimator is fed by *this* Dio's responses, so it belongs beside the
/// transport that feeds it.
///
/// [sessionBindings] is the browser half of the session monitor (#432),
/// which `web_platform` supplies and this package cannot name. With it, a
/// [WebSessionMonitor] is registered as the [SessionIdentityGuard], beside
/// the repository it drives — the same reason the clock sits beside the Dio
/// that feeds it. The remote data sources registered here then send nothing,
/// and a user scope's `SessionRemotesInstaller` registers the ones that do
/// (#587). Without it, as in every VM suite and the storage-less bootstrap,
/// there is no guard, callers read every session as confirmed, and the remote
/// data sources here are the ones every session uses.
///
/// [providerSignIn] is the browser half of a provider sign-in (#583), which
/// `web_platform` captures in `main()` and this package cannot name either:
/// leaving the page for the provider, and what the page load the provider
/// sent the user back to brought with it. The repository takes it as it is.
/// Without it, as in every VM suite and the storage-less bootstrap, the
/// repository reports provider sign-in as unavailable.
///
/// Beside the repository, it registers the [SessionRejectionSignal] a 401
/// from any of the origin's data endpoints is reported to, and that the sync
/// drain and the search socket report to as well (#484).
///
/// Lifecycle: the container owns the shared [Dio] and closes it on dispose;
/// the repository only closes its own resources.
void registerServerNetworkWeb({
  required DependencyContainer container,
  required ServerIdentity identity,
  String Function() originProvider = WebDioFactory.currentOrigin,
  WebSessionBindings? sessionBindings,
  WebProviderSignInBindings? providerSignIn,
}) {
  const factory = WebDioFactory();
  container.registerSingleton<DioFactory>(factory);

  // #118: per-server skew-corrected clock, fed by the `Date` header on this
  // origin's responses. Registered under the read interface only — the feed
  // surface (`ClockSkewRecorder`) goes straight to the interceptor below, so
  // consumers cannot reach the ingestion API (ISP, as on native).
  //
  // Same-origin is what makes this readable at all: `originProvider` is the
  // browser's own address bar, and `Date` is hidden from JavaScript only on
  // *cross-origin* responses that omit `Access-Control-Expose-Headers: Date`
  // (a backend change needed only if a cross-origin deployment ever appears).
  // Where the header is unreadable the estimate stays `null` and `nowUtc()`
  // returns the raw local clock — the supported degraded state, not an error.
  final clock = ServerSkewClockService();
  container.registerSingleton<ClockService>(
    clock,
    dispose: (_) => clock.dispose(),
  );

  // #484: assigned once the repository it re-reads the session through
  // exists, below, before this function returns. Nothing can read it sooner:
  // this function is synchronous, and Dio runs every interceptor in a later
  // event, never inside the call that starts a request.
  late final SessionRejectionSignal sessionRejection;

  final origin = originProvider();
  final dio = factory.buildForServer(
    baseUrl: origin,
    interceptors: [
      // #282: permanent network observability, first of the four installed
      // here so it observes every outgoing request and its resolution — the
      // same placement and the same rationale as native's. (Dio still seeds
      // its own `ImplyContentTypeInterceptor` ahead of all of them, on both
      // platforms.) Redaction-safe — method, resolved URI, and status or
      // error type only — and self-gating to non-release builds for the
      // request trace, so nothing web-specific is needed. Web had none of
      // this: until now the browser stack kept no record of any request it
      // made.
      NetworkLogInterceptor(),
      // #484: reports a 401 from any endpoint outside the auth API, so the
      // session is re-read. After the log, which stays first, and ahead of
      // the clock-skew interceptors, as on native. Dio runs response
      // interceptors in the same order, not reversed, and none of these
      // changes a response, so it sees the status the server sent. The auth
      // base is built as native's is, by `sessionAuthBase`.
      SessionRejectionInterceptor(
        authBase: sessionAuthBase(origin, identity.authBasePath),
        onRejected: () => unawaited(sessionRejection.report()),
      ),
      // #118: every response through this Dio is a free calibration sample,
      // so no dedicated calibration request is ever needed. Native installs
      // this last, behind `TokenInterceptor`, so its send stamp excludes the
      // async token-storage read; on web there is nothing async to sit behind
      // — the browser attaches the cookie itself, and both interceptors
      // above pass a request on synchronously — so the stamp is still taken
      // immediately before dispatch. A user scope's copy of this Dio waits on
      // the session guard (#587), ahead of this stamp and again behind the
      // receive stamp, so neither wait is in a sample.
      ClockSkewInterceptor(recorder: clock),
      // #281: reports once if this origin's responses carry no readable
      // `Date`, which on web means a misconfiguration rather than the benign
      // absence it is on native. It observes only — the shared feeder above
      // stays silent, and the condition is invisible to the registered clock,
      // which never hears about a response it took no sample from.
      WebClockSkewDiagnosticInterceptor(),
    ],
  );
  container
    ..registerSingleton<Dio>(dio, dispose: (_) => dio.close())
    // #473: where the session's socket connects: this origin, as for the Dio.
    // The user scope's RealtimeInstaller builds the session's connection from
    // it. No token: the browser sends the session cookie with the socket's
    // upgrade request, as it does with every request to the origin.
    ..registerSingleton<RealtimeEndpoint>(
      RealtimeEndpoint(server: Uri.parse(origin)),
    );

  final authRepository = WebAuthRepositoryImpl(
    identity: identity,
    dio: dio,
    providerSignIn: providerSignIn,
  );
  // #484: what the interceptor above reports to. Concurrent reports of a
  // session that is gone share one `getSession()`, whose definitive "no
  // session" ends the session through the repository's own path.
  sessionRejection = MergedSessionRevalidation(authRepository.getSession);
  container
    // Disposable, so the container closes it with the scope.
    ..registerSingleton<AuthRepository>(authRepository)
    // #484: the same signal for the user scope's sync drain and search
    // socket, so one refused session costs one session read however many
    // places saw it. Holds nothing to dispose.
    ..registerSingleton<SessionRejectionSignal>(sessionRejection);

  // #432: keeps this tab's session in step with the cookie the other tabs
  // share. Built now rather than on first use: a tab on the sign-in screen
  // has no user scope to resolve it, and it still has to hear another tab
  // sign in — and its own sign-in has to reach the others, which nothing
  // would carry if the monitor were not yet listening. The name carries the
  // server, so a tab hears only the tabs of its own.
  if (sessionBindings != null) {
    final monitor = WebSessionMonitor(
      repository: authRepository,
      channel: sessionBindings.openChannel('bge.session.${identity.serverId}'),
      attention: sessionBindings.attention(),
    );
    // Disposable, so the container closes it with the scope.
    container.registerSingleton<SessionIdentityGuard>(monitor);
  }

  // #97: the per-server feedback transport, sharing this origin's Dio —
  // the browser attaches the httpOnly session cookie the feedback
  // endpoint requires, so `FeedbackDioTransport` needs nothing
  // web-specific. Same installer-placement rationale as the native leg.
  container.registerSingleton<FeedbackTransport>(FeedbackDioTransport(dio));

  // #587: each user session registers its own remotes over these, so these
  // are only ever reached with no session live, and where there is a guard to
  // say whose session it is, they send nothing. Without one, sessions read
  // through these, as native's do. The copy is never closed: it shares this
  // Dio's adapter.
  final remotesDio = sessionBindings == null ? dio : dio.clone();
  if (sessionBindings != null) {
    remotesDio.interceptors.insert(0, NoSessionGate());
  }
  registerSessionRemotes(container, remotesDio);
}
