import 'package:app_shell/src/widgets/leave_after_save.dart';
import 'package:bge_test_support/session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  /// A route pushed over a home page, with the pushed route's context
  /// captured, as a form's way out sees it.
  Future<BuildContext> pumpPushedRoute(WidgetTester tester) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (home) => TextButton(
            onPressed: () => Navigator.of(home).push<void>(
              MaterialPageRoute<void>(
                builder: (route) {
                  captured = route;
                  return const SizedBox();
                },
              ),
            ),
            child: const Text('push'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    return captured;
  }

  testWidgets('leaves while the route is current and the session live', (
    tester,
  ) async {
    final context = await pumpPushedRoute(tester);
    var left = 0;

    leaveIfCurrent(context, FakeSessionLease(), () => left++);

    expect(left, 1);
  });

  testWidgets('stays once the session has ended, though the route is current '
      '(#928)', (tester) async {
    final context = await pumpPushedRoute(tester);
    var left = 0;

    leaveIfCurrent(context, FakeSessionLease(isLive: false), () => left++);

    expect(left, 0);
  });

  testWidgets('stays once the route is no longer current (#465)', (
    tester,
  ) async {
    final context = await pumpPushedRoute(tester);
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
    );
    await tester.pumpAndSettle();
    var left = 0;

    leaveIfCurrent(context, FakeSessionLease(), () => left++);

    expect(left, 0);
  });
}
