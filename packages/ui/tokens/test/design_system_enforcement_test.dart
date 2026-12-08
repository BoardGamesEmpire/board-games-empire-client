@Tags(['enforcement'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Enforces the design-system rules across every package's `lib/` (#165).
///
/// ## Why this exists
///
/// `CONTRIBUTING.md` and the PR-template checklist have *stated* "no literal
/// colors or spacing at call sites" for as long as `ui_tokens` has existed.
/// When #165 audited it, adherence was **zero**: no feature package even
/// depended on `ui_tokens`, and there were 40+ literal `SizedBox` gaps and a
/// `maxWidth: 480` copy-pasted into eleven screens.
///
/// So the evidence on this codebase is unambiguous: a written rule with no
/// mechanism does not hold. This is the mechanism. It is deliberately blunt —
/// source-text matching, no analyzer plugin, no new dependency — because it
/// runs inside the existing `melos run test` gate and a rule that runs is
/// worth more than a rule that is elegant.
///
/// ## The allowlist
///
/// [_allowlist] is the escape hatch, and it exists on purpose: without one,
/// the first genuinely-justified literal gets the whole test deleted. Every
/// entry needs a written reason. If you are adding one, the question to answer
/// is "why can this value not come from a token?" — "it is easier" is not an
/// answer, but "this is a 1×1 semantics anchor, not a spacing decision" is.
///
/// ## What this cannot catch
///
/// Regex over source text, not a parse tree. It sees `SizedBox(height: 16)`
/// and not `SizedBox(height: someLocal)` where `someLocal = 16`. That is fine:
/// the goal is to stop the easy, thoughtless literal, not to be a type system.
/// Goldens (#32) cover what things actually look like.
///
/// For the same reason it does not see a heading whose flag is a variable
/// (`Semantics(header: someBool)` with no level), nor one set on a render
/// object's `SemanticsConfiguration`.
void main() {
  final root = _workspaceRoot();

  group('design system enforcement', () {
    late List<_Violation> violations;

    setUpAll(() {
      violations = _scan(root);
    });

    test('no literal spacing, colors, radii or type, and no raw SnackBars, '
        'at call sites', () {
      expect(
        violations,
        isEmpty,
        reason:
            '\n${violations.map((v) => v.describe(root)).join('\n')}\n\n'
            'Each of these should come from a token or a shared helper:\n'
            '  spacing    -> const BgeGap.md() / BgeTokens.of(context).spaceMd\n'
            '  colors     -> Theme.of(context).colorScheme.<role>\n'
            '  radii      -> BgeTokens.of(context).radiusMd\n'
            '  type       -> Theme.of(context).textTheme.<role>\n'
            '  widths     -> BgeTokens.of(context).contentMaxWidth\n'
            '  dialogs    -> showBgeDialog(…)\n'
            '  sheets     -> showBgePopup(…)\n'
            '  snack bars -> messenger.replaceSnackBar(message)\n'
            '  headings   -> BgeHeading(text, headingLevel: n)\n\n'
            'If one is genuinely correct, add it to _allowlist in\n'
            'test/design_system_enforcement_test.dart WITH A REASON.\n',
      );
    });

    // A test for the test. Three review rounds found rules that passed while
    // enforcing less than their documentation claimed — a scanner reporting a
    // clean tree is indistinguishable from one that is looking in the wrong
    // place, so the rules get their own fixtures rather than being trusted.
    //
    // Add a case here whenever a rule changes. "The suite is green" says
    // nothing on its own; these say what green means.
    group('the rules catch what they claim', () {
      const shouldFire = <String, String>{
        // spacing — constructors, the BgeGap escape hatch, and properties
        'SizedBox(height: 16)': 'spacing',
        'EdgeInsets.all(24)': 'spacing',
        'EdgeInsetsDirectional.only(start: 16)': 'spacing',
        'const BgeGap.custom(12)': 'spacing',
        'OverflowBar(spacing: 8)': 'spacing',
        'Column(spacing: 12)': 'spacing',
        'Wrap(runSpacing: 4)': 'spacing',
        // Mixed token-and-literal: the shape a half-finished migration
        // leaves behind, and the one a regex cannot see past.
        'EdgeInsets.fromLTRB(BgeTokens.of(context).spaceMd, 12, 0, 0)':
            'spacing',
        'SizedBox(width: MediaQuery.of(context).size.width, height: 24)':
            'spacing',
        'BoxConstraints(maxWidth: MediaQuery.of(context).size.width, '
                'minWidth: 100)':
            'width',
        // color — every way to name one that is not a scheme role
        'color: Colors.black54': 'color',
        'Color(0xFF2B8FF0)': 'color',
        'Color.fromARGB(255, 1, 2, 3)': 'color',
        'Color.fromRGBO(1, 2, 3, 1)': 'color',
        'Color.from(alpha: 1, red: 1, green: 0, blue: 0)': 'color',
        'CupertinoColors.systemRed': 'color',
        // Transparent is "no tint" only as a surface tint; as a fill it is
        // a literal like any other.
        'color: Colors.transparent': 'color',
        'backgroundColor: Colors.transparent': 'color',
        // type — both shapes, including the one that never says TextStyle
        "TextStyle(fontFamily: 'monospace', fontSize: 12)": 'type',
        // A string's text is blanked before matching, but its quote stays.
        "TextStyle(fontFamily: 'monospace')": 'type',
        'textTheme.bodySmall?.copyWith(fontSize: 12)': 'type',
        'TextStyle(color: Theme.of(context).colorScheme.primary, fontSize: 12)':
            'type',
        // radius / width
        'BorderRadius.circular(12)': 'radius',
        'BoxConstraints(maxWidth: 480)': 'width',
        // snackbar — bare, dotted and cascaded calls all queue, and so does
        // a tear-off once it is called
        'messenger.showSnackBar(SnackBar(content: Text(m)))': 'snackbar',
        'future.then(messenger.showSnackBar)': 'snackbar',
        'final show = messenger.showSnackBar;': 'snackbar',
        'ScaffoldMessenger.of(context)\n'
                '  ..clearSnackBars()\n'
                '  ..showSnackBar(bar)':
            'snackbar',
        'ScaffoldMessenger.of(\n  context,\n).showSnackBar(bar)': 'snackbar',
        'showSnackBar(bar)': 'snackbar',
        // A tappable tile outside `packages/ui` passes the ring's
        // `onFocusChange`, or its focus shows only as a 1.3:1 tint (#758).
        'ListTile(title: Text(t), onTap: open)': 'tile-without-ring',
        'ListTile(\n  onTap: () => open(context),\n  title: Text(t),\n)':
            'tile-without-ring',
        // A long press makes a tile a focus stop as surely as a tap.
        'ListTile(title: Text(t), onLongPress: pick)': 'tile-without-ring',
        // An `onFocusChange` nested in an argument is not the tile's own.
        'ListTile(onTap: f, title: Focus(onFocusChange: g, child: x))':
            'tile-without-ring',
        'CheckboxListTile(value: v, onChanged: set)': 'tile-without-ring',
        'SwitchListTile.adaptive(value: v, onChanged: set)':
            'tile-without-ring',
        'RadioListTile<String>(value: v, title: Text(t))': 'tile-without-ring',
        // A bracket in a string is text: the tile's own arguments run past it.
        "SwitchListTile(title: Text('Hi :)'), onChanged: s)":
            'tile-without-ring',
        '$_urlTileOpen$_urlTileClose': 'tile-without-ring',
        // The shared extended FAB carries the ring (#760).
        'FloatingActionButton.extended(onPressed: f, label: Text(l))':
            'raw-extended-fab',
        // A raw dialog or sheet is unnamed on some platform, and ignores
        // reduced motion; both go through the shared openers (#762).
        'showDialog<bool>(context: c, builder: b)': 'raw-dialog',
        'showModalBottomSheet(context: c, builder: b)': 'raw-modal-sheet',
        // Neither a type argument nor the root-navigator flag excuses one.
        'showModalBottomSheet<void>(builder: (_) => f(x), '
                'useRootNavigator: true)':
            'raw-modal-sheet',
        // A type argument that nests another ends at its own `>>`.
        'showModalBottomSheet<Set<String>>(context: c, builder: b)':
            'raw-modal-sheet',
        'showDialog<Map<String, int>>(context: c, builder: b)': 'raw-dialog',
        // A record or function type has parentheses of its own.
        'showDialog<({bool keep})>(context: c, builder: b)': 'raw-dialog',
        'showDialog<void Function()>(context: c, builder: b)': 'raw-dialog',
        'showModalBottomSheet<(int, String)>(context: c, builder: b)':
            'raw-modal-sheet',
        // Every raw dialog opener, not only `showDialog`.
        'showAdaptiveDialog<bool>(context: c, builder: b)': 'raw-dialog',
        'showGeneralDialog(context: c, pageBuilder: p)': 'raw-dialog',
        'showCupertinoDialog<void>(context: c, builder: b)': 'raw-dialog',
        // A tear-off opens one as surely once it is called.
        'final open = showDialog;': 'raw-dialog',
        'final open = showModalBottomSheet;': 'raw-modal-sheet',
        'future.then((_) => open(showDialog))': 'raw-dialog',
        // A directive hides only its own names, not the call after it.
        "import 'm.dart' hide showDialog;\nfinal open = showDialog;":
            'raw-dialog',
        // An `AlertDialog` names its own route natively, so it passes the
        // same `semanticLabel` as `showBgeDialog` does (#762).
        'AlertDialog(title: t, actions: a)': 'alert-without-label',
        'AlertDialog.adaptive(title: t)': 'alert-without-label',
        // A `semanticLabel` nested in an argument is not the dialog's own.
        'AlertDialog(title: t, content: f(semanticLabel: l))':
            'alert-without-label',
        'AlertDialog(actions: [B(semanticLabel: l)], title: t)':
            'alert-without-label',
        // Nor is one inside a string.
        "AlertDialog(title: Text('semanticLabel: x'))": 'alert-without-label',
        // A literal null is no label at all.
        'AlertDialog(title: t, semanticLabel: null)': 'alert-without-label',
        'AlertDialog(\n  semanticLabel:\n    null,\n  title: t,\n)':
            'alert-without-label',
        // A heading is a `BgeHeading`, or a `BgePage`'s or `BgeShelf`'s own
        // title. A raw one has no level, which iOS and Android need to read
        // it as a heading, or sets one by hand (#1101).
        "Semantics(header: true, child: Text('x'))": 'raw-heading',
        "Semantics(headingLevel: 2, child: Text('x'))": 'raw-heading',
        'Semantics(container: true, headingLevel: 1, child: link)':
            'raw-heading',
        // However `dart format` breaks the flag across lines.
        'Semantics(\n  header:\n    true,\n  child: t,\n)': 'raw-heading',
        // The same node, built from its properties.
        'Semantics.fromProperties(\n'
                '  properties: SemanticsProperties(header: true),\n'
                '  child: t,\n)':
            'raw-heading',
        // A sliver's node takes the same flag and level.
        'SliverSemantics(header: true, sliver: s)': 'raw-heading',
        // A chip passes the shared animation style, or it ignores
        // `MediaQuery.disableAnimations` (#772).
        'FilterChip(label: l, onSelected: f)': 'chip-without-motion',
        'ActionChip.elevated(label: l, onPressed: f)': 'chip-without-motion',
        'Chip(label: l)': 'chip-without-motion',
        'ChoiceChip(label: l, selected: s, onSelected: f)':
            'chip-without-motion',
        'InputChip(label: l, onDeleted: f)': 'chip-without-motion',
        'RawChip(label: l)': 'chip-without-motion',
        'FilterChip.elevated(\n  label: l,\n  onSelected: f,\n)':
            'chip-without-motion',
        // A `chipAnimationStyle` nested in an argument is not the chip's own.
        'FilterChip(label: Builder(builder: (c) => X(chipAnimationStyle: s)))':
            'chip-without-motion',
        // A style that is not the shared one keeps Material's times.
        'FilterChip(label: l, chipAnimationStyle: null, onSelected: f)':
            'chip-without-motion',
        'ActionChip(label: l, chipAnimationStyle: ChipAnimationStyle())':
            'chip-without-motion',
        // Nor does an expression that only starts with the shared one.
        'FilterChip(label: l, chipAnimationStyle: $_style != null ? null : s)':
            'chip-without-motion',
        'FilterChip(label: l, chipAnimationStyle: $_style ?? s)':
            'chip-without-motion',
        // A call after a block comment, or after a string that holds a
        // comment's marks or an interpolation, is still a call.
        '/* a note */ FilterChip(label: l)': 'chip-without-motion',
        "Text('a /* b'), FilterChip(label: l)": 'chip-without-motion',
        r"Text('${f('x')}'), FilterChip(label: l)": 'chip-without-motion',
      };

      const shouldNotFire = <String>[
        // The tokenized forms. If any of these fire, the rule is unusable and
        // the codebase cannot satisfy its own gate.
        'const BgeGap.md()',
        'const BgeGap.sm(axis: Axis.horizontal)',
        'EdgeInsets.all(BgeTokens.of(context).spaceLg)',
        'SizedBox(height: tokens.spaceMd)',
        'OverflowBar(spacing: BgeTokens.of(context).spaceSm)',
        'color: Theme.of(context).colorScheme.primary',
        'Color.lerp(synced, other.synced, t)',
        // "No colour", not a palette value: see the `color` rule.
        'surfaceTintColor: Colors.transparent',
        'BorderRadius.circular(tokens.radiusMd)',
        'BoxConstraints(maxWidth: tokens.contentMaxWidth)',
        // Non-dimensional arguments are none of this rule's business. Reading
        // the whole argument list would report the stroke width here as
        // literal spacing, and a rule that cries wolf gets switched off.
        'SizedBox.square(dimension: t.spaceMd, child: Spinner(strokeWidth: 2))',
        'SizedBox(width: double.infinity, child: FilledButton(onPressed: f))',
        'EdgeInsets.all(tokens.spaceMd)',
        // Zero is "none", not a scale value. There is no token for nothing,
        // and `EdgeInsets.zero` cannot express a single zero side.
        'EdgeInsets.fromLTRB(t.spaceMd, t.spaceSm, t.spaceMd, 0)',
        'BoxConstraints(minHeight: 0)',
        // The one sanctioned type override: a token reference, not a literal.
        'copyWith(fontFamily: BgeTypography.monospaceFamily)',
        'TextStyle(fontSize: size, height: height)',
        // The helper, and the call that only clears. A commented-out raw call
        // is not a call.
        'messenger.replaceSnackBar(message)',
        'messenger.clearSnackBars()',
        '// showSnackBar(SnackBar(content: Text(m)))',
        // A tile with no tap is no focus stop, so it needs no ring (#758).
        'ListTile(title: Text(t), subtitle: Text(s))',
        // The tiles as the ring's builder passes them.
        'ListTile(focusNode: n, onFocusChange: row.onFocusChange, onTap: tap)',
        'CheckboxListTile(\n  value: v,\n  onChanged: s,\n  onFocusChange: f)',
        'RadioListTile<String>(value: v, onFocusChange: row.onFocusChange)',
        // Names that only contain a tile's, and the theme around one.
        'ListTileTheme.merge(shape: shape, child: child)',
        'BgeExtendedFab(onPressed: f, label: l)',
        'FloatingActionButton(onPressed: f, child: icon)',
        // A bracket in a string neither closes the tile's call nor hides
        // the arguments after it.
        "SwitchListTile(title: Text('Hi :)'), onChanged: s, onFocusChange: f)",
        "RadioListTile<String>(value: '(', onFocusChange: f)",
        // A `//` in a string starts no comment, so the string's line keeps
        // the bracket that closes `Text`.
        '$_urlTileOpen      onFocusChange: row.onFocusChange,\n$_urlTileClose',
        // The shared openers, and a doc line that names the raw ones. A
        // comment is not a call.
        'showBgeDialog(context, semanticLabel: l, builder: b)',
        'showBgePopup(context, semanticLabel: l, builder: b)',
        '/// [showDialog] opens one, and leaves the route current',
        '// showModalBottomSheet(context: c, builder: b)',
        // A dialog that passes its own `semanticLabel`, first or last, after
        // an argument that spans lines and nests a call.
        'AlertDialog(semanticLabel: l, title: t)',
        'AlertDialog.adaptive(title: t, semanticLabel: l)',
        'AlertDialog(\n  content: f(\n    a,\n  ),\n  semanticLabel: l,\n)',
        // Names that only contain a dialog's.
        'AlertDialogTheme(data: d, child: c)',
        // A heading through the shared widgets, a page's `header:` that is
        // its banner, and a flag that is off (#1101).
        "BgeHeading('x', headingLevel: 2)",
        "BgeShelf(heading: 'x', headingLevel: 3, children: const [])",
        'BgePage(header: banner, slivers: const [])',
        'Semantics(header: false, child: t)',
        // A level nested in an argument is the child's, not the `Semantics`'
        // own, and a flag or a whole heading in a string is text.
        "Semantics(label: 'x', child: BgeHeading('y', headingLevel: 2))",
        "Text('header: true')",
        "Text('Semantics(header: true)')",
        // A string holds text, not calls, whatever the text says.
        "final example = 'showDialog(context: c, builder: b)';",
        "Text('Opened with showModalBottomSheet(context: c)')",
        'Text("Never call showSnackBar(bar)")',
        "Text('''AlertDialog(title: t)''')",
        "Text('ListTile(title: t, onTap: f)')",
        // A directive names a call without making one.
        "import 'm.dart'\n    hide showDialog, showModalBottomSheet;",
        "export 'src/messenger.dart' hide showSnackBar;",
        // A chip that passes the style, in any constructor (#772).
        'FilterChip(label: l, chipAnimationStyle: $_style, onSelected: f)',
        'ActionChip.elevated(label: l, chipAnimationStyle: $_style)',
        _styledChip,
        // Names that only contain a chip's, and the theme around one.
        'GameFilterChipLabel(name)',
        'ChipTheme(data: d, child: c)',
        'ChipThemeData(color: c)',
        // A chip in prose is not a call.
        '/// [FilterChip]',
        '/// A FilterChip(label: l) with no style',
        // Nor is a chip's name in a string, even one nested in another's
        // interpolation with the same quotes.
        "Text('Pick a FilterChip(s)')",
        r"Text('${format('FilterChip(label: l)')}')",
        // A block comment is not a call either, nested or a doc comment.
        '/* FilterChip(label: l) */',
        '/**\n * A FilterChip(label: l) with no style.\n */',
        '/* a /* FilterChip(label: l) */ ListTile(onTap: f) */',
      ];

      shouldFire.forEach((source, ruleId) {
        test('flags $source', () {
          final hits = _scanSource(source).map((v) => v.rule.id).toSet();
          expect(
            hits,
            contains(ruleId),
            reason: '"$source" must trip the "$ruleId" rule',
          );
        });
      });

      for (final source in shouldNotFire) {
        test('allows $source', () {
          expect(
            _scanSource(source).map((v) => v.rule.id),
            isEmpty,
            reason: '"$source" is the sanctioned form and must be legal',
          );
        });
      }

      // The shared opener builds on the raw route functions, and the alert
      // it opens is the caller's, so these rules end at `packages/ui`.
      for (final source in [
        'showDialog<T>(context: c, builder: b)',
        'showModalBottomSheet(context: c, builder: b)',
        'AlertDialog(title: t)',
      ]) {
        test('allows $source inside packages/ui', () {
          expect(
            _scanSource(
              source,
              path: 'packages/ui/widgets/lib/src/popups/bge_dialog.dart',
            ).map((v) => v.rule.id),
            isEmpty,
            reason: 'the shared popups wrap "$source" themselves',
          );
        });
      }

      // The shared row and the shared FAB are built from the raw controls,
      // so the two rules end at `packages/ui`.
      for (final source in [
        'ListTile(onTap: f)',
        'FloatingActionButton.extended(onPressed: f, label: l)',
      ]) {
        test('allows $source inside packages/ui', () {
          expect(
            _scanSource(
              source,
              path: 'packages/ui/widgets/lib/src/buttons/bge_extended_fab.dart',
            ).map((v) => v.rule.id),
            isEmpty,
            reason: 'the shared widgets wrap "$source" themselves',
          );
        });
      }

      // `BgeHeading` and `BgePage` are built from the raw node, so the heading
      // rule ends at `packages/ui` (#1101).
      test("allows Semantics(header: true, child: Text('x')) inside "
          'packages/ui', () {
        expect(
          _scanSource(
            "Semantics(header: true, child: Text('x'))",
            path: 'packages/ui/widgets/lib/src/x.dart',
          ).map((v) => v.rule.id),
          isEmpty,
          reason: 'the shared heading wraps the raw node itself',
        );
      });

      // A chip has no shared wrapper: every chip passes the style itself, so
      // this rule holds inside `packages/ui` too (#772).
      test('flags a chip without the style inside packages/ui', () {
        expect(
          _scanSource(
            'FilterChip(label: l, onSelected: f)',
            path: 'packages/ui/widgets/lib/src/chips/bge_chip.dart',
          ).map((v) => v.rule.id),
          contains('chip-without-motion'),
        );
      });
    });

    test('the allowlist has not gone stale', () {
      // An allowlist entry that no longer earns its keep is worse than no
      // entry: it silently disables a rule for a whole file, forever, on the
      // strength of a justification that may no longer apply.
      //
      // Checking only that the file still EXISTS is not enough — that was the
      // first version of this test, and it would have happily kept a blanket
      // exemption alive long after the literal it excused was deleted. So each
      // (file, rule) pair is re-run: if the rule no longer fires there, the
      // exemption is dead and must go.
      final stale = <String>[];

      for (final entry in _allowlist.entries) {
        final file = File('$root/${entry.key}');
        if (!file.existsSync()) {
          stale.add('${entry.key} — file no longer exists');
          continue;
        }
        final hits = _scanSource(file.readAsStringSync(), path: entry.key);
        for (final ruleId in entry.value) {
          // Same scanner the real check uses — a staleness test with its own
          // matching logic would drift from the rules it claims to audit.
          final fires = hits.any((v) => v.rule.id == ruleId);
          if (!fires) {
            stale.add(
              '${entry.key} — exempt from "$ruleId", but that rule no longer '
              'fires here',
            );
          }
        }
      }

      expect(
        stale,
        isEmpty,
        reason:
            'Dead allowlist entries — remove them:\n${stale.join('\n')}\n\n'
            'An exemption should disappear along with the code that needed '
            'it, or it quietly becomes a permanent hole.\n',
      );
    });
  });
}

/// The shared chip style, the one value the chip rule accepts (#772).
const _style = 'BgeMotion.chipAnimationStyleOf(context)';

/// A chip that passes the shared style, as `dart format` lays it out (#772).
const _styledChip =
    'FilterChip(\n  label: l,\n'
    '  chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context),\n'
    '  onSelected: f,\n)';

/// Files exempted from specific rules, each with the reason it is exempt.
///
/// Keyed by workspace-relative path; the value lists the exempt rule ids.
/// A tappable tile with a URL in its title, inside a call of its own: the
/// fixtures put the tile's `onFocusChange`, or nothing, between these two.
/// The enclosing call matters. With none, a tile whose `)` is lost runs to
/// the source's end and is skipped, not flagged.
const _urlTileOpen =
    'Column(\n  children: [\n    ListTile(\n      onTap: open,\n'
    "      title: Text('https://example.test'),\n";
const _urlTileClose = '    ),\n  ],\n)';

const Map<String, List<String>> _allowlist = {
  // The generated scheme table: these `Color(0x…)` values ARE the palette
  // every other file consumes through `colorScheme`, so they are definitions
  // rather than call sites.
  'packages/ui/tokens/lib/src/bge_color_schemes.dart': ['color'],
  // The helper itself: the one place the queue is cleared before showing.
  'packages/ui/widgets/lib/src/banners/bge_snack_bars.dart': ['snackbar'],
  // A test fixture, not UI: the banded image's two colours are pixels of a
  // picture a golden draws, and must not follow any theme.
  'packages/testing/support/lib/src/images/image_host.dart': ['color'],
  // Decodes captured pixels into colours; none is a design colour.
  'packages/testing/support/lib/src/widgets/pixels.dart': ['color'],
  // The quick look's linked title is a heading and a link, which
  // `BgeHeading`'s text can't be. iOS and Android hear both from one node;
  // on the web and the desktops a node has one role, so there a heading node
  // holds the link node, as HTML's `<h1><a>` does (#1101, #798).
  'packages/features/catalog/lib/src/quick_look/quick_look_layout.dart': [
    'raw-heading',
  ],
};

// This list started at seven entries covering most of the token package, and
// every removal was forced by the staleness check rather than noticed by
// reading:
//
//   * five were dead on arrival — blanket exemptions for rules that could
//     never have fired in those files;
//   * `bge_text_field.dart` stopped needing one once its 1×1 semantics anchor
//     was given a name instead of being written inline;
//   * `bge_typography.dart` stopped needing one once the `type` rule matched
//     literal values rather than any mention of `fontSize:`/`fontFamily:` —
//     the file names its sizes, so it never wrote a literal to begin with.
//
// The pattern is worth remembering: an exemption was usually a sign the RULE
// was wrong, not that the file was special.

class _Rule {
  const _Rule(this.id, this.pattern, this.message);

  final String id;

  /// Source pattern, or null when the rule is only reachable through
  /// [_scanDimensionalConstructors] — some shapes cannot be matched with a
  /// regex at all, because a nested call truncates `[^)]*`.
  final RegExp? pattern;

  final String message;
}

final List<_Rule> _rules = [
  // Spacing-valued PROPERTIES. Flex, Wrap, OverflowBar and friends take
  // `spacing:`/`runSpacing:`/`gap:` directly, which no constructor pattern
  // sees — an `OverflowBar(spacing: 8)` slipped through on that.
  _Rule(
    'spacing',
    RegExp(
      r'\b(spacing|runSpacing|gap|horizontalSpacing|verticalSpacing):\s*\d',
    ),
    'literal spacing',
  ),
  _Rule(
    'color',
    // Every way to write a colour that is not a scheme role. `Colors.` and
    // `CupertinoColors.` are the platform palettes; `Color(0x…)` and the
    // `Color.fromARGB`/`fromRGBO`/`from` factories are raw channel values.
    // All bypass the scheme, so none responds to theme, high contrast, or a
    // palette swap. `Color.lerp` is deliberately NOT here — it interpolates
    // colours it was given rather than inventing one. `Colors.transparent` is
    // allowed as a `surfaceTintColor` and nowhere else: there it means "no
    // tint", not a colour. Material turns a surface's tint off only for
    // exactly `Colors.transparent` (`ElevationOverlay.applySurfaceTint`);
    // any other colour, even one with alpha 0, is re-tinted, so no scheme
    // role can say it (#802). As a fill, it hides a surface the scheme
    // should be drawing, so it is flagged like any other literal.
    RegExp(
      r'\bColors\.(?!transparent\b)\w+|(?<!surfaceTintColor:\s*)\bColors\.transparent\b|\bCupertinoColors\.\w+|\bColor\(0x|\bColor\.from\w*\(',
    ),
    'literal color',
  ),
  _Rule(
    'radius',
    RegExp(r'(BorderRadius|Radius)\.circular\(\s*\d'),
    'literal radius',
  ),
  // Reached only via `_scanDimensionalConstructors` — `BoxConstraints` takes
  // its widths as arguments that a regex cannot reliably reach past a nested
  // `MediaQuery.of(context)`.
  const _Rule('width', null, 'literal layout width'),
  _Rule(
    'type',
    // Matches the ARGUMENT, not the enclosing constructor. Anchoring on
    // `TextStyle(` missed both of the common shapes: `copyWith(fontSize: 12)`
    // never mentions TextStyle, and in
    // `TextStyle(color: Theme.of(context)…, fontSize: 12)` the `[^)]*` ran
    // out at the `)` of `of(context)` long before reaching the size.
    //
    // Deliberately literal-only — a number for size, a quoted string for
    // family. `fontFamily: BgeTypography.monospaceFamily` is a token
    // reference and must stay legal, or the one sanctioned override becomes
    // impossible to write.
    RegExp(r'''\bfontSize:\s*\d|\bfontFamily:\s*['"]'''),
    'literal type (font size or family)',
  ),
  // Queued bars replay stale outcomes, so every bar goes through
  // `replaceSnackBar`. The pattern catches bare, dotted and cascaded calls,
  // and a tear-off, which queues as surely once it is called.
  _Rule(
    'snackbar',
    RegExp(r'\bshowSnackBar\b'),
    'raw showSnackBar, which queues (#343)',
  ),
  // Reached only via `_scanTilesWithoutRing`, outside `packages/ui`: whether
  // a tile is tappable, and whether it passes `onFocusChange`, are arguments
  // anywhere in a call whose children nest calls of their own.
  const _Rule(
    'tile-without-ring',
    null,
    'tappable list tile outside BgeRowFocusRing (pass its onFocusChange, '
        '#758)',
  ),
  // Reached only via `_scanChipsWithoutMotion`: a chip's
  // `chipAnimationStyle` is an argument anywhere in a call whose children
  // nest calls of their own.
  const _Rule(
    'chip-without-motion',
    null,
    'chip without BgeMotion.chipAnimationStyleOf(context) as its '
        'chipAnimationStyle, which ignores MediaQuery.disableAnimations '
        '(#772)',
  ),
  // Outside `packages/ui` only. `BgeExtendedFab` wraps the raw one in a ring.
  _Rule(
    'raw-extended-fab',
    RegExp(r'\bFloatingActionButton\.extended\s*\('),
    'raw extended FAB, which has no focus ring (use BgeExtendedFab, #760)',
  ),
  // Outside `packages/ui` only, reached only via `_scanRawHeadings`. On
  // Android (checked with TalkBack) and, per the engine source, on iOS, a node
  // is a heading only when it has a level, so a bare `Semantics(header: true)`
  // drops out of a screen reader's headings.
  // `BgeHeading` sets the flag and the level together, and `BgePage` and
  // `BgeShelf` do for their own titles. A level set by hand on a raw
  // `Semantics` is a heading made outside them, so it is flagged too.
  const _Rule(
    'raw-heading',
    null,
    'raw Semantics heading (use BgeHeading, or BgePage/BgeShelf for their '
        'own titles, which set the level, #1101)',
  ),
  // Outside `packages/ui` only. `showBgeDialog` names the route for a screen
  // reader and follows reduced motion; a raw opener, `showDialog` or one of
  // its kin, leaves the web's dialog unnamed and fades in full. The name is
  // enough, as for `showSnackBar`: a call, whatever its type argument holds,
  // and a tear-off, which opens one as surely once it is called.
  _Rule(
    'raw-dialog',
    RegExp(
      r'\b(?:showDialog|showAdaptiveDialog|showGeneralDialog|'
      r'showCupertinoDialog)\b',
    ),
    'raw dialog opener, which leaves the dialog unnamed on the web and '
        'ignores reduced motion (use showBgeDialog, #762)',
  ),
  // Outside `packages/ui` only. A raw sheet has two faults: its route is
  // unnamed on iOS and macOS, and under the shell it can open on the nearest
  // navigator, inside the page area, so the navigation bar or rail beside it
  // stays live, tappable and read out while the sheet is up (#414).
  // `showBgePopup` has both right: it names the route and goes on the root
  // navigator. As for `raw-dialog`, the name is enough.
  _Rule(
    'raw-modal-sheet',
    RegExp(r'\bshowModalBottomSheet\b'),
    'raw showModalBottomSheet, whose route is unnamed on iOS and macOS (use '
        'showBgePopup, #762)',
  ),
  // Outside `packages/ui` only, reached only via `_scanAlertsWithoutLabel`.
  // An `AlertDialog` names its own route natively, "Alert" on Android or its
  // title on macOS, so `showBgeDialog`'s label reaches a screen reader only
  // through the `AlertDialog`'s own `semanticLabel`. Whether it passes one is
  // an argument anywhere in a call whose children nest calls of their own.
  const _Rule(
    'alert-without-label',
    null,
    'AlertDialog without semanticLabel, which leaves its route named "Alert" '
        'or by its title natively (pass the same label as showBgeDialog, #762)',
  ),
];

/// Rules that hold outside `packages/ui` only. The shared widgets there are
/// built from the raw controls these rules flag.
const Set<String> _outsideUiRules = {
  'tile-without-ring',
  'raw-extended-fab',
  'raw-heading',
  'raw-dialog',
  'raw-modal-sheet',
  'alert-without-label',
};

class _Violation {
  _Violation(this.file, this.line, this.rule, this.text);
  final String file;
  final int line;
  final _Rule rule;
  final String text;

  String describe(String root) {
    final normalizedRoot = root.replaceAll(r'\', '/');
    final rel = file.startsWith('$normalizedRoot/')
        ? file.substring(normalizedRoot.length + 1)
        : file;
    return '  $rel:$line — ${rule.message}: ${text.trim()}';
  }
}

List<_Violation> _scan(String root) {
  final violations = <_Violation>[];
  final normalizedRoot = root.replaceAll(r'\', '/');

  // BOTH trees. `apps/` is thin by design — three `main.dart` wrappers of a
  // dozen lines each — but "small" is not "exempt", and an unscanned directory
  // is exactly where the next literal lands, precisely because nobody expects
  // UI code there.
  final roots = [
    Directory('$root/packages'),
    Directory('$root/apps'),
  ].where((d) => d.existsSync());

  // `followLinks: false` matters here: `apps/*/*/flutter/ephemeral/` contains
  // `.plugin_symlinks/` pointing into the pub cache, so following links walks
  // straight into third-party plugin source and reports their literals as ours.
  for (final entity in roots.expand(
    (d) => d.listSync(recursive: true, followLinks: false),
  )) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;

    // Normalized to forward slashes before any path check. Windows is a
    // supported desktop target, and `FileSystemEntity.path` uses backslashes
    // there — so every `/lib/` test below would fail, every file would be
    // skipped, and the suite would report a clean tree while enforcing
    // nothing. A gate that silently passes is worse than no gate.
    final path = entity.path.replaceAll(r'\', '/');
    // Only shipped code. Tests legitimately construct arbitrary sizes to
    // exercise layout, and generated output is not hand-written.
    if (!path.contains('/lib/')) continue;
    if (path.contains('/.dart_tool/')) continue;
    if (path.contains('/l10n/')) continue;
    // Build output and vendored plugin sources are not ours to police.
    if (path.contains('/ephemeral/')) continue;
    if (path.contains('/.plugin_symlinks/')) continue;
    if (path.contains('/build/')) continue;
    if (path.endsWith('.g.dart') || path.endsWith('.freezed.dart')) continue;

    // Also normalized, since `_allowlist` keys are forward-slash paths.
    final rel = path.substring(normalizedRoot.length + 1);
    final exempt = _allowlist[rel] ?? const <String>[];

    violations.addAll(
      _scanSource(
        entity.readAsStringSync(),
        exempt: exempt,
        path: rel,
      ).map((v) => _Violation(path, v.line, v.rule, v.text)),
    );
  }
  return violations;
}

/// Constructors whose arguments are dimensions, and the rule each reports as.
///
/// These cannot be done with a regex. `[^)]*` stops at the FIRST `)`, so a
/// nested token lookup hides everything after it —
/// `EdgeInsets.fromLTRB(BgeTokens.of(context).spaceMd, 12, 0, 0)` passed the
/// gate because the scan ran out at the `)` of `of(context)`. Mixed
/// token-and-literal constructors are exactly the shape a half-finished
/// migration leaves behind, so missing them defeats the point.
const Map<String, String> _dimensionalConstructors = {
  'SizedBox': 'spacing',
  'EdgeInsets': 'spacing',
  'EdgeInsetsDirectional': 'spacing',
  // The escape hatch is only an escape hatch if reaching for it is visible.
  'BgeGap': 'spacing',
  'BoxConstraints': 'width',
};

/// Named arguments of those constructors that carry a dimension.
///
/// Everything else — `child:`, `key:`, `axis:` — is skipped. Without this,
/// `SizedBox.square(dimension: t.spaceMd, child: CircularProgressIndicator(
/// strokeWidth: 2))` would report the stroke width as literal spacing, and a
/// rule that cries wolf gets switched off.
const Set<String> _dimensionalArgs = {
  'width',
  'height',
  'dimension',
  'left',
  'top',
  'right',
  'bottom',
  'start',
  'end',
  'horizontal',
  'vertical',
  'minWidth',
  'maxWidth',
  'minHeight',
  'maxHeight',
};

/// Splits a balanced argument list on top-level commas.
List<String> _topLevelArgs(String args) {
  final out = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < args.length; i++) {
    final string = _stringEnd(args, i);
    if (string != -1) {
      i = string - 1;
      continue;
    }
    final c = args[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (c == ',' && depth == 0) {
      out.add(args.substring(start, i));
      start = i + 1;
    }
  }
  out.add(args.substring(start));
  return out.where((a) => a.trim().isNotEmpty).toList();
}

/// Bare numeric literals — not parts of identifiers, and not hex colours
/// (those are the `color` rule's business).
final _bareNumber = RegExp(r'(?<![\w.$])\d+(?:\.\d+)?');

/// Whether [value] contains a NON-ZERO numeric literal.
///
/// Zero is exempt on purpose: `EdgeInsets.fromLTRB(t.spaceMd, t.spaceSm,
/// t.spaceMd, 0)` and `minHeight: 0` are saying "none", and there is no token
/// for nothing. `EdgeInsets.zero` covers the all-sides case but cannot express
/// a single zero side, so demanding a token here would make correct code
/// unwritable — the fastest way to get an enforcement rule deleted.
bool _hasNonZeroLiteral(String value) =>
    _bareNumber.allMatches(value).any((m) => double.parse(m.group(0)!) != 0);

/// Finds literal dimensions inside [_dimensionalConstructors].
List<_Violation> _scanDimensionalConstructors(String source) {
  final found = <_Violation>[];
  final opener = RegExp(
    r'\b(' + _dimensionalConstructors.keys.join('|') + r')(?:\.\w+)?\s*\(',
  );

  for (final m in opener.allMatches(source)) {
    final ruleId = _dimensionalConstructors[m.group(1)]!;
    final rule = _rules.firstWhere((r) => r.id == ruleId);

    final end = _closingParen(source, m.end - 1);
    if (end == -1) continue;

    for (final arg in _topLevelArgs(source.substring(m.end, end))) {
      final colon = arg.indexOf(':');
      final String value;
      if (colon != -1 &&
          RegExp(r'^\s*\w+\s*$').hasMatch(arg.substring(0, colon))) {
        final name = arg.substring(0, colon).trim();
        if (!_dimensionalArgs.contains(name)) continue;
        value = arg.substring(colon + 1);
      } else {
        // Positional: `EdgeInsets.all(24)`, `BgeGap.custom(12)`.
        value = arg;
      }
      if (_hasNonZeroLiteral(value)) {
        final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
        found.add(_Violation('', line, rule, '${m.group(0)}…${value.trim()}'));
        break;
      }
    }
  }
  return found;
}

/// The index of the `)` that closes the `(` at [open], or -1. Walking to it,
/// rather than to the first `)`, means nested calls cannot truncate a scan,
/// and a bracket in a string literal, `Text('Smileys :)')`, is not counted.
int _closingParen(String source, int open) {
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    final string = _stringEnd(source, i);
    if (string != -1) {
      i = string - 1;
      continue;
    }
    final c = source[i];
    if (c == '(') {
      depth++;
    } else if (c == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// The index just past the string literal that opens at [start], or -1 if
/// none opens there: single or double quotes, tripled or not, raw or not.
///
/// A literal that is not tripled ends at its line's end at the latest. Dart
/// allows no newline in one, so a quote left open by a mistake, or by a
/// literal this scanner misreads, must not run on into the lines after it.
///
/// A `${…}` interpolation is skipped whole, so a string nested in one,
/// `'${f('x')}'`, does not end the literal at its opening quote. Ending there
/// would leave the nested string's text outside both halves, to be read as
/// code.
int _stringEnd(String source, int start) {
  final q = source[start];
  if (q != "'" && q != '"') return -1;
  final raw =
      start > 0 &&
      source[start - 1] == 'r' &&
      (start < 2 || !RegExp(r'[\w$]').hasMatch(source[start - 2]));
  final quote = source.startsWith(q * 3, start) ? q * 3 : q;
  var i = start + quote.length;
  while (i < source.length) {
    final c = source[i];
    if (c == r'\' && !raw) {
      i += 2;
    } else if (!raw && source.startsWith(r'${', i)) {
      i = _interpolationEnd(source, i + 2, singleLine: quote.length == 1);
    } else if (source.startsWith(quote, i)) {
      return i + quote.length;
    } else if (c == '\n' && quote.length == 1) {
      return i;
    } else {
      i++;
    }
  }
  return source.length;
}

/// The index just past the `}` that closes the interpolation whose
/// expression starts at [start], skipping the strings and braces inside it.
///
/// In a literal that is not tripled it stops at the line's end, as the
/// literal itself does, so a misread brace cannot run on into the lines
/// after it.
int _interpolationEnd(String source, int start, {required bool singleLine}) {
  var depth = 0;
  var i = start;
  while (i < source.length) {
    final string = _stringEnd(source, i);
    if (string != -1) {
      i = string;
      continue;
    }
    final c = source[i];
    if (c == '\n' && singleLine) return i;
    if (c == '{') {
      depth++;
    } else if (c == '}') {
      if (depth == 0) return i + 1;
      depth--;
    }
    i++;
  }
  return source.length;
}

/// Finds alerts that don't pass their own `semanticLabel` (#762).
///
/// A bare `AlertDialog` names its route natively, as "Alert" on Android or by
/// its title on macOS, so the name a screen reader gets is the one on the
/// `AlertDialog` itself, equal to `showBgeDialog`'s. The check is only that
/// the alert passes a `semanticLabel` of its own that is not a literal
/// `null`, which is the same as passing none: one nested in an argument,
/// such as a child's, names that child.
List<_Violation> _scanAlertsWithoutLabel(String source) {
  final found = <_Violation>[];
  final rule = _rules.firstWhere((r) => r.id == 'alert-without-label');
  final opener = RegExp(r'\bAlertDialog(?:\.adaptive)?\s*\(');
  final label = RegExp(r'^\s*semanticLabel\s*:\s*([\s\S]*)$');

  for (final m in opener.allMatches(source)) {
    final end = _closingParen(source, m.end - 1);
    if (end == -1) continue;
    final labels = [
      for (final arg in _topLevelArgs(source.substring(m.end, end)))
        ?label.firstMatch(arg)?.group(1)!.trim(),
    ];
    if (labels.any((value) => value != 'null')) continue;
    final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    found.add(_Violation('', line, rule, m.group(0)!));
  }
  return found;
}

/// Finds raw headings: a `Semantics` whose own arguments include
/// `header: true` or a `headingLevel` (#1101).
///
/// Only the call's own arguments count. A `headingLevel` nested in one, such
/// as a child `BgeHeading`'s, is that child's, and `BgePage(header: …)` is
/// the page's banner, not a flag. The flag is compared with its whitespace
/// removed, however `dart format` breaks it. `SliverSemantics` and
/// `SemanticsProperties`, for `Semantics.fromProperties`, take the same two
/// arguments, so they count too.
List<_Violation> _scanRawHeadings(String source) {
  final found = <_Violation>[];
  final rule = _rules.firstWhere((r) => r.id == 'raw-heading');
  final opener = RegExp(
    r'\b(?:Semantics|SliverSemantics|SemanticsProperties)\s*\(',
  );
  final level = RegExp(r'^\s*headingLevel\s*:');
  final space = RegExp(r'\s');

  for (final m in opener.allMatches(source)) {
    final end = _closingParen(source, m.end - 1);
    if (end == -1) continue;
    final heading = _topLevelArgs(source.substring(m.end, end)).any(
      (arg) =>
          arg.replaceAll(space, '') == 'header:true' || level.hasMatch(arg),
    );
    if (!heading) continue;
    final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    found.add(_Violation('', line, rule, m.group(0)!));
  }
  return found;
}

/// Finds tappable list tiles that don't pass `onFocusChange` (#758).
///
/// A tile's only focus cue is its ink's tint, about 1.3:1 from the row at
/// rest. `BgeRowFocusRing` rings it, and hands the tile the `onFocusChange`
/// that shows the ring. The check is only that the tile passes an
/// `onFocusChange`, whatever it is: in practice it comes only from the ring.
/// A `ListTile` is tappable when it has an `onTap` or an `onLongPress`; one
/// with neither is no focus stop. A `CheckboxListTile`, `SwitchListTile` or
/// `RadioListTile` is always one.
List<_Violation> _scanTilesWithoutRing(String source) {
  final found = <_Violation>[];
  final rule = _rules.firstWhere((r) => r.id == 'tile-without-ring');
  final opener = RegExp(
    r'\b(ListTile|CheckboxListTile|SwitchListTile|RadioListTile)'
    r'(?:<[^(]*>)?(?:\.\w+)?\s*\(',
  );
  final named = RegExp(r'^\s*(\w+)\s*:');

  for (final m in opener.allMatches(source)) {
    final end = _closingParen(source, m.end - 1);
    if (end == -1) continue;
    final names = {
      for (final arg in _topLevelArgs(source.substring(m.end, end)))
        ?named.firstMatch(arg)?.group(1),
    };
    final tappable =
        m.group(1) != 'ListTile' ||
        names.contains('onTap') ||
        names.contains('onLongPress');
    if (!tappable || names.contains('onFocusChange')) continue;
    final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    found.add(_Violation('', line, rule, m.group(0)!));
  }
  return found;
}

/// Flags a Material chip constructor whose top-level `chipAnimationStyle:`
/// is missing or is anything but the call `BgeMotion.chipAnimationStyleOf(…)`
/// on its own.
///
/// A chip's select, enable and drawer animations ignore
/// `MediaQuery.disableAnimations` unless the style says otherwise (#772), and
/// any other value, `null` or a hand-built style, keeps Material's times. So
/// does an expression that only starts with the call, such as one that picks
/// `null` after it. The word boundary and the exact names keep
/// `GameFilterChipLabel(`, `ChipTheme(` and `ChipThemeData(` out; `.elevated`
/// and the other named constructors are the chip's own.
List<_Violation> _scanChipsWithoutMotion(String source) {
  final found = <_Violation>[];
  final rule = _rules.firstWhere((r) => r.id == 'chip-without-motion');
  final opener = RegExp(
    r'\b(?:Chip|FilterChip|ChoiceChip|InputChip|ActionChip|RawChip)'
    r'(?:\.\w+)?\s*\(',
  );
  final shared = RegExp(
    r'^\s*chipAnimationStyle\s*:\s*BgeMotion\s*\.\s*chipAnimationStyleOf\s*'
    r'\([^()]*\)\s*$',
  );

  for (final m in opener.allMatches(source)) {
    final end = _closingParen(source, m.end - 1);
    if (end == -1) continue;
    final passes = _topLevelArgs(
      source.substring(m.end, end),
    ).any(shared.hasMatch);
    if (passes) continue;
    final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
    found.add(_Violation('', line, rule, m.group(0)!));
  }
  return found;
}

/// Scans one file's source. Exposed for the allowlist staleness check.
///
/// [path] is the file's workspace-relative path. A file in `packages/ui`
/// skips [_outsideUiRules]; a fixture with no path is held to them.
///
/// Matches against the WHOLE source, not line by line. `dart format` wraps
/// constructors across lines as a matter of course, so a line-based scan never
/// sees the thing it is looking for:
///
/// ```dart
/// style: const TextStyle(
///   fontFamily: 'monospace',   // line-based scan: no `TextStyle(` on this line
///   fontSize: 12,              // and no `fontSize:` on the line that has it
/// ),
/// ```
///
/// That is not a hypothetical — six of the seven original allowlist entries
/// turned out to be exempting rules that could never have fired, because the
/// code they guarded was formatted across lines.
List<_Violation> _scanSource(
  String source, {
  List<String> exempt = const [],
  String path = '',
}) {
  final skipped = {
    ...exempt,
    if (path.startsWith('packages/ui/')) ..._outsideUiRules,
  };
  // Strip comments before matching. Doc comments discuss these values
  // constantly ("no literal colors", "16dp gap"), and a scanner that flags its
  // own documentation gets switched off. Done by blanking the comment rather
  // than deleting the line, so line numbers survive.
  final stripped = _stripComments(source);
  // A rule finds a call by its name, which a string can hold as text:
  // `Text('Use showDialog(…)')` opens nothing. No rule reads a string's text,
  // only its opening quote (`fontFamily: '…'`), so every rule gets the source
  // with every string emptied. A directive's `show` and `hide` lists name a
  // call without making one, so directives go too.
  final calls = _blankDirectives(_blankStrings(stripped));

  final found = <_Violation>[
    for (final v in [
      ..._scanDimensionalConstructors(calls),
      ..._scanAlertsWithoutLabel(calls),
      ..._scanTilesWithoutRing(calls),
      ..._scanChipsWithoutMotion(calls),
      ..._scanRawHeadings(calls),
    ])
      if (!skipped.contains(v.rule.id)) v,
  ];
  for (final rule in _rules) {
    if (skipped.contains(rule.id)) continue;
    final pattern = rule.pattern;
    if (pattern == null) continue;
    for (final match in pattern.allMatches(calls)) {
      final line = '\n'.allMatches(calls.substring(0, match.start)).length + 1;
      found.add(_Violation('', line, rule, match.group(0)!));
    }
  }
  return found;
}

/// [source] with each line comment cut from its `//` to the line's end, and
/// each block comment, nested or not, blanked to spaces.
///
/// A `//` in a string literal is text, `Text('https://…')`. Cutting there
/// would take the string's closing quote and the brackets after it, and a
/// tile's arguments would then run on past its own `)`, so the tile rule
/// would flag a tile that does pass `onFocusChange`. The same holds for a
/// `/*`. A block comment keeps its newlines, so line numbers survive.
String _stripComments(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final string = _stringEnd(source, i);
    if (string != -1) {
      out.write(source.substring(i, string));
      i = string;
    } else if (source.startsWith('//', i)) {
      final eol = source.indexOf('\n', i);
      i = eol == -1 ? source.length : eol;
    } else if (source.startsWith('/*', i)) {
      final end = _blockCommentEnd(source, i);
      out.write(source.substring(i, end).replaceAll(RegExp(r'[^\n]'), ' '));
      i = end;
    } else {
      out.write(source[i]);
      i++;
    }
  }
  return out.toString();
}

/// The index just past the `*/` that closes the block comment opening at
/// [start], or the source's end if none does. Dart's block comments nest.
int _blockCommentEnd(String source, int start) {
  var depth = 0;
  var i = start;
  while (i < source.length) {
    if (source.startsWith('/*', i)) {
      depth++;
      i += 2;
    } else if (source.startsWith('*/', i)) {
      depth--;
      i += 2;
      if (depth == 0) return i;
    } else {
      i++;
    }
  }
  return source.length;
}

/// [source] with the text of each string literal blanked to spaces.
///
/// The quotes stay, so a string is still a string to [_stringEnd], and so do
/// newlines, so line numbers survive. A string's `$` interpolations go with
/// its text: a call is never written inside one.
String _blankStrings(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final string = _stringEnd(source, i);
    if (string == -1) {
      out.write(source[i]);
      i++;
      continue;
    }
    // An unclosed literal ends at its line's end with no closing quote.
    final quote = source.startsWith(source[i] * 3, i) ? 3 : 1;
    final body = i + quote;
    final closed =
        string - quote >= body &&
        source.startsWith(source[i] * quote, string - quote);
    final close = closed ? string - quote : string;
    out
      ..write(source.substring(i, body))
      ..write(source.substring(body, close).replaceAll(RegExp(r'[^\n]'), ' '))
      ..write(source.substring(close, string));
    i = string;
  }
  return out.toString();
}

/// [source] with each import and export directive blanked to spaces.
///
/// `hide showDialog` keeps a raw opener out of a file; it opens nothing. The
/// newlines stay, so line numbers survive. Run it after [_blankStrings]: a
/// blanked URI holds no `;` to end a directive early.
String _blankDirectives(String source) => source.replaceAllMapped(
  RegExp(r'''^[ \t]*(?:import|export)\s+['"][^;]*;''', multiLine: true),
  (m) => m.group(0)!.replaceAll(RegExp(r'[^\n]'), ' '),
);

/// Walks up from the test's working directory to the pub workspace root.
String _workspaceRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 8; i++) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync() &&
        pubspec.readAsStringSync().contains('\nworkspace:')) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  throw StateError(
    'Could not locate the workspace root from ${Directory.current.path}. '
    'This test scans every package, so it needs the root pubspec.',
  );
}
