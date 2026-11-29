import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart' show BgeFocusPark, BgeFocusRing;

/// Gives the focus stop at [words] the keyboard's focus, and says whether the
/// ring around it shows (#758).
///
/// [words] is any widget inside the row, such as its title. The nearest
/// `Focus` above it takes focus, and the highlight mode is forced to the
/// keyboard's, then restored in a tear-down. Expects exactly one
/// [BgeFocusRing] above [words], so a row with none fails here, besides the
/// one each [BgeFocusPark] round the row keeps for itself, which it expects
/// never to show: the row has the focus, not the park. Expects the
/// ring hidden in the frame already built, before the row has focus, so a
/// ring that always shows fails here too. It checks that frame only: the
/// forced highlight mode hasn't rebuilt it yet, so a ring that shows at rest
/// only in the keyboard's mode isn't caught.
Future<bool> keyboardFocusShowsRing(WidgetTester tester, Finder words) async {
  FocusManager.instance.highlightStrategy =
      FocusHighlightStrategy.alwaysTraditional;
  addTearDown(
    () => FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.automatic,
  );

  final rings = find.ancestor(of: words, matching: find.byType(BgeFocusRing));
  final parks = find.ancestor(of: words, matching: find.byType(BgeFocusPark));
  expect(
    rings,
    findsNWidgets(1 + parks.evaluate().length),
    reason: 'the row sits in a ring',
  );
  // The nearest: a park is round the row.
  final ring = rings.first;
  expect(
    _ringDrawn(tester, ring),
    isFalse,
    reason: 'the ring is hidden while the row is at rest',
  );
  _expectOthersHidden(tester, rings);

  Focus.of(tester.element(words)).requestFocus();
  await tester.pump();
  _expectOthersHidden(tester, rings);
  return _ringDrawn(tester, ring);
}

/// Expects every one of [rings] but the nearest hidden.
void _expectOthersHidden(WidgetTester tester, Finder rings) {
  for (var i = 1; i < rings.evaluate().length; i++) {
    expect(
      _ringDrawn(tester, rings.at(i)),
      isFalse,
      reason: "a park's ring shows only for focus the park holds",
    );
  }
}

bool _ringDrawn(WidgetTester tester, Finder ring) {
  // The ring's own outer box comes first in the ring's subtree, ahead of its
  // inner tone's box and of anything the content draws.
  final drawn = tester.widget<DecoratedBox>(
    find.descendant(of: ring, matching: find.byType(DecoratedBox)).first,
  );
  return (drawn.decoration as BoxDecoration).border != null;
}
