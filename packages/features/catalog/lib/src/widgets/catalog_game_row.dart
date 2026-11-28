import 'package:flutter/material.dart';
import 'package:game_catalog/src/widgets/catalog_facts.dart';
import 'package:game_filters/game_filters.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// One game in a list (#42): the thumbnail, the title line and the facts
/// line, as one semantics node.
///
/// The thumbnail stands beside the words, or over them where the row leaves
/// the words too little room for the text size, as on a 320dp phone at twice
/// the text size: a long word of a title broke in the middle there (#595).
/// The rows of a list stack together: whatever their titles, nested or not,
/// and with or without a checkbox or an expansions control.
///
/// Outlined as a [BgeOutlinedRow] (#647), each game its own bordered row with
/// a gap below it.
///
/// The collection row's shape (#44). Without [onTap] a row is inert content,
/// not a focus stop: a tap that leads nowhere is worse than no tap (#269).
///
/// A tap, a click or a screen reader's activation gives the row focus before
/// [onTap] runs, so the quick look or page it opens hands focus back to the
/// row when it closes, not to whatever the screen focused last (#1038). A
/// mouse's focus draws no ring.
///
/// A base game's row in a list that folds its expansions carries
/// [expansions]: the 🧩 control at the row's end, a button and a focus stop
/// of its own after the row's, and the row's Show/Hide expansions custom
/// action (#1048).
///
/// A row in a list whose games can be picked carries [picked]: a checkbox
/// drawn at the tile's end, and the row's one node checked or not (#595).
/// The checkbox is a picture of the row's state, not a control: it takes no
/// press, no focus and no node of its own, so the row stays one target, and
/// its [onTap] is the caller's toggle.
class CatalogGameRow extends StatelessWidget {
  const CatalogGameRow({
    required this.title,
    this.thumbnailUrl,
    this.facts = const [],
    this.onTap,
    this.nested = false,
    this.spokenTitle,
    this.note,
    this.summary,
    this.expansions,
    this.picked,
    this.pickHint,
    super.key,
  }) : assert(
         picked == null || onTap != null,
         'A row that can be picked takes its toggle as onTap (#595).',
       );

  /// The least room beside the thumbnail for the words, scaled by the text
  /// size, before the thumbnail goes over them: about eighteen letters of a
  /// title, or twelve beside a checkbox at twice the text size.
  static const double _besideThumbnailWidth = 140;

  /// Key on every thumbnail placeholder.
  static const Key thumbnailPlaceholderKey = Key(
    'catalog.thumbnail_placeholder',
  );

  final String title;
  final String? thumbnailUrl;
  final List<GameFact> facts;
  final VoidCallback? onTap;

  /// Whether the row is an expansion under its base game's row (#711): its
  /// start is indented beyond the tile's own padding.
  final bool nested;

  /// What a screen reader says for the title, when it differs from the
  /// words drawn.
  final String? spokenTitle;

  /// A line above the facts, shown and spoken.
  final String? note;

  /// A line under the facts (#558): a DataGateway result's summary as plain
  /// text, cut to one line. Spoken after the facts, in the row's one node.
  final String? summary;

  /// The game's expansions, which the control at the row's end counts, and
  /// shows and hides under the row (#1048). Null for no control: a game with
  /// none, or a list that doesn't fold them.
  final BgeCoverExpansions? expansions;

  /// Whether the game is picked, in a list whose games can be picked: a
  /// checkbox at the tile's end, and the row's node checked or unchecked.
  /// Null for a row that can't be picked, with neither (#595).
  ///
  /// The caller keeps [onTap] set on every pickable row, at the pick limit
  /// too, where its toggle changes nothing: the row is never drawn disabled
  /// for the limit. The limit is said by [pickHint] and a note beside the
  /// list, so the row stays a focus stop a keyboard reaches.
  final bool? picked;

  /// A hint on the row's node, such as why it can't be picked now ("Up to
  /// 10 games can be imported at once"). Spoken, not drawn: the caller shows
  /// the reason elsewhere (#595).
  final String? pickHint;

  // The list's width, taken outside a nested row's indent and the expansions
  // control, so that the rows of a list stack together.
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _row(context, stacked: _stacks(context, constraints.maxWidth)),
  );

  Widget _row(BuildContext context, {required bool stacked}) {
    // BgeExpansionsRow merges the tile's semantics, rather than a Semantics
    // container: a tappable ListTile builds an InkWell with its own node, and
    // merging keeps the tap action and the words on one node (the collection
    // row's reasoning). It sits inside the outline, so the node's rect
    // leaves out the gap below the row (#647). It places the expansions
    // control beside the tile, outside that node, and is there with
    // [expansions] or without, so the tile keeps its element and its focus
    // as a base game's first expansion arrives or its last goes (#1048).
    final tokens = BgeTokens.of(context);
    final tile = BgeOutlinedRow(
      child: BgeExpansionsRow(
        expansions: expansions,
        // The checked state and the hint go on the tile's node, inside the
        // row's merge, so the row stays one node (#595).
        builder: (context, focusNode) => Semantics(
          checked: picked,
          hint: pickHint,
          child: BgeRowFocusRing(
            focusNode: focusNode,
            focusOnTap: true,
            builder: (context, row) {
              final thumbnail = BgeThumbnail(
                url: thumbnailUrl,
                placeholderIcon: Icons.casino_outlined,
                placeholderKey: thumbnailPlaceholderKey,
              );
              final words = Text(title, semanticsLabel: spokenTitle);
              final mark = picked == null ? null : _PickedMark(picked: picked!);
              return ListTile(
                titleAlignment: BgeThumbnail.titleAlignmentOf(context),
                minTileHeight: BgeThumbnail.minTileHeightOf(context),
                focusNode: row.focusNode,
                onFocusChange: row.onFocusChange,
                focusColor: row.focusColor,
                onTap: row.onTap(onTap),
                leading: stacked ? null : thumbnail,
                title: stacked
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: tokens.spaceSm,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [thumbnail, ?mark],
                          ),
                          words,
                        ],
                      )
                    : words,
                subtitle: note == null && facts.isEmpty && summary == null
                    ? null
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (note != null) Text(note!),
                          if (facts.isNotEmpty) CatalogFactsText(facts),
                          if (summary != null)
                            Text(
                              summary!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                trailing: stacked ? null : mark,
              );
            },
          ),
        ),
      ),
    );
    if (!nested) return tile;
    return Padding(
      padding: EdgeInsetsDirectional.only(start: tokens.spaceLg),
      child: tile,
    );
  }

  /// Whether a row [width] wide has the thumbnail over its words: see the
  /// class doc. The room is what the tile's padding, the thumbnail and the
  /// gap after it leave, anything at the row's end aside. The scale is the one
  /// the title's own size gets, as a nonlinear scaler leaves a width alone.
  static bool _stacks(BuildContext context, double width) {
    final tokens = BgeTokens.of(context);
    final size =
        Theme.of(context).textTheme.bodyLarge?.fontSize ?? kDefaultFontSize;
    final scale = MediaQuery.textScalerOf(context).scale(size) / size;
    // The gap, and Material 3's padding of 16 at a tile's start and 24 at its
    // end.
    final room =
        width - 2 * tokens.spaceMd - tokens.spaceLg - BgeThumbnail.listExtent;
    return room < _besideThumbnailWidth * scale;
  }
}

/// The checkbox a pickable row draws at its end (#595): its state, drawn
/// only. A press on it falls through to the row's tile, it is no focus
/// stop, and the row's node speaks its state. Always drawn as enabled: the
/// row is never disabled for the pick limit, so nothing here says it is.
///
/// It takes only the room it draws in. The row is the target, so the
/// checkbox needs no target of its own, and the 48dp one a checkbox pads
/// itself to took that room from the title: at 320dp and twice the text
/// size, a one-word title broke mid-word beside it.
class _PickedMark extends StatelessWidget {
  const _PickedMark({required this.picked});

  final bool picked;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ExcludeFocus(
      child: IgnorePointer(
        child: Checkbox(
          value: picked,
          onChanged: _ignore,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: const VisualDensity(
            horizontal: VisualDensity.minimumDensity,
            vertical: VisualDensity.minimumDensity,
          ),
        ),
      ),
    ),
  );

  static void _ignore(bool? _) {}
}
