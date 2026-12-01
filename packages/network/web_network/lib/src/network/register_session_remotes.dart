import 'package:dio/dio.dart';
import 'package:dio_network/dio_network.dart'
    show
        AdminHouseholdRemoteDataSourceImpl,
        ApiKeyRemoteDataSourceImpl,
        DataGatewayRemoteDataSourceImpl,
        EventRemoteDataSourceImpl,
        GameCollectionRemoteDataSourceImpl,
        GamesRemoteDataSourceImpl,
        HouseholdInviteRemoteDataSourceImpl,
        HouseholdMemberRemoteDataSourceImpl,
        HouseholdRemoteDataSourceImpl,
        NotificationRemoteDataSourceImpl,
        SystemSettingsRemoteDataSourceImpl,
        UserProfileRemoteDataSourceImpl,
        UserRemoteDataSourceImpl;
import 'package:interfaces/orchestration.dart';
import 'package:network_interface/network_interface.dart'
    show
        AdminHouseholdRemoteDataSource,
        ApiKeyRemoteDataSource,
        DataGatewayRemoteDataSource,
        EventRemoteDataSource,
        GameCollectionRemoteDataSource,
        GamesRemoteDataSource,
        HouseholdInviteRemoteDataSource,
        HouseholdMemberRemoteDataSource,
        HouseholdRemoteDataSource,
        NotificationRemoteDataSource,
        SystemSettingsRemoteDataSource,
        UserProfileRemoteDataSource,
        UserRemoteDataSource;

/// Registers the 13 remote data sources the web client reads and writes
/// through, each over [dio], into [container] (#587).
///
/// The server scope calls this with the origin's Dio, and a web user scope
/// will call it again with a Dio of its own, so it takes the container and the
/// Dio and nothing else. The remotes are native's implementations, which
/// take an injected Dio and carry nothing platform-specific.
void registerSessionRemotes(DependencyContainer container, Dio dio) {
  container
    // #125: the per-origin household remote. Same convention as native's
    // registration — it shares this origin's Dio (base URL + the browser-owned
    // session cookie the `/api/households` endpoints require) and adds no auth
    // of its own.
    // Const and stateless; the container owns the Dio.
    //
    // Native's implementation, not a web twin: it takes an injected Dio and
    // nothing in it is platform-specific. Its two load-bearing assumptions hold
    // here — `decodeJsonBody` offloads through `compute`, which runs inline on
    // web, and its status classification needs the permissive `validateStatus`
    // that `WebDioFactory` sets exactly as the native factory does. Keeping one
    // implementation is what makes the 403 envelope rule (#350, #365) a single
    // rule rather than two that drift.
    ..registerSingleton<HouseholdRemoteDataSource>(
      HouseholdRemoteDataSourceImpl(dio),
    )
    // #455: the per-origin household invite remote. Same convention, placement
    // and reuse argument as the household remote above: native's
    // implementation over this origin's Dio, whose permissive validateStatus
    // is what lets it read a refusal's envelope.
    ..registerSingleton<HouseholdInviteRemoteDataSource>(
      HouseholdInviteRemoteDataSourceImpl(dio),
    )
    // #1028: the per-origin API key remote. Same convention, placement and
    // reuse argument as the remotes above: native's implementation over this
    // origin's Dio, whose permissive validateStatus is what lets it read a
    // refusal's envelope.
    ..registerSingleton<ApiKeyRemoteDataSource>(ApiKeyRemoteDataSourceImpl(dio))
    // #480: the per-origin household member remote. Same convention, placement
    // and reuse argument as the remotes above: native's implementation over
    // this origin's Dio, whose permissive validateStatus is what lets it read
    // a refusal's envelope.
    ..registerSingleton<HouseholdMemberRemoteDataSource>(
      HouseholdMemberRemoteDataSourceImpl(dio),
    )
    // #499: the per-origin user remote. Same convention, placement and reuse
    // argument as the invite remote above: native's implementation over this
    // origin's Dio, whose permissive validateStatus is what lets it read an
    // error's envelope.
    ..registerSingleton<UserRemoteDataSource>(
      UserRemoteDataSourceImpl(dio),
    )
    // #547: the caller's own profile remote. Same convention, placement and
    // reuse argument as the user remote above: native's implementation over
    // this origin's Dio (base URL + the browser-owned session cookie
    // `/api/users/me/profile` requires), whose permissive validateStatus lets
    // it read an error's envelope.
    ..registerSingleton<UserProfileRemoteDataSource>(
      UserProfileRemoteDataSourceImpl(dio),
    )
    // #368: the per-origin collection remote. Same convention, same placement
    // and the same reuse argument as the household remote above: it shares this
    // origin's Dio (base URL + the browser-owned session cookie
    // `/api/game-collections` requires) and adds no auth of its own. Const and
    // stateless; the container owns the Dio.
    //
    // The collection hydrate reads through it on both platforms (#259), and
    // the sync queue's sender writes through it (#121), and the drain over
    // that sender on both platforms (#447).
    ..registerSingleton<GameCollectionRemoteDataSource>(
      GameCollectionRemoteDataSourceImpl(dio),
    )
    // #41: the per-origin DataGateway remote. Same convention, placement and
    // reuse argument as the two remotes above: native's implementation over
    // this origin's Dio, whose permissive validateStatus is what lets it read
    // the 403 envelope the admin gating turns on.
    ..registerSingleton<DataGatewayRemoteDataSource>(
      DataGatewayRemoteDataSourceImpl(dio),
    )
    // #684: the per-origin staff households remote. Same convention, placement
    // and reuse argument as the DataGateway remote: native's implementation
    // over this origin's Dio.
    ..registerSingleton<AdminHouseholdRemoteDataSource>(
      AdminHouseholdRemoteDataSourceImpl(dio),
    )
    // #807: the per-origin system settings and notification remotes. Same
    // convention, placement and reuse argument as the staff households remote:
    // native's implementations over this origin's Dio.
    ..registerSingleton<SystemSettingsRemoteDataSource>(
      SystemSettingsRemoteDataSourceImpl(dio),
    )
    ..registerSingleton<NotificationRemoteDataSource>(
      NotificationRemoteDataSourceImpl(dio),
    )
    // #42: the per-origin games remote. Same convention, placement and reuse
    // argument as the remotes above: native's implementation over this
    // origin's Dio. The browser adapter honours the longer receive timeout its
    // search asks for per request, as the native one does.
    ..registerSingleton<GamesRemoteDataSource>(
      GamesRemoteDataSourceImpl(dio),
    )
    // #496: the per-origin event remote. Same convention, placement and reuse
    // argument as the remotes above: native's implementation over this origin's
    // Dio, whose permissive validateStatus is what lets it read the 404
    // envelope that says an event is gone. Without it the event hydrate would
    // find no remote on web and skip.
    ..registerSingleton<EventRemoteDataSource>(
      EventRemoteDataSourceImpl(dio),
    );
}
