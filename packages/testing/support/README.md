# bge_test_support

Shared test helpers that cannot live in any one package's `test/` tree, because
a `test/` directory is not importable across packages even when a path
dependency already exists.

Created by **#354**, absorbing **#213** and **#257** — three issues that each
resolved to this same package.

## Several entry points, one package

```dart
import 'package:bge_test_support/network.dart';         // needs only dio
import 'package:bge_test_support/widgets.dart';         // needs flutter_test + the theme
import 'package:bge_test_support/images.dart';          // needs flutter_test + dart:io
import 'package:bge_test_support/platform_fonts.dart';  // needs flutter_test + dart:io
```

`images.dart` came later (#42), and `platform_fonts.dart` later still (#475).
Both stay out of `widgets.dart` because they need `dart:io`, which a browser
suite can't import.

They are separate **libraries**, not separate **packages**. pub resolves
dependencies per package, not per library, so a second package would not have
isolated anything — both `dio_network` and `web_network` already declare
`flutter` as a regular dependency and `flutter_test` as a dev one.

What the split does buy is an honest import surface, and a future split that
stays mechanical: if a genuinely pure-Dart consumer ever appears
(`network_interface` is the only candidate), move `network.dart` plus its
`src/` into its own package and consumers change one import line.

Add it as a **dev dependency**:

```yaml
dev_dependencies:
  bge_test_support:
    path: ../../testing/support
```

## `network.dart`

Real `Dio` instances whose transport is swapped for a canned one, so a suite
exercises Dio's own body pipeline — transformer, cast, `assureDioException` —
rather than a `MockDio` that stubs `Dio.get`/`Dio.post` and therefore passes
against the very bug it is meant to catch.

| Helper | Use |
|---|---|
| `cannedDio(body:, statusCode:, contentType:, permissiveStatus:)` | One canned answer for every request |
| `routingDio(byPathSuffix, permissiveStatus:)` | A different answer per request path |
| `unreachableDio(type)` | A fresh `Dio` that always fails with no response |
| `FailingAdapter(type, error:)` | The same failure, installable on a `Dio` you did not construct |
| `ScriptedServer` | A recording, routable fake transport for root-level tests; it can hold and drop answers |
| `ScriptedResponse(body, status:, headers:)` | The answer a `ScriptedServer` route returns |
| `RecordedRequest` | One request as the server saw it: method, path, query, headers, data |

**`permissiveStatus` means the same thing on both** and defaults to `true`:
Dio hands every status back as a `Response` rather than throwing. Pass `false`
for Dio's default, where a non-2xx throws `DioException.badResponse` with the
response attached. The two copies this package replaced disagreed on that
default, which is why it is spelled out here.

## `widgets.dart`

| Helper | Use |
|---|---|
| `useViewSize(tester, size)` | Size the render surface, teardown included |
| `hostAtSize(tester, child, size:, textScale:, platform:, builder:)` | The above, plus a `BgeTheme` host; `platform:` sets the theme's platform, `builder:` goes to `MaterialApp.builder` |
| `hostUnderSelectionRegion(tester, child, size:, textScale:)` | A screen as a desktop user meets it: `hostAtSize` on macOS, under the app's own selection region |
| `pointerPlatformTheme(platform:)` | The `BgeTheme` on a pointer platform (macOS by default), so a suite's own `MaterialApp` gets the region |
| `underSelectionRegion` | A `MaterialApp.builder` that puts `BgeSelectionRegion` where `BgeApp` does, above the Navigator |
| `mouseDrag(tester, from, to, steps:)` | A mouse drag in even steps, as a desktop user selects or scrolls |
| `captureClipboardCopies()` | The live list of every text a copy puts on the clipboard, teardown included |
| `sendCopyShortcut(tester)` | Control+C, then a pump |
| `scrollChildCountOnScrollingNode(tester, scrollActions:)` | The "item 3 of 9" count, off the node that really scrolls |
| `scrollViewportOf(tester)` / `pageScrollOf(tester)` | The page's scroll viewport / its state |
| `topInViewport(tester, target)` | A widget's top edge in the viewport's own space |
| `tabToButton(tester, control, backwards:)` | Tab, or Shift+Tab, until the button `control` holds focus |
| `focusNodeOfButton(tester, control)` | The focus node of a button that draws a `Text` |
| `pressKeyAndPump(tester, key)` / `pumpFocusHandOff(tester)` | A key and its frame / the frames a landed action's focus hand-off takes (#741) |
| `tabUntilFocusWithin(tester, target)` / `focusIsWithin(target)` | Tab until focus is on or inside `target` / whether it is |
| `pressKeyAndSettle(tester, key)` | A key, a settle, and one more frame, for a menu item that acts after a frame |
| `expectWholeWords(tester, finder)` | A label wraps between words, never inside one (#475) |

Three things worth knowing before reaching past these:

**Size goes on the view, not in a `MediaQuery`.** `MediaQueryData.size` is
metadata and constrains nothing, so a widget under `MediaQuery(size: …)` still
lays out against the 800x600 default. Text *scale* is the opposite — an
ancestor `MediaQuery` is effective for it.

**The teardown is not optional.** `tester.view` lives on the singleton binding
and `TestWidgetsFlutterBinding.reset()` does not restore it, so a missing reset
leaks into every later test in the file. `useViewSize` owns it, so no call site
can forget it.

**Assert a position, not a boolean.** `topInViewport` returns a signed offset
because a widget scrolled out of view is still in the tree with a *negative*
top edge — invisible to `findsOneWidget`, which is the bug in #209. A
predicate of the form "is it on screen" restates the widget's own guard and so
cannot fail for any implementation satisfying it.

## `platform_fonts.dart`

| Helper | Use |
|---|---|
| `loadPlatformLabelFont()` | Load Roboto from the Flutter SDK's Material fonts, in `setUpAll`, so `expectWholeWords` measures a label at a phone's width |

A loaded font stays for the rest of the file, so keep such tests in a file of
their own.

## `images.dart`

The test binding answers every HTTP request with a 400, so a network image
never loads in a widget test unless something serves it.

| Helper | Use |
|---|---|
| `servingImages(png, body)` | Answer every image request with `png` while `body` runs |
| `solidPng(width, height)` | A PNG of that size, inside `tester.runAsync` |
| `pumpUntilDecoded(tester, finder)` | Pump until an image under `finder` decodes; returns its decoded size |

`servingImages` sets Flutter's `debugNetworkImageHttpClientProvider` and puts it
back, and clears the image cache, before it returns: the binding fails a test
that leaves the hook set, and a cached image would answer the next test.
