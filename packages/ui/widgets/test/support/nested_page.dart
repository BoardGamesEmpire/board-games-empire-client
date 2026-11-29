import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/ui.dart';

/// What covers a page on a nested navigator, and the navigator it is on
/// (#1012).
enum NestedPageCover {
  rootPopUp('root pop-up'),
  rootPage('root page'),
  nestedDialog('nested dialog'),
  nestedPage('nested page');

  const NestedPageCover(this.label);

  final String label;
}

/// [page] on a navigator of its own, with the observer and the heroes the app
/// gives its shell's.
Widget onNavigator(Widget page) {
  final heroes = HeroController();
  addTearDown(heroes.dispose);
  return HeroControllerScope(
    controller: heroes,
    child: Navigator(
      observers: [BgePopupCoverObserver()],
      onGenerateRoute: (settings) =>
          MaterialPageRoute<void>(settings: settings, builder: (_) => page),
    ),
  );
}

/// [page] on a navigator whose host publishes the route it is in
/// ([BgeOuterRoute]), as each of the app's shells does.
///
/// One navigator below the root one, and two with [deep], as the app's pages
/// are. The hosts are built again as [rebuild] changes, as a shell is at every
/// navigation inside it.
Widget onNestedNavigator(
  Widget page, {
  bool deep = false,
  Listenable? rebuild,
}) {
  Widget host(Widget page) {
    final navigator = onNavigator(page);
    return ListenableBuilder(
      listenable: Listenable.merge([rebuild]),
      builder: (_, _) => BgeOuterRoute(child: navigator),
    );
  }

  return host(deep ? host(page) : page);
}

/// Covers the page [page] is in, and returns a context inside the cover to
/// pop it from. [onClosed] runs as it closes.
Future<BuildContext> coverNestedPage(
  WidgetTester tester,
  NestedPageCover cover, {
  required BuildContext page,
  VoidCallback? onClosed,
}) async {
  late BuildContext above;
  Widget build(BuildContext context) {
    above = context;
    return const Text('above');
  }

  final closed = switch (cover) {
    NestedPageCover.rootPopUp => showBgePopup<void>(
      page,
      semanticLabel: 'above',
      builder: build,
    ),
    NestedPageCover.rootPage => Navigator.of(page, rootNavigator: true).push(
      MaterialPageRoute<void>(builder: build),
    ),
    NestedPageCover.nestedDialog => showDialog<void>(
      context: page,
      useRootNavigator: false,
      builder: build,
    ),
    NestedPageCover.nestedPage => Navigator.of(page).push(
      MaterialPageRoute<void>(builder: build),
    ),
  };
  unawaited(closed.then((_) => onClosed?.call()));
  await tester.pumpAndSettle();
  return above;
}

/// The node of the [BgeFocusHandoff] around [item].
FocusNode handoffNodeOf(WidgetTester tester, Finder item) => tester
    .widget<Focus>(
      find
          .ancestor(
            of: item,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Focus &&
                  widget.focusNode?.debugLabel == 'BgeFocusHandoff',
            ),
          )
          .first,
    )
    .focusNode!;
