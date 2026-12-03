import 'package:flutter/foundation.dart';

/// Stands in for [kIsWeb] in [bgeWebSemantics] while set, so a test, which
/// can't run in a browser, can build the semantics the web gets (#762).
///
/// Set it in a test and reset it to null in that test's `tearDown`.
@visibleForTesting
bool? debugBgeWebSemanticsOverride;

/// Whether to build the semantics only the web engine needs (#762).
///
/// The web engine names a dialog's `dialog` or `alertdialog` element only
/// from that element's own semantics node. A native screen reader would
/// read a name on that node a second time, after the one the dialog's
/// content gives its route. So the name goes there on the web only, and this
/// is the one switch for it: never [kIsWeb] at the call site, which a test
/// can't turn on.
bool get bgeWebSemantics => debugBgeWebSemanticsOverride ?? kIsWeb;
