import 'package:freezed_annotation/freezed_annotation.dart';

part 'game_search_sources.freezed.dart';

/// Which sources a game search asks (#634): this server, the DataGateways, or
/// DataGateways by name.
///
/// None chosen asks them all, so no value can leave out every source.
/// Choosing any one narrows the search to what is chosen.
@freezed
abstract class GameSearchSources with _$GameSearchSources {
  const factory GameSearchSources({
    /// This server's own games.
    @Default(false) bool thisServer,

    /// Every DataGateway. When true, [gatewayIds] is not sent.
    @Default(false) bool dataGateways,

    /// DataGateways chosen by id.
    @Default(<String>{}) Set<String> gatewayIds,
  }) = _GameSearchSources;
  const GameSearchSources._();

  /// This server alone, which is what a search that can't ask the
  /// DataGateways asks.
  static const serverOnly = GameSearchSources(thisServer: true);

  /// Whether any source is chosen, which is what makes the search narrower
  /// than all of them.
  bool get narrows => thisServer || dataGateways || gatewayIds.isNotEmpty;

  /// Whether this server is asked.
  bool get includesServer => !narrows || thisServer;

  /// Whether any DataGateway is asked.
  bool get includesDataGateways =>
      !narrows || dataGateways || gatewayIds.isNotEmpty;

  /// Whether the DataGateways asked are named by [gatewayIds], rather than
  /// all of them.
  bool get namesDataGateways => !dataGateways && gatewayIds.isNotEmpty;
}
