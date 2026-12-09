import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart'
    show
        AdminHouseholdRemoteDataSourceImpl,
        ApiKeyRemoteDataSourceImpl,
        CollectionSharingRemoteDataSourceImpl,
        DataGatewayRemoteDataSourceImpl,
        EventInviteRemoteDataSourceImpl,
        EventRemoteDataSourceImpl,
        FriendshipRemoteDataSourceImpl,
        GameCollectionRemoteDataSourceImpl,
        GamesRemoteDataSourceImpl,
        HouseholdInviteRemoteDataSourceImpl,
        HouseholdMemberRemoteDataSourceImpl,
        HouseholdRemoteDataSourceImpl,
        LanguageRemoteDataSourceImpl,
        NotificationRemoteDataSourceImpl,
        PartyInviteRemoteDataSourceImpl,
        SystemSettingsRemoteDataSourceImpl,
        UserProfileRemoteDataSourceImpl,
        UserRemoteDataSourceImpl;
import 'package:interfaces/orchestration.dart';
import 'package:network_interface/network_interface.dart'
    show
        AdminHouseholdRemoteDataSource,
        ApiKeyRemoteDataSource,
        CollectionSharingRemoteDataSource,
        DataGatewayRemoteDataSource,
        EventInviteRemoteDataSource,
        EventRemoteDataSource,
        FriendshipRemoteDataSource,
        GameCollectionRemoteDataSource,
        GamesRemoteDataSource,
        HouseholdInviteRemoteDataSource,
        HouseholdMemberRemoteDataSource,
        HouseholdRemoteDataSource,
        LanguageRemoteDataSource,
        NotificationRemoteDataSource,
        PartyInviteRemoteDataSource,
        SystemSettingsRemoteDataSource,
        UserProfileRemoteDataSource,
        UserRemoteDataSource;

/// Registers the remote data sources the web client reads and writes
/// through, each over [dio], into [container] (#587).
///
/// The server scope calls this with the origin's Dio, or, where it has a
/// session guard, with a copy that sends nothing (`NoSessionGate`). A web user
/// scope calls it again, through `SessionRemotesInstaller`, with its own copy,
/// so it takes the container and the Dio and nothing else. Each Dio addresses
/// this origin, with the browser-owned session cookie.
///
/// The remotes are native's implementations, which take an injected Dio and
/// carry nothing platform-specific. Each is stateless and closes nothing:
/// the server scope closes its own Dio, and a copy is never closed, since it
/// shares that Dio's adapter.
void registerSessionRemotes(DependencyContainer container, Dio dio) {
  container
    // #125: the per-origin household remote. Two assumptions of native's
    // hold here: `decodeJsonBody` offloads through `compute`, which runs
    // inline on web, and its status classification needs the permissive
    // `validateStatus` that `WebDioFactory` sets exactly as the native
    // factory does. Keeping one implementation is what makes the 403 envelope
    // rule (#350, #365) a single rule rather than two that drift.
    ..registerSingleton<HouseholdRemoteDataSource>(
      HouseholdRemoteDataSourceImpl(dio),
    )
    // #455: the per-origin household invite remote.
    ..registerSingleton<HouseholdInviteRemoteDataSource>(
      HouseholdInviteRemoteDataSourceImpl(dio),
    )
    // #1118: the per-origin party invite remote.
    ..registerSingleton<PartyInviteRemoteDataSource>(
      PartyInviteRemoteDataSourceImpl(dio),
    )
    // #1119: the per-origin event invite remote.
    ..registerSingleton<EventInviteRemoteDataSource>(
      EventInviteRemoteDataSourceImpl(dio),
    )
    // #1028: the per-origin API key remote.
    ..registerSingleton<ApiKeyRemoteDataSource>(ApiKeyRemoteDataSourceImpl(dio))
    // #480: the per-origin household member remote.
    ..registerSingleton<HouseholdMemberRemoteDataSource>(
      HouseholdMemberRemoteDataSourceImpl(dio),
    )
    // #493: the per-origin collection sharing remote.
    ..registerSingleton<CollectionSharingRemoteDataSource>(
      CollectionSharingRemoteDataSourceImpl(dio),
    )
    // #499: the per-origin user remote.
    ..registerSingleton<UserRemoteDataSource>(
      UserRemoteDataSourceImpl(dio),
    )
    // #1213: the per-origin friendship remote.
    ..registerSingleton<FriendshipRemoteDataSource>(
      FriendshipRemoteDataSourceImpl(dio),
    )
    // #547: the caller's own profile remote.
    ..registerSingleton<UserProfileRemoteDataSource>(
      UserProfileRemoteDataSourceImpl(dio),
    )
    // #368: the per-origin collection remote. The collection hydrate reads
    // through it on both platforms (#259), and the sync queue's sender writes
    // through it (#121), and the drain over that sender on both platforms
    // (#447).
    ..registerSingleton<GameCollectionRemoteDataSource>(
      GameCollectionRemoteDataSourceImpl(dio),
    )
    // #41: the per-origin DataGateway remote. The admin gating turns on the
    // 403 envelope it reads.
    ..registerSingleton<DataGatewayRemoteDataSource>(
      DataGatewayRemoteDataSourceImpl(dio),
    )
    // #123: the per-origin language catalogue remote, read by the language
    // pickers of the DataGateway worklist and the household's edit form.
    ..registerSingleton<LanguageRemoteDataSource>(
      LanguageRemoteDataSourceImpl(dio),
    )
    // #684: the per-origin staff households remote.
    ..registerSingleton<AdminHouseholdRemoteDataSource>(
      AdminHouseholdRemoteDataSourceImpl(dio),
    )
    // #807: the per-origin system settings and notification remotes.
    ..registerSingleton<SystemSettingsRemoteDataSource>(
      SystemSettingsRemoteDataSourceImpl(dio),
    )
    ..registerSingleton<NotificationRemoteDataSource>(
      NotificationRemoteDataSourceImpl(dio),
    )
    // #42: the per-origin games remote. The browser adapter honours the
    // longer receive timeout its search asks for per request, as the native
    // one does.
    ..registerSingleton<GamesRemoteDataSource>(
      GamesRemoteDataSourceImpl(dio),
    )
    // #496: the per-origin event remote. Without it the event hydrate would
    // find no remote on web and skip.
    ..registerSingleton<EventRemoteDataSource>(
      EventRemoteDataSourceImpl(dio),
    );
}
