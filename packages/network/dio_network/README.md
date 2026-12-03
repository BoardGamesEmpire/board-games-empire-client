# dio_network

The shared Dio layer under the `network_interface` contracts: the
`DioFactory` seam, the redaction-safe log and clock-skew interceptors, and the
Dio-backed remote data sources and clients. Both the native stack
(`native_network`) and the browser stack (`web_network`) build on it, so it
carries no token custody and no `flutter_secure_storage`. Both platforms also
run this package's `RealtimeInstaller` (#473), so the session's socket is the
same on both.

Bearer-token custody, `AuthRepositoryImpl` and the per-server composition root
live in `native_network`.

## Contents

- **`auth/`** — the auth code both repositories share: the wire-error mapping
  (`mapAuthDioException`), the success and body checks, the email/password
  sign-in and sign-up requests, and the rate-limit and session-read rules.
  The native and web auth repositories each keep only their own grant
  handling. Also `MergedSessionRevalidation`, the `SessionRejectionSignal`
  that merges concurrent reports into one session re-read when the session
  is gone, and two when it stands (#484).
- **`network/`** — `DioFactory` and the interceptors (redaction-safe request
  logging, clock-skew sampling, and `SessionRejectionInterceptor`, which
  reports a data endpoint's 401 for #484), plus `redactUri` and
  `askSessionGuard`, the question the session gate (#587) and the streamed
  search (#666) share.
- **`feedback/`** — `FeedbackDioTransport`, the authenticated feedback sender.
- **`household/`** — `HouseholdRemoteDataSourceImpl` (see below).
- **`well_known/`** — `WellKnownClientImpl`. The one client that builds its
  own auth-free `Dio`, because the discovery endpoint is unauthenticated and
  is called before a server scope exists.

## HouseholdRemoteDataSourceImpl

Implements `HouseholdRemoteDataSource` (#39): `POST /api/households`, unwrapping
the `{ message, household }` envelope into a domain `Household`.

- Takes the **injected** per-server `Dio` — the base URL (path-prefix
  deployments included) and the BetterAuth session come from that stack, so
  the path is relative and the class adds no auth of its own.
- Maps response fields explicitly rather than via `Household.fromJson`,
  keeping the wire representation decoupled from the persistence
  representation; the client-only sync flags default to `false` on a
  server-confirmed row.
- Classifies every failure as `HouseholdRemoteTransientException`
  (retryable: connection errors, timeouts, 401/408/429, 5xx, status-less) or
  `HouseholdRemotePermanentException` (400/403 and other 4xx, plus a 2xx whose
  body carries no parseable household). Callers never see a raw
  `DioException`.

The feature-level flow that consumes this (optimistic write, queued sync op,
reconcile) is documented in `packages/features/household/README.md`.
