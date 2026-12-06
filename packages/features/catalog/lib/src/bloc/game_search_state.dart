import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// What the search screen is showing (#42).
///
/// Every state carries the filter, so the filter's controls read the same
/// value whether or not a search is running. Every state carries the
/// [sources] the user chose to search too, for the same reason (#634).
sealed class GameSearchState extends Equatable {
  const GameSearchState({
    this.filter = const GameSearchFilter(),
    this.sources = const GameSearchSources(),
  });

  final GameSearchFilter filter;

  /// The sources the user chose to search (#634): none chosen searches them
  /// all. It is the choice, not what the search went on to ask: a session
  /// refused the DataGateways still shows them as chosen.
  final GameSearchSources sources;

  @override
  List<Object?> get props => [filter, sources];
}

/// Nothing to search for yet.
final class GameSearchIdle extends GameSearchState {
  const GameSearchIdle({super.filter, super.sources});
}

/// A search is running, with nothing to show yet: over the server's socket,
/// until this server's own half has finished (#473), or until the first
/// answer where the search leaves this server out (#634); over REST, until
/// the whole answer has, which waits for the DataGateways for up to 15
/// seconds.
final class GameSearchLoading extends GameSearchState {
  const GameSearchLoading({required this.query, super.filter, super.sources});

  final String query;

  @override
  List<Object?> get props => [query, filter, sources];
}

/// What the search found, in two sections (#42).
///
/// [onServer] is what this server holds. [fromSources] is what its
/// DataGateways found, less any game [onServer] already lists. Each lists a
/// result once, by its `externalId` within its source, as the screen's keyed
/// rows need (#473).
/// [missingSources] names every DataGateway that did not answer, so one that
/// dropped out does not read as one that found nothing.
///
/// [unfilterableSources] names every DataGateway the filter skipped, because
/// it can't apply the filter's player count or play time (#580). They are
/// kept apart from [missingSources] because the user can act on them: the
/// range's switch that keeps games with no value asks them again.
///
/// [fromCache] says the server's search failed, so [onServer] is the games
/// cached on this device that match, and there is nothing from DataGateways.
///
/// [dataGatewaysRefused] says the DataGateways were left out of this answer
/// because the server refused them to this search, or because the session
/// never asked: it is signed out, or was refused them before (#795). It is
/// the answer's own: a refusal the session learns after the answer landed
/// doesn't change it (#999). [refusalMessage] is the server's own words for
/// it, null when it gave none or the session never asked. A refused answer
/// has no [fromSources] or [mergedSources], so [resultCount] is the rows
/// shown, and no [missingSources] or [unfilterableSources], as its search
/// asked no DataGateway. An answer from the cache is not refused, and has no
/// message.
///
/// An answer whose [sources] left the DataGateways out is not refused
/// either: leaving them out was the user's choice (#634). One whose
/// [sources] left this server out, and that was refused the DataGateways,
/// has nothing in it at all: the search is never widened to this server.
///
/// [streamed] says the answer came over the server's socket, one answer so
/// far at a time, as each source answered (#473). [searching] says more
/// answers are on their way, and [cutShort] that the search stopped short of
/// hearing from every source, so some results may be missing. An answer over
/// REST, the REST search a socket that can't serve hands over to included,
/// or from the cache, comes whole, and is none of the three.
final class GameSearchReady extends GameSearchState {
  const GameSearchReady({
    required this.query,
    this.onServer = const [],
    this.fromSources = const [],
    this.mergedSources = const {},
    this.missingSources = const [],
    this.unfilterableSources = const [],
    this.fromCache = false,
    this.dataGatewaysRefused = false,
    this.refusalMessage,
    this.streamed = false,
    this.searching = false,
    this.cutShort = false,
    super.filter,
    super.sources,
  });

  final String query;
  final List<GameSearchHit> onServer;
  final List<GameSearchSourceHit> fromSources;

  /// The DataGateway results left out of [fromSources] because a row of
  /// [onServer] is the same game, by its game id. A result picked to import
  /// before the server came to hold its game is unpicked through that row
  /// (#595).
  final Map<String, List<GameSearchSourceHit>> mergedSources;
  final List<GameSearchSource> missingSources;
  final List<GameSearchSource> unfilterableSources;
  final bool fromCache;
  final bool dataGatewaysRefused;
  final String? refusalMessage;
  final bool streamed;
  final bool searching;
  final bool cutShort;

  /// How many results the screen lists.
  int get resultCount => onServer.length + fromSources.length;

  @override
  List<Object?> get props => [
    query,
    onServer,
    fromSources,
    mergedSources,
    missingSources,
    unfilterableSources,
    fromCache,
    dataGatewaysRefused,
    refusalMessage,
    streamed,
    searching,
    cutShort,
    filter,
    sources,
  ];
}

/// The search could not run, and there was nothing on this device to show
/// instead: no cache, a cache that could not be read, or a search whose
/// [sources] leave out this server, which is all this device holds (#634).
final class GameSearchFailed extends GameSearchState {
  const GameSearchFailed({required this.query, super.filter, super.sources});

  final String query;

  @override
  List<Object?> get props => [query, filter, sources];
}

/// The server refused: this user may not read its games at all.
final class GameSearchDenied extends GameSearchState {
  const GameSearchDenied({required this.query, super.filter, super.sources});

  final String query;

  @override
  List<Object?> get props => [query, filter, sources];
}

/// A DataGateway, as a search result names it.
final class GameSearchSource extends Equatable {
  const GameSearchSource({required this.id, this.name});

  final String id;

  /// The DataGateway's name, or null where the user may not read
  /// DataGateways (#42). An unnamed DataGateway's results carry no source,
  /// and the note under the results counts the unnamed ones that did not
  /// answer.
  final String? name;

  @override
  List<Object?> get props => [id, name];
}

/// A result from one DataGateway.
final class GameSearchSourceHit extends Equatable {
  const GameSearchSourceHit({required this.source, required this.hit});

  final GameSearchSource source;
  final GameSearchHit hit;

  @override
  List<Object?> get props => [source, hit];
}
