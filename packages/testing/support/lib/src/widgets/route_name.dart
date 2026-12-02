import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// The one semantics node that names a route with [label], as a screen
/// reader announces a dialog or a pop-up when it arrives (#762).
///
/// Fails the test when no node names a route with [label], and when more
/// than one does, since a screen reader would then hear the name twice. The
/// failure lists every route name in the tree.
///
/// Walked rather than found with `tester.getSemantics`, which returns the
/// node at or above a widget and can miss a node built deeper in it.
SemanticsData routeNameNode(WidgetTester tester, String label) {
  final names = <String>[];
  final named = <SemanticsData>[];
  void walk(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.namesRoute) {
      names.add(data.label);
      if (data.label == label) named.add(data);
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

  if (named.length != 1) {
    final quoted = names.map((name) => '"$name"').join(', ');
    fail(
      'Expected one node naming a route "$label", found ${named.length}. '
      'The route names in the tree: ${quoted.isEmpty ? 'none' : quoted}.',
    );
  }
  return named.single;
}
