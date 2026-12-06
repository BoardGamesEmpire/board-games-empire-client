import 'package:equatable/equatable.dart';
import 'package:game_catalog/src/picks/import_picks_state.dart';
import 'package:models/domain.dart';

/// Events of `GameSearchBloc`.
sealed class GameSearchEvent extends Equatable {
  const GameSearchEvent();

  @override
  List<Object?> get props => [];
}

/// The search field's text changed. Debounced: only the last of a burst is
/// searched for.
final class GameSearchQueryChanged extends GameSearchEvent {
  const GameSearchQueryChanged(this.query);

  final String query;

  @override
  List<Object?> get props => [query];
}

/// The filter changed.
final class GameSearchFilterChanged extends GameSearchEvent {
  const GameSearchFilterChanged(this.filter);

  final GameSearchFilter filter;

  @override
  List<Object?> get props => [filter];
}

/// The sources to search changed (#634): this server, the DataGateways, or
/// DataGateways by name. None chosen searches them all.
final class GameSearchSourcesChanged extends GameSearchEvent {
  const GameSearchSourcesChanged(this.sources);

  final GameSearchSources sources;

  @override
  List<Object?> get props => [sources];
}

/// The filter and the sources changed together, as the filter sheet's
/// Clear all changes them (#634): one search of both, where a
/// [GameSearchFilterChanged] and a [GameSearchSourcesChanged] would each
/// start one.
final class GameSearchFilterAndSourcesChanged extends GameSearchEvent {
  const GameSearchFilterAndSourcesChanged(this.filter, this.sources);

  final GameSearchFilter filter;
  final GameSearchSources sources;

  @override
  List<Object?> get props => [filter, sources];
}

/// The user asked for the current search again.
final class GameSearchRetryRequested extends GameSearchEvent {
  const GameSearchRetryRequested();
}

/// The DataGateways' names arrived, with which of them a search can ask by
/// name (#634). Not a user event: how the bloc's own read of them reaches
/// its handlers.
final class GameSearchDataGatewaysLoaded extends GameSearchEvent {
  const GameSearchDataGatewaysLoaded(this.names, {this.searchable = const []});

  /// Each DataGateway's name, by id.
  final Map<String, String> names;

  /// The ids of the DataGateways a search can ask, in the order to offer
  /// them. Empty where none is offered by name.
  final List<String> searchable;

  @override
  List<Object?> get props => [names, searchable];
}

/// A game turned out to be gone, wherever it was opened: the server has no
/// such game, or this user may no longer read it.
final class GameSearchGameGone extends GameSearchEvent {
  const GameSearchGameGone(this.gameId);

  final String gameId;

  @override
  List<Object?> get props => [gameId];
}

/// Games picked on this screen were imported (#595): the server now holds
/// them.
final class GameSearchGamesImported extends GameSearchEvent {
  const GameSearchGamesImported(this.gameIds);

  /// The id the server gave each game imported, by the DataGateway result it
  /// was imported from.
  final Map<ImportPickKey, String> gameIds;

  @override
  List<Object?> get props => [gameIds];
}
