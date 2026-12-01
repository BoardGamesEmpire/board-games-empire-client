import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/src/entry/collection_entry_bloc.dart';
import 'package:game_collection/src/entry/collection_entry_state.dart';

/// Builds from the [CollectionEntryBloc] in context, as a `BlocBuilder` does,
/// except that nothing it has drawn goes while another page covers this one
/// (#1134). It goes as that page does.
///
/// A copy's page lies over its entry's, and removing the game's last copy there
/// closes both. The entry would otherwise be seen going, and heard to have
/// gone, as its page leaves. Where a copy's page closes alone, the row of a
/// copy removed there is still the one with the focus as it closes, so the
/// focus goes on from there (`CopiesSection`).
///
/// ## What is kept, and what isn't
///
/// - **An entry that is not there to show**, gone or unread, is drawn whole as
///   it last was.
/// - **A copy that goes** keeps its row, where it was among the others and as
///   it last was, until it comes back or the page is uncovered. Its row is
///   counted with the copies still owned ([CollectionEntryCopy.kept]). One that
///   comes back in another row, as it can under the id its add gave it, is
///   drawn there alone.
/// - **Everything else is drawn as it changes**: the entry's fields, the other
///   copies, and those that arrive. The page can be seen before it is
///   uncovered, as under a swipe back, and must not be seen to be out of date.
class ShownEntryBuilder extends StatefulWidget {
  const ShownEntryBuilder({
    required this.buildWhen,
    required this.builder,
    super.key,
  });

  final BlocBuilderCondition<CollectionEntryState> buildWhen;
  final BlocWidgetBuilder<CollectionEntryState> builder;

  @override
  State<ShownEntryBuilder> createState() => _ShownEntryBuilderState();
}

class _ShownEntryBuilderState extends State<ShownEntryBuilder> {
  /// What is drawn.
  CollectionEntryState? _shown;

  @override
  Widget build(BuildContext context) {
    final covered = !(ModalRoute.isCurrentOf(context) ?? true);

    return BlocBuilder<CollectionEntryBloc, CollectionEntryState>(
      buildWhen: widget.buildWhen,
      builder: (context, state) {
        final shown = _shown;
        final drawn = covered && shown != null
            ? _takingNothing(from: shown, to: state)
            : state;
        _shown = drawn;
        return widget.builder(context, drawn);
      },
    );
  }

  /// [to], with whatever of [from] it would take away.
  static CollectionEntryState _takingNothing({
    required CollectionEntryState from,
    required CollectionEntryState to,
  }) {
    if (from.view != CollectionEntryView.ready) return to;
    if (to.view != CollectionEntryView.ready) return from;
    final drawn = from.copies;
    if (drawn == null) return to;

    final rows = [...?to.copies];
    int placeOf(CollectionEntryCopy row) => rows.indexWhere(
      (other) => other.rowId == row.rowId || other.copy.id == row.copy.id,
    );
    for (final (index, row) in drawn.indexed) {
      if (placeOf(row) != -1) continue;
      // The one drawn before it is there by now, whether or not it went too.
      final before = index == 0 ? -1 : placeOf(drawn[index - 1]);
      rows.insert(before + 1, row.asKept);
    }
    return rows.length == to.copies?.length ? to : to.withCopies(rows);
  }
}
