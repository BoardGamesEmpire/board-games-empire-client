/// Widget-test helpers that cannot live in any one package's `test/` tree:
/// the render-surface sizing every screen suite needs (#213), the
/// `scrollChildCount` semantics walk (#257), the scroll-viewport geometry
/// the reveal assertions are written against (#354), the display typeface a
/// title's fit is measured in (#710), the accessibility audit, the scrolling
/// its below-the-fold calls arrange, and the keyboard-traversal helpers every
/// screen suite calls (#50), and the hosting, mouse-drag and copy helpers
/// that render a screen under the app's text-selection region (#338), the
/// lookup of the node that names a dialog's or a pop-up's route (#762), the
/// keyboard walks and whole-word check the invite lists' suites share (#475,
/// #741), and the lookup of the node that is a heading at a level (#1101).
///
/// Needs `flutter_test`, which is why it is a separate library from
/// `network.dart` (#354).
library;

// One cell's body is for the package's own test, which watches a cell fail.
export 'src/widgets/accessibility_audit.dart' hide runAuditCell;
export 'src/widgets/audit_scroll.dart';
export 'src/widgets/focus_ring.dart';
export 'src/widgets/focus_walk.dart';
export 'src/widgets/fonts.dart';
export 'src/widgets/heading.dart';
export 'src/widgets/keyboard_traversal.dart';
export 'src/widgets/pixels.dart';
export 'src/widgets/route_name.dart';
export 'src/widgets/scroll_geometry.dart';
export 'src/widgets/selection_region.dart';
export 'src/widgets/semantics.dart';
export 'src/widgets/viewport.dart';
export 'src/widgets/whole_words.dart';
