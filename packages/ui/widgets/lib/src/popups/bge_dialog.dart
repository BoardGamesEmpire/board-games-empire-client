import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:ui/src/popups/bge_web_semantics.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// Opens [builder]'s alert as `showDialog` does, named for a screen reader
/// on every platform, the web's `alertdialog` element included, and with no
/// fade under reduced motion (#762, #1096).
///
/// **[builder] returns an [AlertDialog] whose own `semanticLabel` is
/// [semanticLabel]**, the string its title shows. [semanticLabel] is read
/// once, as the dialog opens, so a title that could change while it is open
/// is worked out once too and passed to both. Natively that names the
/// dialog's route once, from a node inside the dialog that a screen reader
/// announces as the dialog arrives and doesn't stop on as it reads the
/// dialog through. Nothing here can do it instead. An `AlertDialog` with no
/// `semanticLabel` names its route itself: "Alert", from
/// `MaterialLocalizations.alertDialogLabel`, on Android, Linux, Windows and
/// Fuchsia, which Android announces in place of any other name; by its title
/// on macOS; and not at all on iOS. A name added around it can't take those
/// away. Debug builds check this after the dialog's first frame, and report
/// a [FlutterError] when the [AlertDialog] is missing or its label differs.
///
/// **On the web [semanticLabel] names the `alertdialog` element too**
/// ([bgeWebSemantics]). The web engine gives a dialog's element a name only
/// from that element's own node, and the alert's label is on a node inside
/// it. Natively a name on that node would be one more stop that reads the
/// label before the title, so it goes there on the web only. The alert's
/// own node keeps its label, which the web engine puts on an element inside
/// the dialog's, so a browser may read the name twice. No browser has
/// checked (#482).
///
/// **It goes on the root navigator**, as `showDialog` puts a dialog, so its
/// barrier covers the navigation shell's bar or rail as well as the page
/// (#414). Its barrier, its barrier's label, its width under the app's
/// dialog theme and Tab staying inside it are `showDialog`'s too.
///
/// **Under reduced motion it opens and closes with no fade** (#1096), as
/// `BgeMotion` reads the setting: as it opens, and again whenever the
/// setting changes while it is open, so the close follows the setting it
/// has as it runs. Otherwise it fades in and out as `showDialog`'s does.
///
/// [barrierDismissible] is `showDialog`'s: false keeps a barrier tap from
/// closing it.
Future<T?> showBgeDialog<T>(
  BuildContext context, {
  required String semanticLabel,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  assert(
    debugCheckHasMaterialLocalizations(context),
    'showBgeDialog needs MaterialLocalizations above context',
  );
  assert(
    semanticLabel.trim().isNotEmpty,
    'semanticLabel is the title the dialog shows, and names it',
  );
  final navigator = Navigator.of(context, rootNavigator: true);

  // Not a container: it joins the node `Dialog` gives its role, which the
  // alert's own label sits under.
  Widget namedOnTheWeb(BuildContext context) => Semantics(
    namesRoute: true,
    label: semanticLabel,
    child: builder(context),
  );

  var pageBuilder = bgeWebSemantics ? namedOnTheWeb : builder;
  // Debug builds check the contract above once, after the dialog's first
  // frame. A post-frame callback asks for no frame of its own.
  assert(() {
    final build = pageBuilder;
    var checking = false;
    pageBuilder = (context) {
      if (!checking) {
        checking = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) _debugCheckAlertLabel(context, semanticLabel);
        }, debugLabel: 'showBgeDialog.checkAlertLabel');
      }
      return build(context);
    };
    return true;
  }(), "registers the debug check of the AlertDialog's semanticLabel");

  return navigator.push<T>(
    _BgeDialogRoute<T>(
      context: context,
      builder: pageBuilder,
      // A Theme set between the root navigator and [context] would not reach
      // a route on the root navigator. Captured, the dialog keeps it.
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      // As `showDialog` takes it; else [DialogRoute]'s own.
      themeBarrierColor:
          DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor,
      reduceMotion: BgeMotion.reduceMotionOf(context),
    ),
  );
}

/// Throws unless the first [AlertDialog] under [context] has
/// [semanticLabel] as its own, as [showBgeDialog] asks of its builder (#762).
/// Debug builds only.
void _debugCheckAlertLabel(BuildContext context, String semanticLabel) {
  AlertDialog? alert;
  void visit(Element element) {
    if (alert != null) return;
    final widget = element.widget;
    if (widget is AlertDialog) {
      alert = widget;
    } else {
      element.visitChildren(visit);
    }
  }

  context.visitChildElements(visit);
  final found = alert;
  if (found != null && found.semanticLabel == semanticLabel) return;
  throw FlutterError.fromParts([
    ErrorSummary(
      "showBgeDialog's builder must return an AlertDialog whose own "
      "semanticLabel is showBgeDialog's.",
    ),
    ErrorDescription(switch (found) {
      null =>
        'showBgeDialog was given semanticLabel "$semanticLabel", but its '
            'builder built no AlertDialog.',
      AlertDialog(semanticLabel: null) =>
        'showBgeDialog was given semanticLabel "$semanticLabel", but the '
            'AlertDialog its builder built has no semanticLabel.',
      AlertDialog(semanticLabel: final String label) =>
        'showBgeDialog was given semanticLabel "$semanticLabel", but the '
            'AlertDialog its builder built has semanticLabel "$label".',
    }),
    ErrorHint(
      "Pass the string the dialog's title shows as both. Natively the "
      "AlertDialog's label is what names the dialog for a screen reader.",
    ),
  ]);
}

/// [showBgeDialog]'s route: `showDialog`'s, whose times follow reduced
/// motion for as long as it is open (#1096).
///
/// `showDialog` takes its times once, as it opens, and its route asks for
/// them only then. So this is a [DialogRoute] of its own, whose page keeps
/// the route's times, and the controller that runs them, in step with the
/// setting: a change made while the dialog is open governs its close. An
/// entrance or exit already under way keeps the time it started with.
class _BgeDialogRoute<T> extends DialogRoute<T> {
  _BgeDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required super.barrierDismissible,
    required this._themeBarrierColor,
    required this._reduceMotion,
  }) : // As `showDialog` has it: Tab stays inside the dialog.
       super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final Color? _themeBarrierColor;

  /// Whether the OS asked for reduced motion, as the page last read it.
  bool _reduceMotion;

  @override
  Color? get barrierColor => _themeBarrierColor ?? super.barrierColor;

  /// No time under reduced motion; [DialogRoute]'s otherwise.
  @override
  Duration get transitionDuration =>
      _reduceMotion ? Duration.zero : super.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _reduceMotion ? Duration.zero : super.reverseTransitionDuration;

  /// Sets the route's times, and its controller's, to follow
  /// [reduceMotion], which the page reads from where the dialog is drawn.
  void _followReducedMotion(bool reduceMotion) {
    if (reduceMotion == _reduceMotion) return;
    _reduceMotion = reduceMotion;
    controller!
      ..duration = transitionDuration
      ..reverseDuration = reverseTransitionDuration;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => _FollowsReducedMotion<T>(
    route: this,
    child: super.buildPage(context, animation, secondaryAnimation),
  );
}

/// Tells [route] whether reduced motion holds where it is drawn, as it is
/// first built and each time the setting changes. It adds nothing to the
/// tree, and its [child] isn't built again for a change.
class _FollowsReducedMotion<T> extends StatefulWidget {
  const _FollowsReducedMotion({required this.route, required this.child});

  final _BgeDialogRoute<T> route;
  final Widget child;

  @override
  State<_FollowsReducedMotion<T>> createState() =>
      _FollowsReducedMotionState<T>();
}

class _FollowsReducedMotionState<T> extends State<_FollowsReducedMotion<T>> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.route._followReducedMotion(BgeMotion.reduceMotionOf(context));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
