import 'dart:async';

import 'package:models/domain.dart';

/// The copies a test's `watchCopies` answers: what it holds now, to each
/// listener, then each change (#1134). One with nothing added never answers.
class FakeCopies {
  final StreamController<List<CollectionCopy>> _changes =
      StreamController<List<CollectionCopy>>.broadcast();

  List<CollectionCopy>? _held;

  /// Watches opened so far.
  int watches = 0;

  /// Watches opened and not yet cancelled.
  int live = 0;

  void add(List<CollectionCopy> copies) {
    _held = copies;
    _changes.add(copies);
  }

  void addError(Object error) => _changes.addError(error);

  Stream<List<CollectionCopy>> watch() {
    watches++;
    return Stream.multi((watcher) {
      live++;
      if (_held case final held?) watcher.add(held);
      final changes = _changes.stream.listen(
        watcher.add,
        onError: watcher.addError,
        onDone: watcher.close,
      );
      watcher.onCancel = () {
        live--;
        return changes.cancel();
      };
    });
  }

  Future<void> close() => _changes.close();
}
