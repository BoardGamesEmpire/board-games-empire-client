import 'package:flutter/foundation.dart';
import 'package:models/domain.dart';

/// The Sources section the game search offers in the filter sheet (#634):
/// which sources a search asks, beside the filter rather than in it, so the
/// collection's sheet, which passes none, never shows it.
///
/// Everyone is offered This server and the DataGateways. Where the caller
/// can name the DataGateways, [dataGateways] lists them and each is offered
/// by its name, in place of the single DataGateways choice.
///
/// The section opens on [initial] and, like the rest of the sheet, applies
/// each change as it is made: [onChanged] gets the whole choice after every
/// edit. With none chosen the search asks every source, and no choice the
/// sheet sends leaves out every source.
@immutable
final class GameFilterSources {
  const GameFilterSources({
    required this.initial,
    required this.dataGateways,
    required this.onChanged,
  });

  /// The choice the section opens on. Where [dataGateways] names any, the
  /// DataGateways it chooses by id are among them: the section offers no
  /// other.
  final GameSearchSources initial;

  /// Offered by name, in this order. Empty: one "DataGateways" choice.
  final List<({String id, String name})> dataGateways;

  /// Called with the whole choice after every change, Clear all's included.
  final ValueChanged<GameSearchSources> onChanged;
}
