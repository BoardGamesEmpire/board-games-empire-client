# web_network

The browser network stack for Board Games Empire (#96).

Implements the `network_interface` contracts for the web, where two
constraints change the shape of everything: the app can only talk to the
origin in the address bar, and the BetterAuth session lives in an httpOnly
cookie the browser owns and Dart can never read. There is therefore no token
storage, no token interceptor, no meta database, no persisted `ServerConfig`,
and no orchestrator.

Depends on `dio_network` for the platform-neutral `DioFactory` seam and the
pieces that are genuinely shared — `WellKnownClientImpl`,
`FeedbackDioTransport`, the remote data sources' implementations, and three of
the four interceptors below. The native token plumbing lives in
`native_network`, which the browser build does not depend on.

## Responsibilities

- **`bootstrapWebServerScope`** — the web composition root's single entry
  point. Resolves the origin, fetches its `/.well-known/bge-identity` through
  the `WellKnownClient` seam, builds an isolated per-server
  `DependencyContainer`, and returns the scope holding it.
- **`registerServerNetworkWeb`** — populates that container with the
  `DioFactory`, the skew-corrected `ClockService` (#118), the shared `Dio`,
  the `AuthRepository`, the `FeedbackTransport` (#97) and the remote data
  sources, all through `registerSessionRemotes`. Given the browser's session
  bindings it also registers the `WebSessionMonitor` below. Takes a
  `ServerIdentity` directly rather than a `ServerConfig`, since the web has
  nothing persisted to read one from.

  Interceptor order (see the function for the reasoning):
  `NetworkLogInterceptor` (#282) → `SessionRejectionInterceptor` (#484) →
  `ClockSkewInterceptor` (#118) → `WebClockSkewDiagnosticInterceptor` (#281).
  Native's `TokenInterceptor` has no counterpart here. The last of the four is
  internal to this function and is not exported: it reports once, per scope,
  that this origin's responses carry no readable `Date` header — which on web
  means a misconfiguration rather than the benign absence it is on native, and
  which the registered clock cannot see, because a response it takes no sample
  from never reaches it.
- **`WebDioFactory`** — enables `withCredentials` so the browser sends the
  session cookie, and passes no token interceptor. The base URL comes from
  the address bar via `Uri.base.origin`, not from `ServerConfig.serverUrl`.
- **`WebAuthRepositoryImpl`** — cookie-only auth. `getCachedSession` returns
  the in-memory session alone, because an httpOnly cookie is opaque to Dart
  and nothing else is persisted (#284). `endSessionHere()` (#541) ends the
  session in this tab only: the sign-out latch goes up, with no revocation
  and no broadcast. The shell uses it when a session fails to start, so one
  tab's failure doesn't sign the others out. A sign-in newer than that
  session is read rather than latched over.
- **`WebSessionMonitor`** (#432) — the `SessionIdentityGuard`, which says
  whose session it is when asked. It keeps each tab in step with the cookie
  every tab of the origin shares. It re-reads the session when the page
  regains attention, and on what other tabs say over a `SessionChannel`:
  - `signedIn`, from a sign-in: the tab reads the cookie.
  - `signedOut`, from a sign-out: the tab ends its session and latches. Sent
    again when a revocation succeeds after a newer grant.
  - `cookieCleared` (#552), after every successful revocation: the tab reads
    the cookie, unless it is latched already, when the read would only be
    refused. It never latches, so it is right however late it arrives.

  Each of these that asks for a read while the repository has a session read
  of its own out is owed it, and paid once those reads settle, failed or not
  (#552). A return to the page during the startup check asks for none.
- **`SessionRemotesInstaller`** — a user-scope installer that registers the
  remote data sources again in the session, over a copy of the server's `Dio`
  that asks the guard before each request and again before its answer is
  handed over (#587). Both halves are bound to the scope's user, so a screen
  left over from the previous user is refused though the new one is confirmed.
  A refusal is a `DioException` with no response that is not a timeout, which
  every remote reads as a failure a later try may survive. Without a guard it
  registers nothing. Where there is one, the remotes of the server scope
  beneath send nothing: no session is live when one of those is resolved.
- **`WebActiveServerScope`** — a constant single-value `ActiveServerScope`:
  `active` is always non-null and `watchActive` replays that one value and
  never emits again. Deliberately not a degenerate orchestrator, and
  deliberately with no path that emits `null`.

## What the session gate leaves open

`WebSessionMonitor`'s class doc lists the windows in which a moved cookie
passes. Beside them:

- **A write whose answer is dropped** reads as failed, though the server may
  have saved it. While whose session it is can't be asked, the answer is asked
  about twice more, over eleven seconds, before it is dropped.
- **Feedback** goes over the server's own `Dio` and is not asked about
  (#1176).

## Invariants

- The container owns the shared `Dio` and closes it on dispose. Clients
  registered into it must not close a `Dio` they share. A session's copy of it
  shares its adapter, and is never closed.
- The auth repository keeps the server's own `Dio`. The guard reads the
  session through it, so behind the gate that read would wait on itself.
- `Uri.base` has no origin on the Dart VM, so every origin-resolving entry
  point takes an injectable `originProvider` that defaults to the browser's
  — which is also how the tests run off-browser.

## Entry point

Consumed by `web_platform`'s `WebPlatformBootstrap`, not by apps directly.

Part of the Board Games Empire client monorepo; not published to pub.dev.
