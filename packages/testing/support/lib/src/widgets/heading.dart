import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every heading node in the tree: each with a `headingLevel` above 0 or the
/// header flag, in the order the tree is walked (#1101).
///
/// A header with no level is in the list with `headingLevel` 0, so a test that
/// wants only the nodes a screen reader navigates as headings filters on
/// `headingLevel > 0`. Walked rather than found with `tester.getSemantics`,
/// which returns the node at or above a widget and can miss a node built
/// deeper in it.
///
/// A node merged into its parent is left out, though its children are still
/// walked: a screen reader doesn't stop on it, and the parent it merges into
/// already carries its header flag and level.
List<SemanticsData> headingNodes(WidgetTester tester) {
  final headings = <SemanticsData>[];
  void walk(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (!node.isMergedIntoParent &&
        (data.headingLevel > 0 || data.flagsCollection.isHeader)) {
      headings.add(data);
    }
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  tester.binding.rootPipelineOwner.visitChildren((owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) walk(root);
  });
  return headings;
}

/// The one semantics node that is a heading with [label]. On Android (checked
/// with TalkBack) and, per the engine source, on iOS, a node is a heading only
/// with a `headingLevel` above 0, which `header: true` alone doesn't give
/// (#931, #1101).
///
/// With [level], only a heading at that level counts, which tells apart two
/// headings that say the same words, such as a page's title in the app bar at
/// 1 and again in its body at 2. Fails the test when no node matches, and when
/// more than one does. The failure lists every heading in the tree as
/// `"label" (level n)`, and a header with no level shows as level 0.
SemanticsData headingNode(WidgetTester tester, String label, {int? level}) {
  final headings = headingNodes(tester);
  final matching = [
    for (final data in headings)
      if (data.label == label &&
          data.headingLevel > 0 &&
          (level == null || data.headingLevel == level))
        data,
  ];

  if (matching.length != 1) {
    final wanted = level == null ? '' : ' at level $level';
    final listing = headings
        .map((data) => '"${data.label}" (level ${data.headingLevel})')
        .join(', ');
    fail(
      'Expected one heading "$label"$wanted, found ${matching.length}. '
      'The headings in the tree: ${headings.isEmpty ? 'none' : listing}.',
    );
  }
  return matching.single;
}
