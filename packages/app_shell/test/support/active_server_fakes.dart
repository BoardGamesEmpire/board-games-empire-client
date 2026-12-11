import 'dart:async';

import 'package:bge_test_support/domain.dart';
import 'package:di/di.dart';
import 'package:events/events.dart';
import 'package:friends/friends.dart' show FriendshipStore;
import 'package:game_catalog/game_catalog.dart' show DataGatewaySearchGrant;
import 'package:game_collection/game_collection.dart';
import 'package:household/household.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart';
import 'package:network_interface/network_interface.dart';
import 'package:sync_queue/sync_queue.dart' show SyncQueueDrain;

/// Shared fakes for shell widget tests that need a *faithful* post-auth
/// state — one where the bootstrap cubit reports `AppBootstrapReady` AND
/// exposes an active-server scope. That pairing is an invariant of the real
/// cubit (the bootstrap attempt sets the scope before it can emit
/// `NeedsAuth`, and `onAuthenticated` — the only path to `Ready` — fires
/// only from `NeedsAuth`), so a test that drives `Ready` without a scope is
/// exercising a state the app can't actually be in.

/// A fake per-server [AuthRepository] with scriptable session state, backing
/// the auth bloc the shell provisions from the active-server scope.
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({
    AuthResponse? initialSession,
    this.sessionCheckError,
    this._restorableSession,
  }) : _session = initialSession;

  AuthResponse? _session;

  /// When non-null, [getSession] throws it instead of answering — models
  /// an unreachable server so the shell's #98 offline-restore path can be
  /// driven. Clear it to model connectivity returning.
  Exception? sessionCheckError;

  /// When non-null, [restoreCachedSession] adopts it as an
  /// unverified-offline session, mirroring the production contract
  /// (adoption is the point — see the interface docs). Null models a
  /// device with nothing restorable.
  final AuthResponse? _restorableSession;

  AuthState _currentState = const AuthStateUnknown();
  final _controller = StreamController<AuthState>.broadcast();

  @override
  AuthState get currentAuthState => _currentState;

  @override
  Future<AuthResponse?> getSession() async {
    final error = sessionCheckError;
    if (error != null) throw error;
    return _session;
  }

  @override
  Future<void> signOut() async {
    _session = null;
    _setState(const AuthStateUnauthenticated());
  }

  /// How far [endSessionHere] answers that it ended the session (#541).
  SessionEndScope endScope = SessionEndScope.everywhere;

  @override
  Future<SessionEndScope> endSessionHere() async {
    _session = null;
    _setState(const AuthStateUnauthenticated());
    return endScope;
  }

  @override
  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    _session = testAuthResponse();
    _setState(AuthStateAuthenticated(session: _session!));
    return _session!;
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String username,
    String? firstName,
    String? lastName,
  }) async {
    _session = testAuthResponse();
    _setState(AuthStateAuthenticated(session: _session!));
    return _session!;
  }

  @override
  Future<AuthResponse?> getCachedSession() async => _session;

  @override
  Future<ProviderSignInOutcome> signInWithProvider(OidcStrategy strategy) =>
      throw UnimplementedError();

  @override
  ProviderSignInAvailability get providerSignInAvailability =>
      const ProviderSignInUnsupportedDevice();

  @override
  AuthProviderSignInException? takeProviderSignInReturn() => null;

  /// The password row alone, as an account made with an email and a
  /// password has (#582).
  @override
  Future<List<SignInMethod>> listSignInMethods() async => const [
    SignInMethod(
      id: 'row-password',
      providerId: SignInMethod.passwordProviderId,
    ),
  ];

  @override
  bool get providerLinkSupported => false;

  @override
  Future<void> linkProvider(
    OidcStrategy strategy, {
    required String returnPath,
  }) => throw UnimplementedError();

  @override
  Future<void> unlinkSignInMethod(String id) => throw UnimplementedError();

  @override
  ProviderLinkReturn? takeProviderLinkReturn() => null;

  @override
  Future<AuthResponse?> restoreCachedSession() async {
    final restorable = _restorableSession;
    if (restorable == null) return null;
    _session = restorable;
    _setState(
      AuthStateAuthenticated(
        session: restorable,
        verification: SessionVerification.unverifiedOffline,
      ),
    );
    return restorable;
  }

  /// Test seam: drive a repository-level auth transition through the
  /// stream the shell mirrors (e.g. a successful revalidation confirming
  /// an unverified session).
  void emitAuthState(AuthState next) => _setState(next);

  // Seed the current state, then pipe subsequent transitions from
  // [_controller] — a detached `Stream.value(...)` would mask
  // bloc↔repository mirroring regressions (PR #103 review).
  @override
  Stream<AuthState> watchAuthState() {
    return replayThenForward(
      current: () => _currentState,
      updates: () => _controller.stream,
    );
  }

  void _setState(AuthState next) {
    _currentState = next;
    if (!_controller.isClosed) _controller.add(next);
  }
}

/// Counts the sign-outs the shell drives through the repository, and the
/// sessions it ends here (#541).
class SignOutCountingAuthRepository extends FakeAuthRepository {
  SignOutCountingAuthRepository({super.initialSession});

  int signOutCalls = 0;
  int endSessionHereCalls = 0;

  @override
  Future<SessionEndScope> endSessionHere() {
    endSessionHereCalls++;
    return super.endSessionHere();
  }

  @override
  Future<void> signOut() {
    signOutCalls++;
    return super.signOut();
  }
}

/// Minimal [ActiveServerScope] emitting one fixed active server.
class FakeActiveServerScope implements ActiveServerScope {
  FakeActiveServerScope(this._active);
  final ActiveServer _active;

  @override
  ActiveServer? get active => _active;

  @override
  Stream<ActiveServer?> watchActive() => Stream.value(_active);
}

/// An [ActiveServerScope] whose active server a test can switch or clear, or
/// whose watch it can fail.
///
/// The shell keys the auth bloc on `serverId`, so a switch disposes the
/// bloc its flows hold, which still answers `state` with the session it last
/// emitted (#176).
class SwitchableActiveServerScope implements ActiveServerScope {
  SwitchableActiveServerScope(this._active);

  ActiveServer? _active;
  final _changes = StreamController<ActiveServer?>.broadcast();

  @override
  ActiveServer? get active => _active;

  @override
  Stream<ActiveServer?> watchActive() => replayThenForward(
    current: () => _active,
    updates: () => _changes.stream,
  );

  /// Null is the last server going.
  void switchTo(ActiveServer? next) {
    _active = next;
    _changes.add(next);
  }

  void fail() => _changes.addError(StateError('watch failed'));
}

/// An [ActiveServer] whose scoped container carries [repo] (and optionally
/// the household deps, the collection deps, the event deps and the
/// user-session seam), mirroring the production per-server scope the shell
/// reads its dependencies from. Pass the household, collection or event deps
/// to model a server whose user-session scope is active (native,
/// post-#135/#129);
/// omit them to model web or a signed-out server. Pass [userSessionScope]
/// to observe or script the shell's #135 activate/deactivate wiring; omit
/// it to model a platform without the seam (web until #137). Pass
/// [sessionLease] to stand in for the lease a live user scope registers,
/// and end it by hand (#694).
ActiveServer buildActiveServer(
  AuthRepository repo, {
  HouseholdRepository? householdRepository,
  HouseholdRemoteDataSource? householdRemoteDataSource,
  HouseholdInviteRemoteDataSource? householdInviteRemoteDataSource,
  PartyInviteRemoteDataSource? partyInviteRemoteDataSource,
  EventInviteRemoteDataSource? eventInviteRemoteDataSource,
  UserRemoteDataSource? userRemoteDataSource,
  UserProfileRemoteDataSource? userProfileRemoteDataSource,
  HouseholdMemberRemoteDataSource? householdMemberRemoteDataSource,
  SyncOperationSender? syncOperationSender,
  HouseholdHydrationStatus? householdHydrationStatus,
  HouseholdRefresher? householdRefresher,
  HouseholdDepartures? householdDepartures,
  HouseholdRestorer? householdRestorer,
  GameCollectionRepository? gameCollectionRepository,
  GameCollectionHydrationStatus? gameCollectionHydrationStatus,
  GameCollectionRefresher? gameCollectionRefresher,
  EventRepository? eventRepository,
  EventHydrationStatus? eventHydrationStatus,
  EventRefresher? eventRefresher,
  EventRemoteDataSource? eventRemoteDataSource,
  HouseholdEventsSync? householdEventsSync,
  HouseholdGamePoolRepository? householdGamePoolRepository,
  HouseholdGamePoolSync? householdGamePoolSync,
  CollectionSharingRepository? collectionSharingRepository,
  ExcludedGamesSync? excludedGamesSync,
  UserSessionScope? userSessionScope,
  SessionIdentityGuard? sessionIdentityGuard,
  SessionRehydrator? sessionRehydrator,
  UnsentChangesNoticeRepository? unsentChangesNotice,
  SyncQueueRepository? syncQueueRepository,
  SyncQueueDrain? syncQueueDrain,
  DataGatewayRemoteDataSource? dataGatewayRemoteDataSource,
  LanguageRemoteDataSource? languageRemoteDataSource,
  AdminHouseholdRemoteDataSource? adminHouseholdRemoteDataSource,
  SystemSettingsRemoteDataSource? systemSettingsRemoteDataSource,
  NotificationRemoteDataSource? notificationRemoteDataSource,
  FriendshipStore? friendshipStore,
  CallerAccessRepository? callerAccess,
  GamesRemoteDataSource? gamesRemoteDataSource,
  GameRepository? gameRepository,
  ListLayoutRepository? listLayoutRepository,
  DataGatewaySearchGrant? dataGatewaySearchGrant,
  GameSearchStreamSource? gameSearchStreamSource,
  SessionLease? sessionLease,
  String serverId = 'server-uuid-1',
}) {
  final container = DependencyContainerImpl()
    ..registerSingleton<AuthRepository>(repo);
  if (householdHydrationStatus != null) {
    container.registerSingleton<HouseholdHydrationStatus>(
      householdHydrationStatus,
    );
  }
  if (householdRepository != null) {
    container.registerSingleton<HouseholdRepository>(householdRepository);
  }
  if (householdRefresher != null) {
    container.registerSingleton<HouseholdRefresher>(householdRefresher);
  }
  if (householdDepartures != null) {
    container.registerSingleton<HouseholdDepartures>(householdDepartures);
  }
  if (householdRestorer != null) {
    container.registerSingleton<HouseholdRestorer>(householdRestorer);
  }
  if (householdRemoteDataSource != null) {
    container.registerSingleton<HouseholdRemoteDataSource>(
      householdRemoteDataSource,
    );
  }
  if (householdInviteRemoteDataSource != null) {
    container.registerSingleton<HouseholdInviteRemoteDataSource>(
      householdInviteRemoteDataSource,
    );
  }
  if (partyInviteRemoteDataSource != null) {
    container.registerSingleton<PartyInviteRemoteDataSource>(
      partyInviteRemoteDataSource,
    );
  }
  if (eventInviteRemoteDataSource != null) {
    container.registerSingleton<EventInviteRemoteDataSource>(
      eventInviteRemoteDataSource,
    );
  }
  if (userRemoteDataSource != null) {
    container.registerSingleton<UserRemoteDataSource>(userRemoteDataSource);
  }
  if (userProfileRemoteDataSource != null) {
    container.registerSingleton<UserProfileRemoteDataSource>(
      userProfileRemoteDataSource,
    );
  }
  if (householdMemberRemoteDataSource != null) {
    container.registerSingleton<HouseholdMemberRemoteDataSource>(
      householdMemberRemoteDataSource,
    );
  }
  if (syncOperationSender != null) {
    container.registerSingleton<SyncOperationSender>(syncOperationSender);
  }
  if (gameCollectionRepository != null) {
    container.registerSingleton<GameCollectionRepository>(
      gameCollectionRepository,
    );
  }
  if (gameCollectionHydrationStatus != null) {
    container.registerSingleton<GameCollectionHydrationStatus>(
      gameCollectionHydrationStatus,
    );
  }
  if (gameCollectionRefresher != null) {
    container.registerSingleton<GameCollectionRefresher>(
      gameCollectionRefresher,
    );
  }
  if (eventRepository != null) {
    container.registerSingleton<EventRepository>(eventRepository);
  }
  if (eventHydrationStatus != null) {
    container.registerSingleton<EventHydrationStatus>(eventHydrationStatus);
  }
  if (eventRefresher != null) {
    container.registerSingleton<EventRefresher>(eventRefresher);
  }
  if (eventRemoteDataSource != null) {
    container.registerSingleton<EventRemoteDataSource>(eventRemoteDataSource);
  }
  if (householdEventsSync != null) {
    container.registerSingleton<HouseholdEventsSync>(householdEventsSync);
  }
  if (householdGamePoolRepository != null) {
    container.registerSingleton<HouseholdGamePoolRepository>(
      householdGamePoolRepository,
    );
  }
  if (householdGamePoolSync != null) {
    container.registerSingleton<HouseholdGamePoolSync>(householdGamePoolSync);
  }
  if (collectionSharingRepository != null) {
    container.registerSingleton<CollectionSharingRepository>(
      collectionSharingRepository,
    );
  }
  if (excludedGamesSync != null) {
    container.registerSingleton<ExcludedGamesSync>(excludedGamesSync);
  }
  if (userSessionScope != null) {
    container.registerSingleton<UserSessionScope>(userSessionScope);
  }
  if (sessionIdentityGuard != null) {
    container.registerSingleton<SessionIdentityGuard>(sessionIdentityGuard);
  }
  if (sessionRehydrator != null) {
    container.registerSingleton<SessionRehydrator>(sessionRehydrator);
  }
  if (syncQueueDrain != null) {
    container.registerSingleton<SyncQueueDrain>(syncQueueDrain);
  }
  if (syncQueueRepository != null) {
    container.registerSingleton<SyncQueueRepository>(syncQueueRepository);
  }
  if (unsentChangesNotice != null) {
    container.registerSingleton<UnsentChangesNoticeRepository>(
      unsentChangesNotice,
    );
  }
  if (dataGatewayRemoteDataSource != null) {
    container.registerSingleton<DataGatewayRemoteDataSource>(
      dataGatewayRemoteDataSource,
    );
  }
  if (languageRemoteDataSource != null) {
    container.registerSingleton<LanguageRemoteDataSource>(
      languageRemoteDataSource,
    );
  }
  if (adminHouseholdRemoteDataSource != null) {
    container.registerSingleton<AdminHouseholdRemoteDataSource>(
      adminHouseholdRemoteDataSource,
    );
  }
  if (systemSettingsRemoteDataSource != null) {
    container.registerSingleton<SystemSettingsRemoteDataSource>(
      systemSettingsRemoteDataSource,
    );
  }
  if (notificationRemoteDataSource != null) {
    container.registerSingleton<NotificationRemoteDataSource>(
      notificationRemoteDataSource,
    );
  }
  if (friendshipStore != null) {
    container.registerSingleton<FriendshipStore>(friendshipStore);
  }
  if (callerAccess != null) {
    container.registerSingleton<CallerAccessRepository>(callerAccess);
  }
  if (gamesRemoteDataSource != null) {
    container.registerSingleton<GamesRemoteDataSource>(gamesRemoteDataSource);
  }
  if (gameRepository != null) {
    container.registerSingleton<GameRepository>(gameRepository);
  }
  if (listLayoutRepository != null) {
    container.registerSingleton<ListLayoutRepository>(listLayoutRepository);
  }
  if (dataGatewaySearchGrant != null) {
    container.registerSingleton<DataGatewaySearchGrant>(
      dataGatewaySearchGrant,
    );
  }
  if (gameSearchStreamSource != null) {
    container.registerSingleton<GameSearchStreamSource>(gameSearchStreamSource);
  }
  if (sessionLease != null) {
    container.registerSingleton<SessionLease>(sessionLease);
  }
  return ActiveServer(
    serverId: serverId,
    displayName: 'My Server',
    identity: testServerIdentity(),
    container: container,
  );
}
