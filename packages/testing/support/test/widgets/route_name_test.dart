import 'package:bge_test_support/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A node that names a route with [label], as a pop-up's or an alert's
/// does.
Widget _routeName(String label) => Semantics(
  container: true,
  scopesRoute: true,
  namesRoute: true,
  explicitChildNodes: true,
  label: label,
  child: const SizedBox.square(dimension: 10),
);

Future<void> _pump(WidgetTester tester, List<Widget> children) =>
    tester.pumpWidget(MaterialApp(home: Column(children: children)));

void main() {
  group('routeNameNode', () {
    testWidgets('returns the one node that names a route with the label', (
      tester,
    ) async {
      await _pump(tester, [_routeName('Filters'), _routeName('Sort')]);

      final data = routeNameNode(tester, 'Filters');

      expect(data.label, 'Filters');
      expect(data.flagsCollection.namesRoute, isTrue);
    });

    testWidgets('fails when no node names a route with the label, and says '
        'which names there are', (tester) async {
      await _pump(tester, [_routeName('Sort')]);

      expect(
        () => routeNameNode(tester, 'Filters'),
        throwsA(
          isA<TestFailure>().having(
            (failure) => failure.message,
            'message',
            allOf(contains('"Filters"'), contains('"Sort"')),
          ),
        ),
      );
    });

    // A screen reader would hear the name twice.
    testWidgets('fails when two nodes name a route with the label', (
      tester,
    ) async {
      await _pump(tester, [_routeName('Filters'), _routeName('Filters')]);

      expect(
        () => routeNameNode(tester, 'Filters'),
        throwsA(isA<TestFailure>()),
      );
    });

    testWidgets('a node with the label that names no route is not counted', (
      tester,
    ) async {
      await _pump(tester, [
        Semantics(
          container: true,
          label: 'Filters',
          child: const SizedBox.square(dimension: 10),
        ),
        _routeName('Filters'),
      ]);

      expect(
        routeNameNode(tester, 'Filters').flagsCollection.namesRoute,
        isTrue,
      );
    });
  });
}
