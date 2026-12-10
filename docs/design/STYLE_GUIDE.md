# Board Games Empire — Style Guide

The visual and interaction rules for the client. Companion to
[`packages/ui/tokens/README.md`](../../packages/ui/tokens/README.md) (which
documents the token package's API) — this document covers *what the app should
look like and why*.

> **The one rule that matters:** no literal colors, spacing, radii, or type
> sizes at call sites. Everything comes from a token. This is enforced by
> `packages/ui/tokens/test/design_system_enforcement_test.dart`, which runs in
> `melos run test` — not by reviewer vigilance, because that was tried and
> adherence reached zero (#165).

---

## 1. Identity — "storm over walnut"

Dark, warm, and electric. The surfaces are walnut in shadow — the table the
games sit on. The accents are the storm above it: an electric blue strike, a
violet cast, and a rare ember.

**Neither mode is the reference.** Light and dark are held to the same bar:
the same contrast, the same separation between surfaces, and the same
rendered review (#940). The palette was authored dark-first and light is
derived to match it, the opposite of the placeholder palette it replaced;
that is how it was made, not a rank.

### Roles and their discipline

| Role | Hue | Use it for | Never |
| --- | --- | --- | --- |
| `primary` | Electric blue | Primary actions, focus, links, the active state | Decoration |
| `secondary` | Storm violet | Supporting components, chips, low-emphasis containers | Anything urgent |
| `tertiary` | Ember | **Rare** high-attention accents — badges, "new", "pending" | Warnings that are really errors |
| `error` | Crimson | Failures the user must act on | Emphasis |

Chips are `secondary` unless they show the active state, which is `primary`'s:
the game detail page's ownership chips are filled in `primary` where the user
owns the game, and outlined in it where they don't (#708).

Ember is `tertiary` rather than `secondary` **on purpose**: M3 treats tertiary
as the rare contrasting accent, so keeping ember there keeps it sparse, and
sparse is what keeps it from being confused with `error`.

### The one weak point, and its three defenses

Ember and crimson are both warm and both mid-luminance. The first draft of this
palette had them 43° apart in OKLCH hue and they read as the same color at a
glance. Three things guard it now:

1. **Hue separation.** They sit ~54° apart, asserted by
   `bge_color_schemes_test.dart` against `Oklch.minAccentSeparation`.
2. **Scarcity.** Ember is the tertiary role, so it appears rarely.
3. **The icon rule** (below), which is the only one that helps a user with a
   color-vision deficiency.

### Never convey meaning by color alone

Pair every color-carried meaning with an icon, text, or a shape change. This
is the project's answer to color-vision deficiency — there are no per-CVD
palettes, by decision. `BgeStatusColors.iconFor` exists so the pairing is
easier to do than to skip.

A coloured dot is **not** a status indicator here.

### How the palette is produced

`BgeColorSchemes` is **generated**, not hand-picked. `tool/derive_palette.dart`
fixes each role's OKLCH hue and chroma — those carry the identity — and solves
its lightness numerically for an exact contrast target.

```bash
dart tool/derive_palette.dart          # verify, print the report
dart -Demit=true tool/derive_palette.dart \
  > packages/ui/tokens/lib/src/bge_color_schemes.dart
```

Both need a resolved workspace; emit verifies first and writes nothing if a
check fails. CI runs the first form on every PR. The hue threshold it checks
is the one `Oklch` exposes — both read
`packages/ui/tokens/lib/palette_math.dart`.

Two things about that script are easy to get wrong later:

- **Accents target barely above the 4.5:1 floor deliberately.** Raising the
  target to "improve" contrast pushes them lighter, which desaturates them, and
  the electric blue stops being electric.
- **`onSurface` is solved against the hardest member of the surface family**,
  not against `surface`. Text sits on containers too. Solving against the bare
  surface leaves the top containers failing while the authored-pair test still
  reports green — which is exactly what happened on the first pass.

---

## 2. Typography — two families

| Roles | Family | Why |
| --- | --- | --- |
| display, headline, title | **Fraunces** (bundled, variable, OFL) | Carries the identity. A UI built entirely from the system face reads as anonymous and looks different on each of the three platforms. |
| body, label | **Platform face** (SF, Roboto, Segoe) | Carries the *reading*. Hinted for the platform, ships glyphs for every locale the OS supports, and is what the user's accessibility settings were tuned around. |

This **amends** #32's original "zero font assets" decision. The privacy
reasoning behind it is untouched: the font is bundled in the binary, so there is
no network fetch and no third party. The cost is ~360KB of binary size. The
"never fetch a font at runtime" half of that decision still holds absolutely.

### Every variable axis must be set explicitly

Fraunces' own `fvar` defaults are **opsz=9, wght=900, WONK=1** — small-text
letterforms, black weight, wonky alternates on. An unspecified axis is not
neutral; it silently takes those, and nothing errors. `BgeTypography` pins all
four, and `bge_theme_test.dart` asserts it.

- **`wght`** from the axis, not `TextStyle.fontWeight` — synthetic bolding of a
  variable font is inconsistent across platforms.
- **`opsz`** from `BgeTypography.opticalSizeFor(size)`. This is the reason a
  variable serif is worth bundling at all: the same family draws a 57px title
  and a 14px label as genuinely different shapes rather than one outline scaled.
  Left at its default, a display heading renders in letterforms drawn for 9pt
  body copy.

Every role carries a **line height and tracking**, not just a size. Tracking
goes negative at display sizes (large serif text set at default tracking reads
as gappy) and positive at label sizes (small text needs air).

**Monospace** is available via `BgeTypography.monospaceFamily` for content whose
alignment carries information — stack traces, IDs meant to be compared. Apply it
as an override on a scale role, never as a whole style.

---

## 3. Spacing, shape, layout

The scale is `4 / 8 / 16 / 24 / 32 / 48`. **There is no 12** — that was decided
in #165 and the two call sites that wanted one were snapped to 8.

| Step | Token | Use |
| --- | --- | --- |
| 4 | `spaceXs` | Label to its own helper text |
| 8 | `spaceSm` | **Intra**-control: spinner to label, icon to text |
| 16 | `spaceMd` | **Inter**-control: field to field |
| 24 | `spaceLg` | Section break: last field to submit |
| 32 / 48 | `spaceXl` / `spaceXxl` | Major separation |

The 8-beside-16 relationship is the point: an 8dp gap inside a control next to a
16dp gap between controls reads as deliberate hierarchy.

### Writing spacing

```dart
const BgeGap.md()                        // vertical, in a Column
const BgeGap.sm(axis: Axis.horizontal)   // horizontal, in a Row
BgeTokens.of(context).spaceLg            // when you need the number
```

`BgeGap` is shorter to type than the literal it replaces. That is not a
coincidence — a rule whose correct form is longer than the wrong one loses to
whoever is trying to finish a screen.

`BgeTokens.of(context)` falls back to `BgeTokens.standard` when no theme
provides the extension, so a widget test pumping a bare `MaterialApp` works
without a tokenized harness.

### Layout

- `contentMaxWidth` (480) — the reading measure, for forms and prose. Applied
  by `BgePage` as its default. Desktop and browser are first-class targets; an
  unconstrained form stretches across a 27" monitor and puts a label a forearm
  from its input.
- `paneMaxWidth` (840) — the list/pane measure, via
  `BgePage(width: BgePageWidth.pane)`. A settings row is a label plus a
  trailing control, not a line of prose, so it reads badly squeezed to 480 —
  but it is still capped, because nothing stretches to the monitor. A surface
  that mixes rows *with* prose keeps 480: the prose decides, which is why
  `FeedbackReviewScreen` takes the reading measure and `SettingsScreen` does
  not.
- `wideMaxWidth` (1200) — for a list surface that sets its rows side by side
  at `expanded`, via `BgePage(width: BgePageWidth.wide)`. Two rows to a line
  get about 590 each, and it is still capped: on a 2560 monitor the content
  stops short of the edges. The window class decides that the rows go two to
  a line; the measure only gives them the room. The whole page takes it: its
  header and its footer, a tab bar, and the list's own header above the
  rows. Only content that sets nothing side by side, such as another tab's,
  keeps the measure it would have had, centred within this one, so switching
  between that tab and the rows' tab moves nothing the two share, such as
  the tab bar.
- Dialogs take `contentMaxWidth` too, from the theme. `BgeTheme` caps every
  dialog at the reading measure, so a `showBgeDialog` call site sets no width
  of its own. A dialog is a title, a sentence or two and its buttons: prose,
  so the prose decides. Left to Flutter, a dialog may grow to the window minus
  40dp insets, up to 2480 on a 2560 monitor. Bottom sheets keep Flutter's own
  640 cap. The cap reaches Flutter's pickers too. The date and time pickers
  narrow and stay dialogs: in a landscape window the date picker goes from 496
  to 480 and the time picker from 572, and neither overflows. The calendar form
  of `showDateRangePicker` is the exception. Flutter builds it as a plain
  `Dialog` sized to the whole window with no insets, so wherever the window is
  wider than 480, a phone held landscape included, the cap turns a full-screen
  picker into a full-height 480 strip. A range picker lifts the cap in its
  `builder`, by wrapping the child in a `DialogTheme` whose constraints are
  `const BoxConstraints()`. The app has no picker yet, so check the first one
  against this. An alert opens through `showBgeDialog`, never a raw
  `showDialog`, and its `AlertDialog` passes the same `semanticLabel` as the
  call: the title it shows, worked out once as it opens. That names it to a
  screen reader on every platform, once natively. On the web the
  `alertdialog` element carries the name, and the alert's own node inside it
  keeps it too, so a browser may read it twice; none has checked yet (#482).
  It doesn't fade under reduced motion (#762, #1096).
- `breakpointMedium` (600) / `breakpointExpanded` (840).

**Measures are caps; breakpoints are thresholds.** A cap is already adaptive —
below it the content simply fills the window, so the same widget fits a phone
and stops short on a monitor with no window-class check. Reach for a breakpoint
only when a layout should *change form* (rail vs. bottom bar, one pane vs.
two), never to pick a width. `paneMaxWidth` and `breakpointExpanded` share a
value today and are still separate tokens: retuning one must not silently move
the other.

**The window class is the one way to read a breakpoint.**
`BgeWindowClass.of(context)` says which form a layout takes at the window's
width, and nothing compares a width to `breakpointMedium` or
`breakpointExpanded` by hand. It reads the window (`MediaQuery.sizeOf`), never a
`LayoutBuilder`'s constraints: under the page's padding, or beside a rail, a
`LayoutBuilder` reaches 840 only at a window of 888, and the layout would flip
at the wrong width. A threshold belongs to the wider class: 600 is medium, 840
is expanded.

| Class | Window width | Navigation |
| --- | --- | --- |
| `compact` | below 600 | A bottom `NavigationBar` |
| `medium` | 600 to 839 | A `NavigationRail`, labelling the selected destination only |
| `expanded` | 840 and up | A `NavigationRail`, labelling every destination |

The bar or rail shows only when there are two or more destinations and the page
on screen is inside one of them. Everywhere else, and for whatever is not a
destination, the menu drawer is the way in (#414). Four things read the window
class so far: `showBgePopup` (a sheet in `compact`, a dialog from `medium` up),
`bgeGridColumns` (the column count of a cover grid) (#707, #710), the
navigation shell, and the event's Games tab, whose rows go two to a line at
`expanded` (#949). The home page stopped setting its events and stats sections
side by side (#669); the next readers are expected to be the width-aware list
rows (#680) and the first two-pane layout (#46).

---

## 4. Widgets

Use these. They exist because the hand-rolled versions drifted.

| Widget | Replaces | The thing it guarantees |
| --- | --- | --- |
| `BgePage` | the hand-rolled Scaffold→SafeArea→Center→Scroll→ConstrainedBox block in all 12 page screens | Always scrollable (content that fits at 1.0 does not at 200% text scale), always width-constrained; `footer:` pins an action below the scroll at the same measure; with a `floatingActionButton`, the content ends with room for it, so the last row scrolls clear of the button (#467); `BgePage.slivers` gives a list surface one real viewport, so it keeps both its collection semantics and its laziness; its `header:` sits above the slivers, scrolls with them and stays in the semantics tree however far the page is scrolled, where a sliver among the content leaves the tree past the cache extent; a banner in the header is heard as it arrives on iOS at any depth, and on Android when the header is on screen or more than a cache extent (250dp, a viewport with a footer) above the view; in between, Android stays silent and the banner's reveal puts it on screen (#516); `BgePage.slivers`'s `onRefresh` wraps its viewport in a pull to refresh that always scrolls, so a short page or a state surface can be pulled, and a page with a footer still pulls; the indicator is kept out of the semantics tree while it is dragged, while it spins and as it snaps back, so the list's banner is the one narrator; the box constructor has none, because a box page is not a list (#314) |
| `BgePinnedFooter` | nothing: `BgePage` pinned its `footer:` itself, so a pop-up that pinned an action under its own scroll view had nothing to lay it out (#1037) | A scrolling body over a footer pinned under it, one tree whatever the footer draws, so pass a footer on every build. The footer takes at most half the height on offer: pass one that scrolls when it is taller. A footer that gets shorter gives back only what the body has left below its view, so no row drops under a pointer; one that gets taller takes its room from the foot of the view; the body keeps its scroll position either way. For a pop-up, `shrinkWrap` takes only the height the pair needs, `footerPadding` goes with a footer that draws nothing, and `emptiedFooterKeepsRoom: false` gives back at once the room of a footer that has come to draw nothing. `BgePage` builds its `footer:` on it, and so do the catalog's quick look (`QuickLookLayout.footer`) and its picks pop-up; a page passes `BgePage.footer`, not this |
| `BgeHeading` | a hand-made `Semantics(header: true, child: Text(...))`, which iOS and Android don't read as a heading without a level (#931) | A heading with its level: `BgeHeading('Members', headingLevel: 2)`. The level follows the page outline (§5, #1101) and never picks the style: it is `titleMedium` unless `style:` says otherwise, and `textAlign` passes through. An outer `Focus` stays outside it and merges into its node. Tests find it with `headingNode(tester, label, level:)` from `bge_test_support` |
| `BgeDangerZone` | nothing: a destructive action sat among a screen's other rows, with nothing to set it apart (#1272) | A red-outlined section that holds an owner's or member's destructive actions, last on a settings screen (#1272). The outline is `colorScheme.error` at the default width with `radiusMd` corners and `spaceMd` inside; the title is a level-2 `BgeHeading`, and its rows follow in order under it. `headingFocus` puts a `Focus` on the heading, for parking focus there when a row's control goes; make it `FocusNode(skipTraversal: true)` so it is no Tab stop |
| `BgeKeyedSliverList` | a `SliverList.builder` whose rows carried their key one level in, or keyed the child with no lookup (#549) | Each row is keyed and the sliver finds it by that key, so a row keeps its state — focus included — when rows above it leave or arrive. A list whose rows go two to a line at `expanded` keeps the same for each row through a sliver that sets them in lines: its key, its index among the rows, and its state as it moves between lines (`EventGamesRowLines`, #949). That sliver is the events feature's own while it has one user: the second list to need it moves it into `packages/ui` beside this one, rather than copying it |
| `BgeKeyedSliverGrid` (with `bgeGridColumns` and `bgeCoverGridDelegate`) | a `SliverGrid.builder` for a grid whose tiles can leave or move, which would lose a tile's focus with its position | The grid sibling of `BgeKeyedSliverList`: each tile is keyed by its id; the columns come from the window width, not the grid's own, so a cover grid reads the same breakpoints as everything else (#710) |
| `BgeUnfoldingCoverGrid` | nothing: a strip under a grid row had no slot, as each screen drew its covers as one `SliverGrid` (#711) | A `BgeKeyedSliverGrid` of covers that opens a full-width strip under one item's row, padded `spaceSm` above and below as the rows are spaced; every tile still built keeps its element, its focus and its semantics node as strips open and close (one that an open pushes past the lazy slivers' cache is built again when it returns, as on a scroll): the rows up to the strip stay the first sliver, and a tile that moves between the slivers is carried under a global key of the grid's own, one per item, so two grids over the same items never share one (#820); the covers after the strip count on from the ones before it, and the strip takes no index; another item's strip is a new one. A tile that changes form is built again, so its focus goes through a `BgeFocusHandoff`. `BgeUnfoldingCovers` holds which item is open, for tiles that open their own: one at a time, folded once the item goes or has no strip, and kept by the item's id while its tile changes form. An open, from the badge or the cover's custom action, scrolls the strip into view after its frame: the shortest distance that shows it whole, never past the top of the tapped row, so a tall strip shows from its top; nothing when it is already in view; back to the tapped row's top when the strip's top is above the view, as when the open folded a strip above it; a close, or a strip going with its item or with the covers, scrolls nothing and stops a reveal under way where it is; a jump under reduced motion; focus stays where it was. Worked out from the strip's and the tile's boxes, not `Scrollable.ensureVisible`, whose `keepVisibleAtEnd` would scroll a tall strip's top and the badge's row off screen (#818) |
| `BgeCoverTile` | a cover wrapped in a hand-built tap target and a title below it | Cover only: the title is the accessible name, not drawn text; its cover crops from the top, as `BgeThumbnail`'s does; a fixed 120dp on a shelf, and `extent: null` fills a grid cell (#707, #710); `stackCount` marks the picture alone with a `BgeStackMarker`, so the tile stays one target of the same size and its label speaks the count (#709); `expansions` (`BgeCoverExpansions`) adds a badge at the picture's bottom end, in `surfaceContainerHighest` with an `outline` border, so ember stays on the missing-base mark (§1 Scarcity, #817), with a puzzle piece and the count, a button of its own after the cover with an expanded state, at least 48dp square, inside the cover and drawn as big as it takes presses, with the same toggle on the cover as a custom action; `marked` outlines the picture in tertiary with a broken link at its top start, drawn only, for the label to say (#711); `syncState` marks the picture's bottom start with `BgeSyncMark`, drawn only, for the label to say (#47) |
| `BgeThumbnail` | a hand-built `ClipRRect` around an `Image` at a fixed square size, with its own placeholder | The square crop anchors at the top, so a portrait cover keeps its printed title; `whole` draws the image uncropped, for a cover shown on its own, anchored at the top start so it shares the top edge of text beside it and the start edge of text below it, with no letterbox bars, on the page's surface (#937); a placeholder while it loads, when it fails, and when there is none; `fallbackUrl` is tried when `url` fails, before the placeholder; the image is drawn through `BgeImageSource`, which on native keeps covers on the device (#449), so draw a cover through `BgeThumbnail` rather than a bare `Image.network`; decorative, as the text beside it names it |
| `BgeStackMarker` | a cover or row per entry for a game owned more than once (#709) | Two cards offset behind the child toward the top and the end, on the left in a right-to-left language, and a count badge in the secondary colours, never the error ones; nothing reaches outside the child plus `reachOf` each way, the badge scaling down at large text instead; it adds nothing to the semantics tree, so the host's label carries the count |
| `BgePointerFocus` | the `:focus-visible` handling copied into each control that takes focus from a tap, the cover tile's and the collection list's stack rows (#707, #709) | A mouse's or a trackpad's press hides the control's ink's focus tint (`pointerFocusColor`) until the next key press, so the focus a pop-up or a page it opened hands back isn't tinted for a user who never touched the keyboard. Every ring already hides after such a press, on the app's own flag (`BgePointerPressed`, #758); this one is the control's, so it also hides the ring (`BgeFocusRing.suppressed`) through a `BgeFocusHandoff`, where the item's flag goes with the focus to the item's new form; a touch or a stylus sets nothing, as the highlight mode hides feedback already. One known limit: an ink highlight keeps the alpha it was first drawn with, so the tint stays hidden until the control's next focus while the ring comes back at once — the ring is the reliable cue |
| `BgeFocusHandoffScope` (with a `BgeFocusHandoff` around each item) | nothing: when a game's item changed form — one entry to a stack, top level to under its base game — its focus went with the old widget, and a pop's restore had nowhere to land (#769, #711) | For a keyed list or grid whose items change form, or show one thing in more than one place: one scope around the item slivers, and each item names what it shows. Focus on an item that leaves goes to its replacement at the end of the frame that replaced it, a frame later for focus a click gave (below), and a pop's restore goes there too once the route above has gone, a page or a pop-up, on the page's own navigator or, under the `BgeOuterRoute` each shell route puts round what it builds, on one above that, as the app's pop-ups are on the root one (#1012), unless the user has moved focus since: counted from the control noted for the pop, or, when that went meanwhile, such as a refresh banner's retry, from where the pop put focus as it began, or, when it went during a page's exit while it held that focus, from where the framework put it (#813), so focus the route's caller moves as it closes stays; the replacement in the same place wins, else a built item that has folded that place away, with the game in it (`foldedPlace`, as a base game's cover names its strip, and `folded`), on its `foldedControl`, as when a screen reader's Hide expansions folds a strip under a focused cover in it; else, once the game has left its place, the one built first, else the first item that folds the game away (`folded`, such as a base game's cover with its strip folded), on its `foldedControl`, the badge (`BgeCoverTile.expansionsControl`), with nothing unfolded and no scroll (#813); within a replacement, the control in the place of the one that had focus, in widget order, such as a cover's expansions badge, else its first, and from one with no control, such as an inert row, focus goes on as Tab would take it, to the next stop, else to the one before, brought into view (#1087); focus a click gave stays undrawn in the new form, ring and tint (`BgePointerFocus`), with focus waiting a frame on the page while a replacement built for the other kind of focus rebuilds, and going on to the newest replacement if the game changes form again meanwhile. A screen passes `isShown` over what it placed, its rows, or its covers and every strip's, folded or open (`BgeUnfoldingCovers.isShownIn`, with `BgeUnfoldingCovers.stripPlace` the place a strip's covers and its base game's `foldedPlace` name), so that a focused item scrolled out of a lazy list's cache or out of an open strip, its game still in its place, hands nothing on, not even to an item that folds it, as an open strip's base game folds nothing: focus is left to the framework, which lands on the control the page focused most recently that is still built, else on the page (#819). A control that goes while its item stays calls `BgeFocusHandoff.controlLeaving`, so that a pop the page's focus history would have given to it goes to the control it names, as a cover tile's badge gives it to the cover (#813). No semantics node, no Tab stop, no render object of its own. A scope without `isShown` can't tell a scroll-out from a replacement: a focused item scrolled out hands focus to a copy of the same game built elsewhere, else to an item that folds it away, if there is one |
| `handFocusOnAfterFrame` (with `focusAndShow` and `FocusReveal`) | the schedule, the check and the request written out per screen in a post-frame callback of its own, with the reveal, where there was one, in a private `_focus` or `_handFocusTo` or inline (#745) | Call it before the frame that takes the focused control away: after that frame it asks `to` for the node to focus, unless the page has left or focus is no longer free (`focusIsFree`, with `untouched`: the node that had focus when it was set off), and null hands nothing on, or says `to` has made the move itself, with its own reveal; the checks that need the frame's result, such as a control that is back by then, go in `to`. It asks for a frame of its own, as a post-frame callback asks for none. `reveal` says when the target is brought into view: `keyboard`, the default, only in traditional highlight mode, so a touch user's view stays where they put it; `always`; `never`. `focusAndShow` is the request and the reveal for a screen that has made its own check. Code that keeps the focused control in view as a banner arrives is another job, and not this one: `keepFocusShownAfterFrame` |
| `keepFocusShownAfterFrame` | a hand-off of focus to the control that has it already, for its reveal, which took focus back from another hand-off for the same frame (#741) | For what arrives beside a control that keeps its focus, such as a notice above a focused Save, and may push it out of view. Call it before that frame, with the focus node round the control: after the frame it shows the focused control on screen, as Tab does, in traditional highlight mode only. It requests no focus, and does nothing where focus is not under that node by then, or has been asked for elsewhere, which is the hand-off's to show. It asks for a frame of its own |
| `BgeHeadingAnchor` (with `handFocusToHeadingBeneath`) | nothing: a screen that left by itself, because what it showed was gone, gave focus back to whatever the page beneath had focused last: the control that opened it, or nothing on a page built beneath a link, or one a screen reader's taps went through, which move no focus (#743) | A page names the focus node on its heading with the anchor, one per page; the node is no Tab stop and keeps its semantics. A route that leaves by itself passes its own pop to `handFocusToHeadingBeneath`, which finds the page that pop made current on the same navigator and, once the route's exit has finished, focuses its heading, leaving the view where it is. The heading takes focus from wherever the framework gave it back on that page, so every way in ends in the same place. It takes none that the user, or a hand-off of the page's own, has moved since the pop, none that is outside the page, and none once another route has opened over the page; a page with no anchor keeps the framework's choice. Not for Back: the control that opened a route is where the user comes back to from one they closed. The household screen leaves this way after a Leave or a Delete, over the household list and the invite inbox |
| `BgeFocusPark` | nothing: a control disabled under keyboard focus dropped that focus to whatever the page had focused before it, however far away, and it didn't come back (#741) | For a control made unavailable by something other than its own press: no connection, another control's write, a read. It takes no flag. When a control inside it has focus and can no longer hold it, the park takes the focus itself, after the frame that disabled the control, so focus stays in the control's place and never passes through another control. A control that stays focusable, as an inert `BgeInertButton` does, is left alone, and so is focus anywhere else. While parked: Enter and Space do nothing, and reach no shortcut, action or tap above the park, but pass with Control, Alt or Meta held, as shortcuts; Tab and Shift+Tab go on from the park's place, which for a group is the group's box, so Tab can go to a stop of the group that still takes focus, also one before the parked stop; within its focus scope, Tab never comes to the stop, and it closes once the user is on another control in that scope; a `BgeFocusRing` with `radiusMd` corners shows round the park, for keyboard focus only; focus that goes outside that scope, to a pop-up over the page, out of the window, or to a control beside the page's navigator such as a rail, leaves the stop as the scope's place, and comes back to it when it comes back to the scope, as it does to a control that can take focus. The control gets its focus back when it can take it, on the stop it left, such as the second of three segments, and only while the user is still on the parked stop. If the control was replaced meanwhile, the first stop in its place that can take focus gets it; while what replaced it can't take focus either, the park holds on; and with no stop left there, the park gives focus up as the framework has it for a control that goes. A key held down as focus comes back presses nothing until it is let go. A hand-off set off for the same frame with `handFocusOnAfterFrame` runs after the park and wins. One set off while focus is parked passes `untouched: FocusManager.instance.primaryFocus`, the park's node: given the control's own node, it finds focus on another control and hands nothing on. A focused control that leaves the tree is not the park's job: that is a hand-off's. Nor is a control disabled while a pop-up covers its page, which has no focus to take: when the pop-up closes, focus still goes to what the page focused before. The park hears of the change from any build, also one below it that leaves the park's own widget alone; a focused control that a `GlobalKey` moves into a park is looked after from the park's next build on. Semantics: the caller merges the park with its control, `MergeSemantics(child: BgeFocusPark(child: …))`, and the control's one node reads as focused and not enabled while parked; unmerged, the focused flag lands on a node above. A group that can't be merged, such as a segmented button, passes `parkedLabel`: the park is then a node of its own round the group's, named, focused and not enabled only while parked, and there parked or not, because on the web a node that came and went would move the group's elements and the browser's focus would be lost. On the web the browser's focus stays on the control's own element, which says `aria-disabled`, so long as the control keeps one role enabled and disabled. Among siblings that come and go, such as a row's actions or a list's rows, key the park, or the `BgeOnlineOnly` it is in, by its control, or key the sibling it sits in by its record: unkeyed, the park of one that leaves is the next one's, and gives its focus to it |
| `BgeRowFocusRing` | a tappable `ListTile`, `CheckboxListTile`, `SwitchListTile` or `RadioListTile` whose only focus cue was its ink's tint, about 1.3:1 from the row at rest, and the collection list's private ringed row (#758) | A `focusOutlineWidth` ring inside the row's box, with `radiusMd` corners, outlined row or not, on keyboard focus only. The builder is given the tile's `focusNode`, `onFocusChange`, `focusColor` and `onTap`; pass each one the tile takes, as a checkbox, switch or radio row takes no `focusColor` or `onTap`. Route a tap through `row.onTap(...)`, not a raw `onTap`, so a row that later turns on `focusOnTap` takes focus. The ring takes the row's focus node from a caller that moves focus itself, or keeps its own. Where it keeps its own, in a list whose rows come and go, key the ring, or an ancestor of it, by the row's record, or focus moves to the wrong row. With `focusOnTap` a tap gives the row focus before it runs, so what it opens hands focus back to the row; only the collection list and the catalog's game row use it (#1038), and other rows keep their taps as they were. A row with no tap is no focus stop and draws no ring, and a mouse press on it hides no other control's focus cue. The ring shows while the tile itself has focus, not while a control inside it, such as a `trailing` menu button, has it. A tile with no content padding, from its own `contentPadding` or a theme's, passes `outsideSides: true`, which draws the ring outside the box at its sides, clear of the title and icon that run to them. Its `MergeSemantics` goes outside the ring, inside any `BgeOutlinedRow`. Outside `packages/ui`, a tappable tile without an `onFocusChange` fails the enforcement test, which checks only that the tile passes one; take it from the ring |
| `BgeOutlinedRow` | a `ListTile` or a tile with its actions beneath it, left borderless on a list of records, so neighbouring rows blended together (#647) | One outline for the whole row, `radiusMd` in `BgeLineColors.rowOutline`, with `spaceSm` after it; a record's actions under its tile sit inside the outline. It paints behind its child, so a `BgeFocusRing` draws over it, and a tile inside takes `tileShapeOf`, the same corners without the border, so its ink rounds with the outline. A nested row's caller indents outside it, so the outline starts at the indent. Its `MergeSemantics` goes inside it, so a screen reader's highlight is the outlined area, not the gap below |
| `BgeNestedRowsBox` | nothing: a long set of rows under one list row, such as a base game's expansions, was laid out whole, and pushed the next game off the screen (#1048) | From 5 rows on, a box that scrolls inside the page; up to `inlineLimit`, 4, a screen lays the rows out itself. The box is 3½ of its rows tall, measured from the rows as laid out, and never more than half the page's viewport, so the page keeps room to be dragged by: right on its first frame, and following the viewport as it changes height, a frame behind. The last `spaceSm` of it is the gap an outlined row leaves under itself. A scrollbar that always shows, in `spaceMd` of room of its own at the rows' end, so its thumb covers no row; the thumb is the second sign that there is more, so it is `outline` at rest and `onSurface` under a pointer, each 3:1 clear of every surface role in all four themes, on iOS too, where the box draws the bar itself. A mouse wheel at either end of the rows moves the page, and so does a trackpad on the web, which the browser sends as wheel events; a touch drag, or a trackpad's pan in a native desktop app, that starts in the box stays with it. Tab goes through the rows in order, between the row above the box and the row below it, and brings each into view, in the box and then on the page, a row taller than the box from its top; with focus on a row, the platform's scroll keys, such as Page Down, move the rows. Focus that code gives a row while the keyboard is in use, as a `BgeFocusHandoff` does, brings it into view the same way; focus a press gives, focus code gives while the last input was a pointer's, and the focus the framework restores as the window or the browser's tab comes back move nothing. For rows that take no focus, as a list's are where nothing can be opened, `focusable` makes the box itself one Tab stop, named by its label and ringed on keyboard focus as every control is (`BgeFocusRing`), whose Arrow Up and Down, Page Up and Down, Space and Shift+Space, Home and End move the rows; at either end a new press is the framework's again, a held page key carries on into the page, as Space does on the web (natively the framework's Space is Activate, so there it does nothing), and a held arrow, Home or End stops. When the box stops being a stop while it has the focus, because the flag goes or the rows drop to 4, the focus goes to the first row in view that takes it, so the rows stay where they were scrolled to; with none, the caller's `BgeFocusHandoff` hands it on. A group named by `semanticLabel`, whose rows count among themselves ("2 of 6") and stay in the tree while out of view; the page counts the box as one item. A row that carries a key keeps its state, focus included, as rows above it leave and arrive |
| `BgeExpansionsRow` (with `BgeRowExpansionsControl` and `bgeRowExpansionsAction`) | nothing: a list row had no way to fold a base game's expansions, which were always shown under it (#1048) | Goes inside the row's `BgeOutlinedRow` in place of the tile's `MergeSemantics`, and builds the tile, a `BgeRowFocusRing` given the row's focus node, with the control beside it. The tile keeps its element, focus and node as the control comes and goes; a control that goes while it holds focus gives it to the tile, and one a covered page's focus history remembers has the pop give it to the tile (`BgeFocusHandoff.controlLeaving`, #813), never to the page. An inert row's tile takes no focus, so there the control stays for the rest of the frame and, once the page is laid out, hands it on: to the tile, if the same update gave the row something to open, else to the next stop after the row, else the one before it, as Tab and Shift+Tab would, brought into view, never to the page, then goes in the next frame; an inert cover's badge does the same. Under a covering route, a control that goes from an inert row or cover has the pop hand focus on in the same way, in the game's `BgeFocusHandoff` (#1087); outside one, the pop gives it to the control the page focused before, or the page, with none. A row that places the control itself owns both focus nodes and does the same. The control is the 🧩 badge a cover carries, one look on both: `surfaceContainerHighest` with an `outline` border, a puzzle piece and the count, at least 48dp square, unlike `BgeStackMarker`. A button of its own, named and counted as on a cover ("Wingspan expansions, 2") with an expanded state, beside the row's tile at its end, inside the `BgeOutlinedRow` and outside the tile's `MergeSemantics`, so Tab reaches it after the row and Enter on the row still opens the game; no arrow-key shortcuts. It stands in the middle of the row, and at large text, where a row's thumbnail goes by its title (`BgeThumbnail.titleAlignmentOf`), `spaceMd` down the row, level with the title's first line, as a list tile's trailing control is. Its keyboard ring is the single `primary` tone of a control on a plain surface, not the two tones a cover's badge draws over a picture. `BgeExpansionsRow` gives the tile the cover's Show/Hide expansions custom action, inside the tile's `MergeSemantics`, so the action lands on the row's node; `bgeRowExpansionsAction` is that action, for a row that places the control itself. The base game's `BgeFocusHandoff` (`BgeFoldedHandoffs.topRow`) names, while folded, its nested games in `folded`, their place in `foldedPlace`, and `BgeRowExpansionsControl.foldedControl`, so folding with focus on a nested row hands focus to the control, never to the top of the list |
| `foldNested` (with `BgeFoldedRow`, `BgeOpenRows` and `BgeFoldedHandoffs`) | nothing: each list screen would have decided for itself which nested rows to lay out, and how (#1048) | Pure layout of top-level games and the games nested under them: a folded base game is its `BgeTopRow` alone, which carries its nested games for its `BgeFocusHandoff.folded`; an open one adds a `BgeNestedRow` for each of up to `BgeNestedRowsBox.inlineLimit` nested games, or one `BgeNestedBox` for more. Every base game starts folded, and any number can be open at once. `BgeOpenRows`, which the screen's `State` owns, holds the open set by base game id, so it survives new pages and a sync, and not a switch to thumbnails or a restart; `open` is a live view of the set; `retain` drops a game that goes or has nothing nested left, so it comes back folded, and tells no one, so a build can call it; `foldAll` folds every game, as a switch to thumbnails does, and tells no one either. An entry's `items` are the games it draws rows for. `BgeFoldedHandoffs` is the hand-off both lists share: `topRow` wraps a top row in its `BgeFocusHandoff`; `box` makes a box that is a stop of its own, where the rows take no focus, an item under `boxIdentity`, folded behind the control wherever it isn't shown, and leaves any other box bare, as its rows' own items hand their focus on (a list whose rows can come to take focus keeps the box's state with a global key); and `isShownIn` is the scope's lookup |
| `BgeLayoutToggle` (with `BgeRememberedLayout`) | a per-screen list/thumbnail switch and the preference behind it | One control for the choice, with its selected state announced; the choice is remembered per user, and the builder gets `null` until it has been read, so a screen holds its rows back until then rather than flash the other layout (#710) |
| `showBgePopup` | `showModalBottomSheet` at every width, a wide strip along the bottom edge from 840dp up | A bottom sheet in the `compact` window class, a dialog from `medium` up; the form follows the window while the pop-up is open, and content that lays out differently in each reads `BgePopupForm.maybeOf(context)`. It goes on the root navigator, so its barrier covers the navigation bar or rail; a page opened from it removes it once the page has arrived, so back lands where the pop-up was opened from. A page pushed inside the navigation shell arrives beneath the pop-up, which hears of it through the shell navigator's `BgePopupCoverObserver`; the pop-up goes once the page has arrived; a pop-up opened from another takes that one's observer, so the page removes both (#707, #414, #733, #1072) |
| `showBgeDialog` | `showDialog` with an `AlertDialog` that named its route "Alert" on Android, Linux and Windows, by its title on macOS and not at all on iOS, left the web's `alertdialog` element unnamed, and faded in full under reduced motion | Requires `semanticLabel`, the title the alert shows, and its builder's `AlertDialog` passes the same string as its own `semanticLabel`. Natively that names the route once, from a node a screen reader announces as the dialog arrives and doesn't stop on; on the web the `alertdialog` element carries the name too, since the web engine names it only from its own node, and the alert's node inside it keeps its own, so a browser may read the name twice. The label is worked out once, as it opens, so an `AlertDialog` whose title could change while it is open takes that same string rather than working out its own. Under reduced motion it opens and closes with no fade, and a change to the setting while it is open governs the close. Otherwise it is `showDialog`'s dialog: on the root navigator, so its barrier covers the navigation bar or rail, with its barrier, the theme's width cap, Tab staying inside it and its fade (#762, #1096, #414) |
| `BgeWindowClass` | a `MediaQuery` width compared to `breakpointMedium` or `breakpointExpanded` at each call site, or read from a `LayoutBuilder`, which sees the width under the page's padding (#414) | `compact`, `medium` or `expanded` for the window the layout is in, each threshold belonging to the wider class; resolved against the theme's `BgeTokens`; rebuilds only when the width changes |
| `NavigationShell` (with `NavDestination` and `MenuDrawer`) | each page keeping its own drawer, with the app's sections reachable only through Home's menu (#414) | The bar or rail above every signed-in page: a `NavigationBar` at `compact`, a `NavigationRail` from `medium` up, shown only with two or more destinations and the page inside one of them. The drawer lists the destinations exactly when no bar or rail does, then the menu entries, a destructive one (sign out) set apart; a pick closes the drawer and runs once it has gone, so a pushed page's transition plays in full (#643), and an entry for the page already on top only closes it. Sign out runs at once, and while the session has changes that haven't reached the server it asks first, in a dialog on the root navigator (#459). Under the drawer's header, wherever the stuck-changes page can open, a line says where the session's changes stand: all synced, how many are waiting, how many couldn't sync. Its Review is a pick like an entry's: it closes the drawer, then opens that page, or only closes the drawer when that page is already on top (#47). Its chrome is a `SelectionContainer.disabled`, so a drag across it selects no text (#625). The page area has its own `ScaffoldMessenger`, so a page's SnackBar shows in that page's `Scaffold` and moves its floating action button. On iOS the drawer's edge drag is off, to keep the back swipe. Picking a destination `go`es to it; System Back closes an open drawer first, then goes home from another destination's own screen. A modal opened over a shell page on the root navigator is closed when that page leaves (`ShellModalGuard`), and so is the drawer when its page goes by any way but a pick, such as browser Back, with focus going to the menu button the new screen shows, or staying on the page (#611) |
| `BgeNavigationMenu` (with `BgeMenuButton`) | a page deciding for itself whether to draw a menu button or a back arrow | An inherited hook the shell puts above its pages: a `BgePage` on a route with nothing beneath it swaps its implied back arrow for a `BgeMenuButton`, the control the rail's top shows too, that opens the shell's menu, and shows no leading control while a rail carries the button. Where the browser owns Back (`browserOwnsBack`, on the web), a section's top, which the router marks with `BgeTopLevelRoute`, shows the button however it was reached, and every other page shows no leading control, since the browser's Back is its way back; a page's own `leading`, such as the feedback review's cancel, stays (#611). `BgeNavigationMenu.isSectionTop` is that test for a page's own control: the four top-level screens (Home, Collection, Games, Events) take an app-supplied `headerAction`, the notifications bell (#475), last in the app bar and shown only on a section's top, and each keeps room for it at 320dp and 2.0 text. A page does not otherwise know the shell is there; with no shell above, it behaves as before |
| `BgeSubmitButton` | all 6 hand-rolled in-flight buttons | Cannot overflow (#163); disabled-not-hidden; keeps its accessible name; announces via live region |
| `BgeInlineBanner` | 3 divergent error banners | Tone → color *and* icon; announces on appearance **and scrolls itself into view**; one semantics node |
| `BgeTextField` | 3 divergent field implementations | Visible label; live-region error announcement; 48dp password toggle; theme border |
| `BgeSearchField` | nothing: a list narrowed as the user types had no shared field to do it with. The game search keeps its own field, because it submits a query rather than narrowing a list | A visible label, never a hint; a clear button shown only while there is text, which keeps focus on the field when pressed, with its name as tooltip and accessible name, and a 48dp target; `onChanged` on every edit and `''` on clear, not debounced; it owns its text, so `initial` seeds once (#715, #516) |
| `BgeDropdownField` | reactive_forms' `ReactiveDropdownField` in 4 form menus, whose menu covered the field (#649, #648) | Visible label; the menu opens under the field, as wide as it, and above it near the bottom of the screen; a long choice wraps, closed and open; a button with an expanded state that Enter or Space opens, the arrows move through and Escape closes, with focus back on the field after; read-only stays focusable, and covers a field with nothing to choose (one option, #797); opening the menu doesn't touch the field, so the error shows after the menu closes with nothing chosen, or on submit (#775); `onPicked` reports every pick, including a re-pick of the held value, which reactive_forms drops from `valueChanges` (#776); live-region error announcement |
| `BgeFieldNote` | a private copy of the line under the reach menu on each form that offers a reach (#547) | Says something about the value its control holds, and nothing, gap included, when there is nothing to say; one live region, because a menu that takes focus back after a pick doesn't say the line |
| `BgeFormActions` | a submit's failure placed by hand: above the button on server-add, at the top of the page on auth and create-household (#227) | The failure sits directly above the action it answers, one step away and exactly as wide; its title is a decision each call site writes down; a focused action that the failure pushes down is brought back into view for a keyboard user (#741) |
| `rejectSubmit()` on a `FormGroup` | `markAllAsTouched()` alone, which renders every error and leaves the first one wherever it is (#230) | Every error shown; focus on the first invalid control, and the whole field on screen, label and error included — which focus alone does not do |
| `replaceSnackBar` on a `ScaffoldMessengerState` | `showSnackBar`, which queued each bar behind the one showing, so a stale outcome replayed for its full window (#341, #343) | The newest outcome shows within a second and nothing replays: the whole queue is cleared, not just the current bar, which would only promote the next stale one; one live region, Flutter's own, with no `Semantics(liveRegion:)` and no announce added (#191) |
| `closeWhenSettled` | the collection entry screen's hand-rolled `_sayWhenSettled`, which every screen that saves and then leaves would have copied (#464) | A bloc left with a save under way closes once the save settles, and not before; its outcome is said then, through the screen's `SessionMessenger`, on the page the user went to; it never navigates; with nothing under way the bloc closes at once and nothing is said; a stream that ends or fails still closes it |
| `SessionMessenger` | a `_say` guard copied into each screen that saves and then leaves, beside a second copy in `closeWhenSettled` (#464) | Every bar such a screen says, its listener's and its late one, goes through `replaceSnackBar` on the messenger it captured while mounted, and only while the session it was opened in is live (#694) and that messenger is mounted |
| `BgeErrorState` | the bootstrap failure screen and the session-unreachable view, which had drifted apart | Title and body announced as one live region; retry autofocused; the icon says nothing; content, not a page — the caller supplies the `BgePage` |
| `BgeInertButton` | a busy control's own semantics node, focus node and press guard, copied per control with the copies drifting (#607) | Enabled while inert, so it keeps focus; a press does nothing; one semantics node, the same inert or not, that reads as not enabled and offers no tap while inert; a held Enter or Space presses once; a null `onPressed` disables it in place, taking no focus, so a control that is inert after its own press and disabled after another's keeps one node; `selected` keeps a choice's selected state through all three (#508) |
| `BgeExtendedFab` | `FloatingActionButton.extended` on six screens, whose only focus cue was a 1.17:1 overlay on its fill (#760) | A `focusOutlineWidth` ring inside the button's edge, on keyboard focus only: the page under a floating button can be any colour, so the fill is the one thing a ring can stand against. The ring is `primary` where that stands 3:1 on the fill, `primaryContainer`, and otherwise the fill's foreground, `onPrimaryContainer`; dark takes the foreground. Its label is a `BgeFabLabel`. It is the only extended FAB outside `packages/ui`: the enforcement test fails a raw one |
| `BgeFabLabel` | an extended FAB's plain `Text` label, which at 200% text on a narrow window made the button wider than the window and pushed its start edge off screen (#50) | Held to what the window leaves it after the button's margins, padding and icon, and scaled down to fit on one line, never cut; a label with room keeps its size. `BgeExtendedFab` builds it from the string it is given, so a screen passes the words, not this widget |
| `BgeRefreshBanner` | the stale-data banner and its retry, hand-built per cached list and detail screen, and the catalog's from-cache banner, with copies that had drifted (#269, #300) | Warning tone at rest, info while refreshing; the failed copy names no cause; the retry stays enabled and focused while busy — a press does nothing, the label swaps to the in-progress string, and a held Enter or Space starts one pass (#573, #607); one semantics node, the same at rest and busy |
| `BgeRefreshButton` | nothing: a refreshable list had only the banner's retry, which shows after a failure, so a mouse, a keyboard or a screen reader had no way to ask for a pass (#314, #717) | The banner's retry rules in an icon button for `BgePage.actions`, beside a page's `onRefresh` gesture: enabled and focused while a pass runs, a press does nothing, and the name and tooltip switch to the in-progress string; one semantics node, the same at rest and busy; the icon is `Icons.refresh`, because "sync" already means the offline write queue (#47), and the spinner that takes its place while busy is the icon's size, so the button keeps its look. A screen with no refresh seam leaves it out |
| `BgeLoadingState` | a bare `CircularProgressIndicator` on each screen that waited | A spinner with no skeleton; its label is one live region read once on appearance; the spinner itself says nothing; content, not a page (#49) |
| `BgeEmptyState` | ad hoc "nothing here" text, which drew and announced differently per screen | An optional icon, a title, an optional body and an optional action; title and body are one live region; the icon says nothing; the action is not autofocused, because an empty list is an answer, not a failure (#49). `announce: false` keeps them one node and no live region, for what a screen reader has heard already: a pop-up's barrier hides a live region, which is read again as the pop-up closes (#1134) |
| `BgeStateSliver` | a hand-wrapped `SliverFillRemaining` around a state on a sliver page | Fills the rest of the page and centres the state; `hasScrollBody: false`, so a state taller than the room, at 200% text, scrolls with the page instead of overflowing it (#49) |
| `BgeOfflineStrip` | nothing: the app showed no sign that it was offline, and an offline banner per page would have scrolled away and been rebuilt on every route | One strip at the top of the window, hosted by the shell, so it reaches every route; it takes the status-bar inset while it shows and no height while hidden; one merged live region whose label change announces; not focusable; motion through `BgeMotion.durationOf` (#49); `detail`, a second line outside the live region, read but not announced: the shell fills it, while offline, with how many of the session's changes are waiting, which the session reports up from below the Navigator, where the strip can't reach it (#47) |
| `BgeOnlineOnly` (with `BgeOnlineOnlyLabel`, `BgeOnlineOnlyNote`, `BgeOnlineOnlyMenu`, `BgeOnlineOnlyPopupMenuItem`, and the `BgeConnectivityScope` they read) | a direct-write control that was live offline and failed on press, with only the failure banner to say why | Offline, the control is disabled and says why: the reason is its accessible hint, once, and drawn once per row or group; the same tree online and offline, so the control keeps its state; with no scope everything reads as online (#49). Unavailable, offline or with `enabled: false`, it keeps the focus it had, through the `BgeFocusPark` inside it (#741), and its one node says disabled (#1123) |
| `BgeSyncBadge` | the household list's private "Not yet synced" badge, the stuck-changes screen's private "Couldn't sync" one, and the offer page's plain-text reason, while collection and event rows said nothing of a change the server hadn't had (#47) | An icon and words, never colour alone: waiting in `BgeStatus.pending`'s colour and icon, stuck in `BgeStatus.conflict`'s; the icon is sized as the label's text is, and scales with it; the label wraps inside the row rather than overflowing it; drawn text with no node of its own, so the row's `MergeSemantics` reads it with the title. It goes under the row's details, never in `trailing`, which has no room for it at 200% text. On a `surfaceContainer*` ground, such as a pop-up's, set `onContainer`: the words go to `onSurfaceVariant`, as the drawer's sync status line's do, since the status colours fall under 7:1 as text there in high contrast; the icon keeps its status colour, which needs 3:1 as a mark beside words that say the same (#960) |
| `BgeSyncMark` | nothing: a cover has no room for the badge's words (#47) | The badge's icon in its status colour, on a disc of `BgeStatusColors.onStatus` that keeps it legible over the picture; it adds nothing to the semantics tree, so the cover's own label carries the words, as it carries a stack's count |
| `BgeSyncStatusScope` | nothing: a row knew only its own record's dirty and local-only flags, which can't say that a change will never send on its own (#47) | Plain data from the session's sync queue: the waiting and stuck counts, each null until its own read arrives and while its last read has failed, and the records the stuck changes name, which stand with the stuck count alone, so a row says stuck whatever the waiting count is doing. `stateOf` gives a row stuck, then waiting from its own flags, then nothing. A row depends on its record's id alone, so a count changing rebuilds no row, and a record getting stuck or unstuck rebuilds only that record's rows. With no scope, both counts are null and nothing is stuck, so a row still says waiting from its flags. A line that would say everything has synced needs both counts read as zero |
| `BgeSyncStatusRelayScope` (with `BgeSyncStatusData`) | nothing: a pop-up on the root navigator is above the session's `BgeSyncStatusScope`, so a row in it read no scope and could say "Not synced" from its flags but never "Couldn't sync" (#960) | The session's scope over a pop-up's content, rebuilt from the relay the opener reads with `BgeSyncStatusScope.relayOf`, so a badge changes while the pop-up is open. `relayOf` takes no dependency. The relay is one listenable for the session host's life: it goes back to nothing read when the session's queue goes or changes, at the end of that frame, never mid-build. A null relay passes the content through, so its rows read their flags alone, as with no scope |

### Modals under the shell

Every pop-up goes on the root navigator, so its barrier covers the navigation
bar or rail rather than leaving it live. `showBgeDialog` and `showBgePopup` do
so already. `showModalBottomSheet` does not: under the shell it opens inside
the page area, beside the bar, unless told `useRootNavigator: true` (#414).
Its route is unnamed on iOS and macOS too, so no feature calls it: a sheet
opens through `showBgePopup`, and the design-system enforcement test fails a
raw one outside `packages/ui` (#762).

A `showBgePopup` pop-up is a sheet in a compact window and a dialog in a
wider one, and it is redrawn as the other, at once and with its content's
state and focus kept, when the window changes class while it is open (#733).
Its entrance and exit animate in the form it has when they run: a sheet
slides, and a dialog fades. Under reduced motion neither form slides or
fades, and a change to the setting while it is open governs the close. A
sheet dragged down still follows the finger, and lands at once, open or
closed, as it is let go (#1096). Its `semanticLabel` names it once to a
screen reader on every platform, the web's `dialog` element included
(#762).

A shell whose pages open pop-ups needs both a `BgePopupCoverObserver` on its
navigator, so that a page pushed there removes them (#414), and a
`BgeOuterRoute` round what it and every shell above it builds, so that its
pages know a route covers them (#1012).

What the shell provides under its nested navigator doesn't reach a pop-up on
the root one. A pop-up whose rows show sync state reads
`BgeSyncStatusScope.relayOf` from its opener and wraps its content in a
`BgeSyncStatusRelayScope` (#960).

### Empty and loading states

Each of the three things a surface can say instead of its content has one widget:

| The surface is | Use |
| --- | --- |
| Waiting, with nothing to show yet | `BgeLoadingState` |
| Answered, and there is nothing to show | `BgeEmptyState` |
| Failed, and there is nothing else to show | `BgeErrorState` |

All three are content, not pages: the caller supplies the `BgePage`. A whole-surface
wait is a `BgeLoadingState`; a paged list's loading tail is not one, and keeps
its own row. On a sliver page, wrap the state in `BgeStateSliver`, which fills
the rest of the page and centres it.

A state inside a *section* of a page is the exception: the DataGateway language
worklist, and the search's no-results line under its count. There the state
sits in a `SliverToBoxAdapter`, because `BgeStateSliver` fills the rest of the
viewport and would take the room of everything after the section.

### List surfaces

A screen whose content is a list is built on **`BgePage.slivers`**, not a
`ListView` in `child:`. The box constructor already supplies a scroll view, so a
nested list has to be shrink-wrapped and made non-scrollable — and that splits
the collection semantics (the scrollable node loses its `scrollChildCount` while
the node that still carries it cannot scroll, so a screen reader stops saying
"item 3 of 9") as well as forfeiting per-viewport realization. `.slivers` gives
the page one real viewport, so a `SliverList` keeps both.

**`slivers:` takes any sliver.** It is a `List<Widget>` and a sliver is a
widget, so a paginated list goes straight through — including the shape a
search screen actually has, with a query field above the results.

**A row that stands for one record on a list screen is outlined, through
`BgeOutlinedRow`** (#647). The starting set: catalog search and browse,
which share `CatalogGameRow`, the collection list's rows in the list layout
(the cover grid has none), offer games, the household list and its admin
twin, the invite inbox, sent invites and the household invite list, the data
gateway list and the language-link worklist. So is a collection entry's copy,
in the list of them on the entry's page, a copy it no longer has, under "Past
copies", and each of a copy's earlier versions, on the copy's page (#1134);
and each change in a game's rating history, with each of a change's earlier
versions indented under it (#1134).
These stay plain: settings and drawer rows, a detail page's action and
navigation rows, read-only fact rows, switch rows, rows in sheets and dialogs,
and user search results, which are a picker inside a form. Event rows are
separated by a divider instead, in the `separator` role, which is neutral and
never `error` (#659). A row whose tile had no horizontal padding takes
`spaceSm` once outlined, so its content clears the border. Outlining caps
nothing: a row's facts wrap at 200% and its title is never limited to a line
count, so a row may reach about 286dp tall and a screen show two. The theme
aligns a tile's leading and trailing widgets to the title's first line, not the
centre, so in a row taller than one line they sit beside the title (#647). A
row that leads with a thumbnail takes `BgeThumbnail.titleAlignmentOf` instead:
below 1.3× text it sets every row's thumbnail at the same height, at the top,
and from 1.3× it takes the theme's alignment, which by then sets each one level
with the title's first line (#647).

**A list whose rows can leave or move while the user is on it** — rows from a
cache, a purge, a discard — uses **`BgeKeyedSliverList`**, with the row's id as
its key. A bare `SliverList.builder` matches rows by position, so a keyboard
user on a row loses their place when a row above it leaves (#549). Where rows go
two to a line at `expanded`, the list is a sliver that keeps the same for each
row instead: its key, its index among the rows, and its state, focus included,
as it moves between lines (`EventGamesRowLines`, #949). The key goes on a
wrapper the list puts around each row, so the row does not carry it too:

```dart
BgePage.slivers(
  title: Text(l10n.searchTitle),
  width: BgePageWidth.pane,
  semanticChildCount: results.length,
  slivers: [
    const SliverToBoxAdapter(child: SearchField()),
    BgeKeyedSliverList<Result>(
      items: results,
      keyOf: (result) => ValueKey(result.id),
      itemBuilder: (context, result) => ResultRow(result),
    ),
  ],
)
```

**`semanticChildCount` is required, and it is what the list holds right now.**
`ListView(children:)` infers the count; a `CustomScrollView` cannot, so the
caller has to say. A paginated caller passes the loaded count and lets it grow
as pages arrive — **not** null-until-the-last-page, which announces nothing at
all. This is what `ListView.builder` already does (`semanticChildCount ??
itemCount`): the number describes the children the viewport holds, not a total
sitting on the server.

Nothing verifies it for you. `ListView.builder` asserts the count against its
`itemCount`; `CustomScrollView` asserts only `>= 0`, and `BgePage` cannot see
inside the slivers it is handed. A count that disagrees with the list is silent,
so it belongs in the screen's test.

**A list that takes the pull gesture pairs it with a button: one that passes
`onRefresh` puts a `BgeRefreshButton` in `actions`**, because the pull gesture
has no keyboard, pointer or screen-reader route (#314). The household and
collection lists take both (#314, #717). The events and catalog lists show a
`BgeRefreshBanner` but don't take the seam yet; giving them it needs its own
issue (#314).

**Picking several rows is a mode the user turns on, never always-on checkboxes**
(#595). The game search screen offers a Select `FilterChip` beside Filters, or
under the field where the field leaves no room for both, shown only to a user
who may create games; while it is on, a tap on a result the server doesn't hold
picks it, and one it holds still opens its quick look. A result picked before
the server came to hold its game is the exception: its row, or the server's own
row that a later search shows in its place, stays checked, the next tap unpicks
it, and only the tap after that opens its quick look. A picked row is one
checked node: the row's own semantics carry the checked state and the checkbox
is decoration, so a screen reader meets one control per row, not two. The cap is
said, not enforced by disabling: a live note in the bar says the limit is
reached, and each unpicked row's hint says the cap while the row keeps its tap,
so nothing a user is on goes dead and the checkbox is never drawn disabled. The
bar (the count, Import N, Clear, Cancel) is the last child of the page's
always-built footer, one tree whether or not anything is picked, and neither
control is hidden at no picks. The footer's live lines, the bar's own note of
the cap among them, come before its controls: a footer taller than its cap
scrolls, and Android hears no live region out of its view. At no picks Clear,
whose own press empties them, goes inert through `BgeInertButton` and keeps the
focus its press had, and Import goes inert with it: a screen reader's tap on
Clear or on a row moves no input focus, so the picks can empty while Import has
it (§5). A pop-up that reviews the picks folds each game's expansions under a
`CatalogFoldSection` heading, rather than a new fold per screen; a game with no
checklist to show, one whose checklist the server refuses among them, is a plain
title. A row keeps its long words whole at a large text size by putting the
thumbnail, with the checkbox at the other end, over the words
(`CatalogGameRow`): every row of the list together, picked or not, by the list's
width.

### Tabs

A screen takes tabs when it holds **two or more views of one thing that are
each a destination in their own right**: an event's details and its games pool
(#516). Not to hide sections of a short page, which scrolls instead, and not to
switch a mode: a `SegmentedButton` is for that, such as a layout or a filter.

- **Tabs are Material's `TabBar`**, not scrollable, with a `Tab` each. It gives
  every tab the tab role, its selected state and its place, "tab 1 of 2", so
  a screen builds none of them itself.
- **A tab's label scales down, never clips.** A tab is one line tall and can't
  wrap, so the label's `Text` goes in a `FittedBox(fit: BoxFit.scaleDown)`, as
  a chip's does. Check a tab bar of two tabs in a 320dp window at 200% text.
- **What answers the whole screen stays above the bar**, on every tab: the
  refresh banner and the outcome banners. On a sliver page they go in
  `BgePage.slivers`' `header:`, which keeps them in the semantics tree
  however far the page is scrolled. When a banner there is heard, on iOS
  and on Android, and where its reveal stands in, is in the `BgePage` row
  of the table above. That reveal scrolls an outcome banner into view as it
  arrives, which takes the page from wherever the reader was; it is
  accepted here because these banners answer the whole screen. This is the
  exception to "an outcome on a long list sits in the
  footer" (Error and outcome surfaces): it answers the screen, not a row of
  one tab's list. Pass the header on every build, empty when there is nothing
  to say, so the call site keeps one shape; an empty header adds no node and
  no height.
- **One scroll view, not a `TabBarView`.** A tab that holds a list makes the
  page `BgePage.slivers`, and the bar sits in it as a sliver above the
  selected tab's slivers, which the bar swaps. `semanticChildCount` follows
  the selected tab: what its list holds, and null on a tab with no list. The
  bar keeps its place as the tabs swap, so focus stays on the tab chosen.
- **One measure for every tab.** Where one tab's rows go side by side, the
  page takes `BgePageWidth.wide` on every tab, and each other tab's content
  keeps its own measure, centred. The header and the bar then stay where
  they are as the tabs swap (#949).
- **The selected tab outlives the screen's own rebuilds.** Hold the
  `TabController` above the screen's bloc builders, so no read, write or clock
  tick sets it back. A `DefaultTabController` does that, and its
  `animationDuration` goes through `BgeMotion.durationOf`, so under reduced
  motion the indicator moves at once; it keeps the tab when that setting
  changes.
- **The chosen tab is in the location.** The location's `tab` query
  parameter names the tab shown or, under a tab with a second bar, the
  sub-tab, which names its tab too: one parameter, not one per bar. The
  screen opens on the tab its location names, and on its first where the
  value names none. Each change the user makes replaces the location under
  `Router.neglect`, so it adds no history entry and Back leaves the screen.
  The replace keeps the page, so the screen's state stays. It is a query
  parameter, not a path segment, because go_router keys a page by its
  route, and a route per tab would build the screen anew on every change
  (#856).
- **A choice that a tab's content follows is in the location beside it.**
  Where a tab's sub-tabs all follow one choice above their bar, as the
  Games tab's follow its row of dates (#1042), the location names it in a
  `date` parameter beside `tab`: `all` for every date, or the date's id. A
  tab change keeps the `date`, and a date chosen keeps the `tab` where it
  still shows (see the next rule); each replaces the location under
  `Router.neglect`, as a tab change does. A `date` naming nothing the
  screen can show opens the default, the next date still to come, or Every
  date where none is, and the location is told the date shown; a location
  with none goes on naming none while the default shows. The sub-tab stays
  as the row comes and goes.
- **A screen that can't show a tab shows none.** Where one tab would have
  nothing to hold, the page is the other alone, with no bar, rather than a
  bar with one tab or a dead one. So too a sub-tab: where the choice in use
  leaves one nothing it could hold, as Nominations under a date only the
  hosts add games to, with none nominated for it (#519), the second bar
  leaves it out, and the rest say where they stand among those shown. A
  location naming it opens the bar's first sub-tab, and the location is
  told that one, as a tab chosen is. Where it is left out only until a
  read answers, as Nominations is before the first nominations read, or
  before the date's own policy is read (#1066, #1063), the location goes
  on naming it instead. Once the answer is in, the bar moves to it, without
  moving focus, where it now shows, the user hasn't picked a sub-tab or
  changed the top-level tab meanwhile, and as the answer comes in, focus
  isn't in the sub-tab shown, no retry the user asked for is running
  there, and no pop-up or other page is over this one.
  Otherwise the location is told the sub-tab shown. One that leaves while
  chosen gives way to the first, and one still shown stays chosen as
  another comes or goes; focus on a sub-tab stays on it, and focus on one
  that left goes to the sub-tab chosen.
- **A tab of two or more destinations of its own takes a second bar.** Its
  first sliver is a `TabBar.secondary` under the screen's own bar, as the
  event's Games tab holds Lineup, Nominations and Pool (#945, #519). The same
  rules hold: not scrollable, labels that scale down and never clip, and the
  bar keeps its place as it swaps the slivers under it. Its `TabController`
  is held above the blocs in the tab's own scope, so it outlives their
  rebuilds as the screen's does, with its `animationDuration` through
  `BgeMotion.durationOf`. A tab with one destination shows no second bar.

### In-flight forms

One rule, app-wide: while a submission is in flight, fields go **`readOnly`,
never `enabled: false`**. A disabled field leaves the focus order, so a
keyboard or screen-reader user mid-form has the control vanish underneath them
for the duration of a network call. Read-only keeps it present and readable and
still closes the keyboard submit path. A field with nothing to choose, one
option, is read-only too (#797). So is a number field whose limit leaves no
number to enter, with a line under it that says why (#1134). `BgeTextField` and
`BgeDropdownField` deliberately expose no `enabled` so two screens cannot make
opposite choices about the same moment.

The in-flight signal is carried by `BgeSubmitButton` — label swap plus spinner,
in a live region — not by greying the form out.

### Rejected submits

A submit the form refuses calls **`form.rejectSubmit()`**, never
`markAllAsTouched()` on its own. Marking touched renders the errors wherever the
fields are, and a user who scrolled down to reach the button is no longer
looking at them: measured at 320×480 and 200% text, a rejected register left
its first error 145dp above the viewport. `rejectSubmit` also moves focus to the
first invalid control, which puts a keyboard or screen-reader user on it, and
brings the whole field on screen, label and error included. Focus alone does
not: a dropdown is not scrolled to at all, and a text field scrolls only as far
as its caret, which at 200% text left its label clipped above the viewport.

"First" is reading order, the order Tab moves through, taken from where the
fields are laid out. The order the controls are declared in the `FormGroup`
does not matter, and an invalid control with no field built for it is passed
over.

**Required text uses `Validators.required`.** It already rejects text that is
only whitespace, because reactive_forms trims a String before checking, so a
form needs no required-after-trim helper of its own (#196).

### Where the primary action goes

Inline, at the end of the form, unless the page is a **flow step**, a **long
review surface** or a **long picker**. Those pin it with `BgePage.footer`, and
so does the outcome of an action on a **long list** or a long page, which has
no form to sit on. A long picker pins because its action counts the picks
across a list of any length: at the list's end it would be out of reach for
as long as the user is choosing.

The pages that pin, and this list is where a new one is added:

- feedback compose and review;
- the Offer games page, a picker of the viewer's whole collection, whose
  Offer button counts the picks (#516);
- the Exclude games page, a picker of the viewer's collection to keep out of
  a household's game pool, whose Exclude button counts the picks (#493);
- the banners that answer actions on a DataGateway's page: on the DataGateway
  itself, and on its language worklist (#457);
- an event's screen, whose footer holds the line saying how many games a run
  of offers is offering and how the Games tab's last writes went, to the
  pool and to the nominations, on either tab, and the Games tab's stale-data
  banners for the pool and the nominations (#516, #517, #851);
- the game search screen, whose footer says why a search shows only this
  server's games, how a streamed search is going and how it ended (#795,
  #473);
- the Notifications page, whose footer holds the banners that answer Mark
  all read and Load more, actions on a list of any length (#475);
- a search result's quick look, a pop-up whose Import counts the expansions
  ticked (#1037);
- the game search screen's picks bar, whose Import N counts the games picked
  in Select mode, and the picks pop-up it opens, whose pinned Import counts
  the games and the expansions (#595);
- a collection copy's page, whose footer says how a correction went: taking
  the copy back, its undo, or restoring one of its earlier versions, a list of
  any length (#1134);
- a game's rating history, whose footer says how a change to the history
  went: an earlier rating added, a change corrected, taken back or its
  take-back undone, or a version restored, on a list of any length (#1134);
- the Friends page, whose footer says how an action on a row of one of its
  tabs went: a friend removed, or a friend request accepted, declined or
  withdrawn, on a list of any length (#1213). Its refresh banner answers
  the whole screen, so it stays above the tabs, in the header (Tabs);
- the Find people page, whose footer says how an action on a person the
  search found went: a friend request sent, withdrawn or accepted, on a
  list of up to 20 people (#1212).

A pop-up has no `BgePage`, so the quick look pins through
`QuickLookLayout.footer`, not `BgePage.footer`, and keeps its rules, save
that a footer that empties gives its room back at once: both are laid out by
`BgePinnedFooter`. The picks pop-up builds on `BgePinnedFooter` directly.

The reasoning, and the measurements behind it, are on `BgePage.footer`:

- a flow step pins because the step it hands over to does, and an action that
  scrolls on one step and is pinned on the next moves at the handoff;
- a centred first-run page does not, because a pinned action renders below
  whatever the column continues with (auth's sign-in alternatives), and at 320dp
  and 200% text the pinned band eats a quarter of the body;
- a short form does not, because its button already scrolls into reach;
- an outcome on a long list does, because the list moves on: inside it a banner
  is built only near the view, so one that lands after the user has scrolled
  away is neither seen nor announced (see Error and outcome surfaces).

Two steps that hand over to each other also build their insets the same way:
from the page's `padding`, not from insets inside each row. Review once put its
16dp inside the column, which lined up with compose on a phone and was 16dp
narrower a side on a desktop window — no padding compose could pass would have
closed that.

### Online-only controls

A **direct write** is a request that goes to the server and does nothing
without it. While the app is offline its control is disabled, through the
`BgeOnlineOnly` family, and says why. A **queued write** is stored on the device
and sent when the connection returns, so its control stays enabled. Offline
is the state the app is built to work in, and a queued write is the work.

Ten operations are queued today (`SyncOperation`): add, update and remove a
collection entry; add and remove a copy; create a household; create an event;
turn a member's collection sharing on or off; exclude a game from a
household's game pool, with its reason; put an excluded game back (#493).
Every other write is direct. A new direct-write control takes the gate; a new
queued operation leaves its control alone.

The failure banner stays as the fallback. The gate follows a debounced flag
(the strip's 2 s wait), so a write can still start in the moments before the
flag turns, or fail for a server that is down while the device is online, and
the screen's outcome banner answers it as before. A confirm dialog that is
already open when the connection drops is not gated either; the banner covers
it.

The pieces, and the rules the build proved:

- **The shell publishes the state.** `OfflineStripHost` draws the
  `BgeOfflineStrip` and puts a `BgeConnectivityScope` over the app. A control
  reads `BgeConnectivityScope.offlineOf(context)` for `onPressed: null`; the
  widgets below explain. The caller still disables the control; the wrapper
  does not.
- **A disabled control keeps the user's place.** Offline still disables, and a
  disabled control can't hold focus. So `BgeOnlineOnly` holds the focus its
  control had, in the same place, through a `BgeFocusPark`: the one node reads
  as focused and not enabled, Enter does nothing, and Tab goes on from there.
  The control has the focus again once it is available, if the user is still
  on it (#741).
- **Say when the control is disabled online.** A control built disabled for a
  reason other than the connection, such as another write out, a read running
  or a form with nothing to save, passes `enabled: false`. Its merged node then
  says disabled itself, which the text-contrast check needs to pass the dimmed
  label (#1123). The reason and its note stay the connection's: another reason
  is the caller's own `Semantics(hint:)` inside the wrapper. An inert control
  (`BgeInertButton`) is not `enabled: false`: its own node says so.
- **The strip waits 2 s, then holds "Back online" for 2 s.** A connection that
  drops and returns inside the wait changes nothing on screen. Controls come
  back the moment the connection does, while the strip is still saying it. The
  host removes the top inset from the content below for as long as the strip
  shows, so no app bar insets the status bar twice. The content sits in a
  semantics container of its own, because every route's modal barrier drops the
  semantics painted before it, and the strip would otherwise never reach a
  screen reader.
- **The reason shows once per row or group, and each control still carries it
  as its hint.** Wrap each control in `BgeOnlineOnly(showNote: false)` and put one
  `BgeOnlineOnlyNote` under the group. Never wrap a group in one `BgeOnlineOnly`:
  its `MergeSemantics` folds a row of chips into a single node. Nor put one
  inside a control, as on a segment's label: it is the control that loses the
  focus, so the park has to be round it. A segment's label takes the reason
  alone, `Semantics(hint: BgeConnectivityScope.onlineOnlyReasonOf(context))`.
- **Add the note only while offline.** A zero-size child still takes a
  `Column`'s `spacing`, so a note that is always in the tree leaves a gap
  online. Build it under `if (offline)`.
- **A tile carries the reason in its own merged label.** Use
  `BgeOnlineOnlyLabel` as the tile's title or a menu item's label: it adds the
  reason as a second line while offline, and the item merges both lines, so the
  reason is read once, with the item. Such a tile has no `BgeOnlineOnly` round
  it, so it takes its own `BgeFocusPark` inside a `MergeSemantics`, and a
  segmented button takes one with a `parkedLabel` (#741). Where the tile's
  label can be one line of text, a `Semantics(enabled: false)` goes between the
  two while it is disabled, as `BgeOnlineOnly` has it: a switch tile's own node
  is merged into the outer one, and the text-contrast check reads the outer
  one's own flags (#1123).
- **A menu that is open when the connection drops closes.** With every item
  disabled, Tab cannot leave the menu's panel (Escape can; measured). Own the
  menu's controller with `BgeOnlineOnlyMenu`, which closes it on the drop. One
  opened while already offline stays open, so its items can be read.
- **Popup menu items follow the scope while open.** A `PopupMenuItem` fixes
  `enabled` when the menu opens, so use `BgeOnlineOnlyPopupMenuItem`, which
  builds from the live scope. `onSelected` still guards a press that lands as
  the connection drops.
- **One tree shape, online and offline.** `BgeOnlineOnly` builds the same
  widgets either way, so the control under it keeps its element, its state and
  its semantics node when the connection flips; online its hint is empty and it
  draws nothing more. Keep the call site to one shape too: add a note with `if`
  after the content it follows, never by moving that content between parents,
  or a live region in it is announced again on every flip.

### Links

A link opens a page in the app from words that are content as well, where a
button beside them would only repeat them. The quick look's title is the
first: it opens the game's page (#798). A link out of the app, in a
description's Markdown, is a span in body text, and not this.

- **It looks like a link.** The words are `primary`, underlined in the same
  colour: the underline is the cue that isn't colour (§1). In high contrast
  (`MediaQuery.highContrastOf`) they are `onSurface`, underlined in it, as
  text there needs 7:1 and `primary` doesn't hold it on a pop-up's
  container; `onSurface` holds it on every surface role. Check `primary`
  against the surface the link sits on: it holds 4.5:1 on the quick look's
  sheet (`surfaceContainerLow`) and dialog (`surfaceContainerHigh`), but
  falls short on `surfaceDim` and `surfaceContainerHighest` in light, and
  `surfaceBright` and `surfaceContainerHighest` in dark. A test holds the
  quick look's words to 4.5:1, and 7:1 in high contrast, on both.
- **The whole text is the target**, every line it wraps to, and at least
  `minTapTarget` each way: one `InkWell` around the words, not a recognizer
  on a span, which takes the glyphs alone.
- **Ringed from the keyboard** by a `BgeFocusRing`, with `spaceSm` of room
  beside the words and `spaceXs` above and below them. The target is moved
  back by the side room at its start, so the words stay in line with the
  text above and below them, and the ring reaches into the margin before
  them, as a browser's focus outline does; only the words take a press.
  The strip moved into the margin takes none, so the target's minimum width
  is `minTapTarget` plus that room, and what takes a press still meets it.
- **No ring from a mouse.** A click draws neither the ring nor the ink's
  focus tint (`BgePointerFocus`).
- **Enter opens it**, as a tap and a screen reader's activation do.
- **Read as a link.** `Semantics(link: true)`, with the words and the tap on
  one node (`MergeSemantics`). A title that is a link is a heading as well
  (#798). The title is a pop-up's, and a pop-up is a page of its own, so
  its level is 1 (§5, #1101). On iOS and Android that node also takes
  `headingLevel: 1`, and a screen reader hears both. It is the level those
  engines read as a heading; `header: true` alone isn't one there.
  Elsewhere a node has one role and a heading wins over a link, which would
  take the way to the page away: on the web and the desktops a
  `Semantics(container: true, headingLevel: 1)` with no label of its own
  holds the link node, which has no header flag, as HTML's `<h1><a>` does.
  It is `headingLevel`, not `header: true`, which on a node with children is
  a banner landmark on the web. The desktops don't voice the level yet, so
  there the link is heard without the heading.
- **With nowhere to go, the words are plain text**: not a disabled link, as
  there is nothing to wait for.

### Error and outcome surfaces

Three screens once answered this three different ways, on contradictory
assumptions about what a SnackBar announces (#191). One rule now, and the
question it turns on is **does the screen survive the outcome?**

| Situation | Surface |
| --- | --- |
| Outcome on a screen that stays | `BgeInlineBanner` (`announce: true`) — through `BgeFormActions` when it answers a form's submit, in `BgePage.footer` when it answers an action on a long list |
| Outcome whose screen pops, or a notice belonging to no screen | bare `SnackBar`, through `replaceSnackBar` |

A failure that leaves the screen nothing else to show — the app could not
start, the session could not be checked — is not an outcome either. It *is* the
screen: `BgeErrorState` inside the page's `BgePage`, with a retry.

A state change with no outcome copy — a mode switch, a filter applied — is not
on this table. It takes a **live region on the text that changed**, per the
accessibility rules below; it does not take a `SemanticsService` announcement.

**A form's failure sits on the submit it answers.** `BgeFormActions` puts the
banner directly above the button, so a user who scrolled down to reach it reads
the answer where they pressed. At the top of the page, as auth and
create-household once had it, reading it meant being scrolled away from the
button — and on create-household, with the real theme, that long scroll was the
one a tap cuts short, leaving the banner off screen (#233).

**An outcome on a long list sits in the footer.** A form's banner sits on its
button, where the user pressed. A long list has no such place, because the
list moves on. Inside it a banner is built only near the view, so one that
lands after the user has scrolled away is neither seen nor announced; above
it, a banner takes the page from wherever they were working, and taking it
away moves every control below it up under the pointer. In `BgePage.footer`
it is always built and on screen, so its live region always fires and it
moves no row. The DataGateway page is the case (#457): what an action on the
DataGateway answered, then what an action on its language worklist answered,
stacked in the one footer, each with its own Dismiss. It is the one exception
to a banner living inside the page's scroll view, and so to having no height
cap (#228): the footer holds at most half the body and scrolls, so even a tall
banner there stays reachable. A banner there reveals itself within the
footer's own scroll view, so the page doesn't move.

On a screen with tabs, a banner that answers the whole screen rather than a
list is not this footer's: it stays above the tab bar, in the page's
`header:` (Tabs, above).

Such a footer is passed on every build, and renders nothing while there is
nothing to report. `BgePage` builds a different tree with a footer than
without one, so a footer that came and went would lose the scroll position and
the focus.

**A sliver page with a footer keeps one viewport of content built past its
edge (#457).** A footer that arrives takes room from the end of the view, so
the rows there leave it, and on a lazy list a row that far out of view is no
longer built — which loses keyboard focus on it, or on its way back to it. The
page keeps one viewport built past each edge of the view, where the default is
250dp. One is enough because a footer takes at most half the body. A page
without a footer keeps the default.

**Title a failure when some of its operation's messages state only a cause.**
"Could not reach the server. Check your connection." never says that *signing
in* failed, so sign-in and register are titled; create-household's one message
names the operation, so it is not. The rule is per operation, and
`BgeFormFailure.title` is required so that every call site writes its answer
down — `null` included.

The discriminator is survival, not form-ness. `CreateHouseholdScreen` shows
both rows: success pops the screen, so its confirmation must outlive the route
and is a SnackBar owned by the `ScaffoldMessenger` above it; failure stays put,
so it is a banner on the screen. Splitting them by "is it a form outcome?"
would have put an inline banner on a screen that is about to be destroyed.

**A banner has to be retired; a SnackBar retires itself.** This is the half
that is easy to miss on the way from one surface to the other. A SnackBar
fades after a few seconds, so nothing has to remember to remove it. A banner
is bound to state and stays until that state changes — so the bloc needs a
`FailureCleared` event, and the screen has to send it when the failure stops
describing anything the user can still see: they edited the field it
complains about, or they switched to a different form. Skip this and the user
reads a complaint about the value they just replaced, or a sign-in error
pinned above the registration form. `ServerOnboardingFailureCleared` is the
reference; auth and create-household follow it.

**An announced banner still has to be seen.** `BgeInlineBanner` is a live
region, so assistive tech reads it on appearance — which is exactly why a
banner outside the viewport used to survive review. A sighted user who had
scrolled down to reach the submit button got a button that appeared to do
nothing (#209). The banner now reveals itself on appearance, and again whenever
its copy changes, so no call site re-decides it: it leads with **its own top
edge**, landing one spacing step below the viewport start rather than flush
against it — `BgePage` keeps its content inset inside the scroll view, so a
flush reveal scrolls that inset away and the banner ends up against the app
bar, reading as clipped. Four consequences worth knowing:

- **The top edge, not the whole banner.** At 200% text scale a single error
  string can be taller than the viewport — measured, `serverAddErrorClientTooNew`
  is 816dp against a 480dp one. Centring the reveal would show the middle of a
  wrapped sentence. (It may be that tall on purpose: it sits inside the
  page's scroll view, which scrolls past a tall banner like any other
  content, so #228 decided against a height cap.)
- **Pass `reveal: false` for a *persistent* banner** — one that stays on a
  screen as furniture, not news. It scrolls itself into view on every mount,
  which fights a restored scroll position. The offline indicator is not one:
  it is `BgeOfflineStrip`, hosted by the shell at the top of the window, outside
  any page's scroll view. A banner built **lazily inside a list**
  needs no flag: a row is never treated as an arriving outcome, because a
  forgotten flag there would make the list unusable rather than merely
  unhelpful.
- **A host that shows several outcomes at once passes `reveal: false` too**
  (#595). The picks pop-up runs one import per game, and each game's banner
  scrolling itself into view would fight the others and the user's own scroll.
  The pinned summary in its footer is the outcome signal, and the only live
  region there.
- **It needs a vertical scroll view to work.** Unlike `announce`, which always
  annotates the semantics node, reveal acts on the nearest enclosing vertical
  scroll view and is a silent no-op without one — it does not walk outward
  through nested ones. A screen that hosts a banner outside a scroll view, or
  inside a nested one, keeps it in view itself. `BgePage` supplies exactly one,
  which is why every current call site gets this for free.

Reveal is opt-out for the same reason `announce` is: an accessibility guarantee
that each call site has to remember is one that some call site will forget.

**Never wrap a SnackBar in `Semantics(liveRegion: true)`.** Flutter already
does — `snack_bar.dart` wraps every SnackBar in
`Semantics(container: true, liveRegion: true)`, unconditionally, with no
opt-out. Adding another nests a live region inside a live region, which makes
assistive tech announce twice; the same stutter `BgeTextField` documents. This
was verified in the SDK, not assumed — the two screens that disagreed about it
could not both be right.

**A new SnackBar replaces the one showing.** Every bar goes through
`messenger.replaceSnackBar(message)`. A queued bar replays an outcome that is
no longer news, for its full display window (the copy button stacked three for
over fifteen seconds, #341). A refused write is never lost this way, because
its copy sends the user to the home screen's review list (#190). One narrow
loss is accepted: a failure whose bar is its only word is lost if another
outcome replaces it within its display window. Today that is a failure said
once the user has left what started it: any said late under the rule below,
an add to the collection or of a copy whose sheet was dismissed mid-way,
which the sheet says itself, and an edit of a copy whose sheet was, which
its page says (#1134). It is also a range the game filter sheet drops as it
closes. Failures that arrive together must share one bar, as the filter
sheet's dropped ranges do, or each replaces the last. A new failure that
can't afford the loss needs a lasting home, as refused writes have, rather
than the bar. The enforcement test rejects a raw `showSnackBar`, called or
torn off (#343).

**A screen that saves and then leaves owns its save past the route.** It makes
its bloc in its `State` and provides it with `BlocProvider.value`, so the
route's provider doesn't close it mid-save. When it makes the bloc it takes
the `SessionLease` of the session the bloc's repository came from, never one
a later build holds, and makes a `SessionMessenger` that asks it. In
`dispose` it hands the bloc and that messenger's `say` to `closeWhenSettled`.
A save the user walked away from is still said, success or failure, in a
SnackBar on the page they went to. It never navigates (#464), and it is
never said once its session has ended (#694).

Every bar such a screen says goes through its `SessionMessenger`, which asks
that lease first, whether the route is mounted or gone. The shell ends a
session in the same turn it routes away, on sign-out or a switch of user:
`UserSessionScope.deactivate` ends the lease before it queues the teardown.
A leaving route stays mounted through its exit transition, so a bar said
there without asking would reach the next account. While the route is
leaving, popped or removed rather than covered (`ModalRoute.isActiveOf`
reads false), the screen says what it would say late, and nothing else: a
failure too, since its banner is on a page the user has left, and it never
navigates. By `dispose` that save has settled, so `closeWhenSettled` closes
without a word, and nothing is said twice.

The bar goes to the messenger the screen sits under, captured while it is
mounted. Since #414 the shell's page area has its own, so replacement holds
per messenger: a bar replaces those on its own messenger, and late outcomes
can't pile up within it. A late outcome is said only while that messenger
is mounted. Because the bar is then a failure's only word, it falls under
the accepted loss above.

**Fields that are not prose** — URLs, hostnames, emails, IDs, codes — must set
`autocorrect: false` and `enableSuggestions: false`. An autocorrected server
address fails in a way the user cannot diagnose, because the field still shows
what they think they typed.

**Adding a widget to `ui`:** wait until a second call site wants it. The package
previously carried ~30 speculative dependencies (rive, lottie, fl_chart…) for
widgets that were never built, and every feature package would have pulled them
into all three app binaries. An exception is a decision, recorded with its
reason in `ui.dart`'s library doc.

---

## 5. Accessibility — non-negotiable

These are not aspirations; each is enforced somewhere.

- **48dp minimum tap target** (`minTapTarget`, WCAG 2.5.5). Theme-wide via
  `MaterialTapTargetSize.padded`, on desktop too — pointer precision does not
  remove the motor-accessibility need.
- **AA contrast** on every authored pair (4.5:1; 7:1 in high contrast), and on
  body text against **every** surface-family role.
- **200% text scale** (`BgeTextScale.maxScaleFactor`, WCAG 1.4.4). Test new
  screens at 320dp × 2.0 — that combination is where layouts break, and it is
  the user the feature was for.
- **Reduced motion** — resolve every duration through `BgeMotion.durationOf`,
  or `BgeMotion.reduceMotionOf` where a route holds the times (#1096).
  Easing comes from `BgeMotion.enter` / `.exit` / `.standard` / `.emphasized`;
  a duration alone does not describe a motion, and the same 300ms reads as
  mechanical on a linear curve and deliberate on a decelerating one.
  - **Chips.** Every Material chip (`Chip`, `FilterChip`, `ChoiceChip`, `InputChip`,
    `ActionChip`, `RawChip`) passes
    `chipAnimationStyle: BgeMotion.chipAnimationStyleOf(context)`, so a chip's
    select, enable and drawer animations follow `MediaQuery.disableAnimations`
    and take no time (#772). Without it they ignore that setting, and the
    platform flag only shortens them. A chip reads the style when it is first
    built, so a change to the setting reaches chips built after it; one
    already on screen keeps its times until it is rebuilt from scratch. The
    design-system test flags a chip that does not pass it. Two short effects are hard-coded in Flutter, and the platform
    flag shortens them but never removes them; neither moves anything: the
    75ms border and colour morph of a chip's `Material` on select, and the
    150ms fade where a live chip gains or loses its avatar or delete icon (the
    RSVP chip's saving spinner, and the invitees' delete icons while saving).
- **Visible focus** — `focusOutlineWidth`, never removed. Text fields get a
  border that wide. Filled, tonal, icon, text, outlined and elevated buttons
  get a `primary` ring on keyboard focus only (#644): `focusRingGap` outside
  the shape on filled, tonal and icon buttons, and inside the edge on text,
  outlined and elevated buttons, which Flutter clips to their shape. Like every
  ring, it hides after a mouse press (below). An
  outside ring reaches 4dp past the shape. A scroll view's edge is handled:
  once keyboard focus has brought the button into view, the ring scrolls
  the rest of itself in. Keep
  any other clipping edge, such as a clipping card's, at least that far from
  such a button. A button
  that sets its own shape passes it to `BgeButtonFocusRing.builder` in its
  style, or the ring keeps the theme's. On a toned container, as in a banner,
  the ring takes the container's
  foreground, since `primary` was never solved against it.
- **Every other control we can wrap gets the same ring** (#758): a
  `focusOutlineWidth` ring on keyboard focus only, from `BgeFocusRing`.
  - **List rows.** Every tappable `ListTile`, `CheckboxListTile`,
    `SwitchListTile` and `RadioListTile` sits in `BgeRowFocusRing`. The ring
    is drawn inside the row's box with `radiusMd` corners, so outlined and
    plain rows look the same. The ink's tint alone stands about 1.3:1 from
    the row at rest, which a keyboard user can't find. A tile with no tap is
    no focus stop, and gets no ring. The ring is the tile's own, so it goes
    while focus is on a control inside the row, such as a menu button in
    `trailing`, which draws its own. A tile with no content padding, whose
    title runs to the box's sides, sets `outsideSides`: the ring is drawn
    outside the box at the sides, clear of the title, in the room the page's,
    sheet's or dialog's padding leaves.
  - **Extended floating action buttons** are `BgeExtendedFab` (#760). The
    ring sits inside the button's edge, because the page that scrolls under
    a floating button can be any colour. It is `primary` where that stands
    3:1 on the button's fill, and otherwise the fill's foreground.
  - **Rings over pictures** draw two tones side by side, 9:1 apart
    (`BgeFocusRing.overPicture`, #812). Artwork can be any colour, and at
    9:1 one tone stands 3:1 from whatever is beside the ring. The tones are
    `primary` and `surface` where those stand 9:1 apart, and otherwise
    `onSurface` and `surface`, as in all four shipped themes. A ring needs
    them when any part of it, or the gap inside it, lies on a picture: the
    cover tile's and the expansions badge's do. A ring on a theme's surfaces
    holds its contrast through the palette, and draws one tone.
- **A mouse or trackpad press anywhere hides every ring**, the buttons',
  rows', FABs' and covers' alike, until the next key press with no Control,
  Alt or Meta held (`BgePointerPressed`, #758). Focus a dialog hands back
  after a click, or that code moves, stays unringed. **Fills don't read
  that flag**: a focus fill follows `FocusManager.highlightMode` alone, as
  Material's do, showing and going as the mode changes while the control
  keeps focus. A navigation destination's fill is its ink well's focus
  highlight, which follows the mode by itself. A segment's fill and label
  are its theme's colours, which it resolves again only as its own states
  change, so the app root's lease (`BgeFocusLease`) rebuilds the focused
  segment as the mode changes: a touch takes the fill away, and a key
  press brings it back.
- **A navigation destination's focus is a fill alone**, so the fill stands
  3:1 clear of the bar behind it (#644), and the destination's unselected
  icon, set to `onSurface`, stands 3:1 clear of the fill (WCAG 1.4.11):
  `BgeNavigationFocus` holds both, solved by `BgeFocusFill`. The bar takes
  them from the theme. The rail reads the nearest `focusColor`, which the
  theme leaves alone so that no other ink well changes, and `NavigationShell`
  sets it around the rail only. A palette where no fill passes reports it
  instead of leaving the icon on a fill of its own colour. A focused
  *selected* destination is still under 3:1: the fill paints over its
  indicator, and no colour stands clear of that while carrying both icons
  (#909).
- **A focused segment is filled, and its label changes with the fill.** A
  `SegmentedButton` segment can't take a ring from the theme, so the theme
  paints the segment's `backgroundColor` with a fill 3:1 from its rest and
  sets the label 4.5:1 on it, in one build, so they can't come apart. The
  look is an inverse chip: `onInverseSurface` on the fill in all four themes.
  A selected segment can't keep `onSecondaryContainer`, since no fill stands
  clear of `secondaryContainer` and keeps that label readable. The fill holds
  over the page, a sheet and a dialog, and under a resting mouse (#759).
- **A chip's focus is a ring its theme's side draws**, `focusOutlineWidth`
  wide (#761). It is `primary` on an unselected chip. On a selected chip it
  is `primary` only where that holds 3:1 under the chip's focus and hover
  tints, and otherwise `onSecondaryContainer`: light, dark and
  high-contrast dark take `onSecondaryContainer`, high-contrast light keeps
  `primary`. A side has no lifecycle, so the app root holds the pointer flag
  and rebuilds the focused chip when it changes, and the ring hides after a
  mouse press like every other. Under a resting mouse every ring still
  stands 3:1 on its chip's fill. #761 fixes the unselected ring to
  `primary`; in a dialog in dark, the ring's outer half stands 4.77:1 on
  the dialog, and its inner half 3.52:1 on the hovered chip (see #761).
- **Still open.** Drawer destinations show focus by a fill alone, since no
  fill passes on both the drawer and a selected entry: the decision goes
  back to #414, and #761 holds the numbers. The date and time pickers stay
  as Material draws them, because no passing fill exists for the day grid
  and the time dial never reports focus: also #761. The drawer's button
  entries are ringed (#758).
- **The release-time audit script** is
  [`ACCESSIBILITY_AUDIT.md`](ACCESSIBILITY_AUDIT.md): what the automated checks
  cover, and the manual screen-reader walk for each platform.
- **No meaning by color alone.**
- **Every heading has a level**, from `BgeHeading`, `BgePage` or `BgeShelf`,
  and the level follows the page outline in #1101: the app bar's title is 1,
  the body is 2 and deeper, and a pop-up's title is 1. `BgePage` sets its
  title's level, and an empty `SizedBox` title adds no heading. A
  `BgeShelf`'s heading is 2 unless its `headingLevel:` says otherwise.
  On Android (checked with TalkBack) and, per the engine source, on iOS, a
  node is a heading only with a level; `header: true` alone isn't one.
- **Live regions, not `SemanticsService.announce`** — announcement events are
  deprecated on Android because they force TalkBack to clear its speech queue.
- **Disable, don't hide**, in-flight controls, and keep their accessible name. A
  control that vanishes mid-interaction moves focus and loses the user's place.
  One that must keep focus through its own action — the refresh banner's retry,
  the household member menu, the poll's retry — stays enabled and ignores
  presses instead, because a disabled Material button cannot hold focus (#607).
  A button builds that from `BgeInertButton`. Those named are examples of the
  rule, not a complete list: the data gateway detail's interview button and
  capability switches (#457, #660), the auth screen's provider buttons while a
  sign-in is open (#583), and the household edit form's language button while
  the form saves, which as the language field's control goes read-only with
  the fields (§4, #123), stay enabled and inert the same way. One made
  unavailable by anything else, no connection, another control's write or a
  read, is disabled, and keeps the user's place: `BgeOnlineOnly` holds its
  focus where it is, and a control with no such wrapper takes a `BgeFocusPark`
  (#741). `BgeSubmitButton` still disables itself while it sends, and inside
  `BgeOnlineOnly` the park keeps its place through that too. Neither is for a
  text field, which goes read-only.

---

## 6. Theming and customization

`BgeTheme` builds from a `BgePalette`. `BgePalette.storm` is the only one today
and is the default everywhere.

```dart
BgeTheme.light()              // cached; the shell resolves this every build
BgeTheme.from(myPalette)      // NOT cached — hold the result
```

The caching distinction is load-bearing: the shell resolves
`widget.theme ?? BgeTheme.light()` on every `BgeApp` rebuild, and a fresh
`ThemeData` per build would hand `MaterialApp` a new theme identity each time
and repropagate `Theme` to the whole subtree.

`BgeLineColors` sits beside `BgeStatusColors` as a role set derived from the
scheme, so any palette inherits it and needs nothing more (#659). `separator`
is `outline`, for a divider such as the events overview's, and never `error`.
`rowOutline` is `outlineVariant`, or `outline` in high contrast, for
`BgeOutlinedRow`. `outlineVariant` is 1.70:1 against `surface` in light and
1.72:1 in dark, below 3:1; that is accepted because the gap and each row's own
text separate rows too (#647).

Any new palette must clear the same bar the default does — AA/AAA contrast on
authored pairs, `Oklch.minAccentSeparation` between tertiary and error, and
legible body text on every surface role.

---

## 7. Checklist for a new screen

- [ ] Built on `BgePage` — `BgePage.slivers` for a list surface, the box
      constructor otherwise
- [ ] The primary action is inline at the end of the form, unless the page is
      a flow step, a long review surface or a long picker, which pin it with
      `footer:`, as does an outcome on a long list; a page that pins is
      listed in "Where the primary action goes"
- [ ] Measure: `width: BgePageWidth.pane` for rows that are a label plus a
      trailing control; `BgePageWidth.wide` for rows set side by side at
      `expanded`; the default 480 for prose, and for a surface mixing prose
      with rows
- [ ] Dialogs set no width: the theme caps them at the reading measure. A
      calendar range picker is the exception, and lifts the cap
- [ ] A breakpoint changes a layout's form, never its width, and is read
      through `BgeWindowClass`, never a `LayoutBuilder` or a width compared by
      hand
- [ ] A top-level screen is a destination of the navigation shell or an entry
      of its menu, not only a button on another page, and its route wraps its
      page in `BgeTopLevelRoute` (#611)
- [ ] A dialog opens through `showBgeDialog`, whose `AlertDialog` passes the
      same `semanticLabel`, and a sheet or pop-up through `showBgePopup`. Both
      go on the root navigator, over the shell's bar or rail (#414). The
      enforcement test fails a raw `showDialog`, a raw `showModalBottomSheet`
      or an `AlertDialog` without `semanticLabel` outside `packages/ui` (#762)
- [ ] A heading is a `BgeHeading` (or `BgePage`'s and `BgeShelf`'s own), with
      its level from the page outline (#1101). The enforcement test's
      `raw-heading` rule fails a raw `Semantics(header: true)` or
      `headingLevel:` outside `packages/ui`
- [ ] A list surface passes `semanticChildCount` — the count it currently
      holds, grown as pages arrive, never left null on a known list
- [ ] A list whose rows can leave or move is a `BgeKeyedSliverList`, keyed by
      the row's id; the row itself does not carry the key (#549). One whose
      rows go two to a line at `expanded` keeps the same for each row: its
      key, its index among the rows, and its state as it moves between lines
      (`EventGamesRowLines`, #949). A grid whose tiles can leave or move is a
      `BgeKeyedSliverGrid`
- [ ] Tabs only for views that are each a destination: Material's `TabBar`,
      labels that scale down, banners above the bar in the page's `header:`,
      and a selected tab held above the screen's rebuilds (Tabs, above)
- [ ] Loading, empty and failure states use the shared widgets
      (`BgeLoadingState`, `BgeEmptyState`, `BgeErrorState`), in a
      `BgeStateSliver` on a sliver page
- [ ] Direct-write controls are gated offline through `BgeOnlineOnly`, which
      is told when they are disabled online too (`enabled`); queued writes are
      not
- [ ] A drag-interactive surface (a scroller the mouse can drag, a reorderable
      list, a slider, a swipe to dismiss) wraps itself in
      `SelectionContainer.disabled`, and is checked with a mouse on a desktop
      platform (#338)
- [ ] Spacing from `BgeGap` / `BgeTokens`; no literals
- [ ] Colors from `Theme.of(context).colorScheme`; no `Colors.*`
- [ ] Type from `Theme.of(context).textTheme`
- [ ] Forms use `BgeTextField`, `BgeDropdownField` + `BgeSubmitButton`
- [ ] A submit that can fail on a screen that stays is wrapped in
      `BgeFormActions`, with its `title` decided by the rule above
- [ ] A rejected submit calls `rejectSubmit()`
- [ ] Outcomes follow the surface rule above — banner if the screen stays,
      `replaceSnackBar` if it pops, and never a SnackBar inside a live region
- [ ] A form that saves and then leaves closes its bloc through
      `closeWhenSettled`, and says every bar through a `SessionMessenger`
      that asks its session's lease
- [ ] A banner is retired when its failure stops applying (edit, mode switch)
- [ ] Arriving outcome banners are left to reveal themselves; `reveal: false`
      only for a persistent one, or in a host that shows several outcomes at
      once under a pinned summary (#595)
- [ ] Status uses `BgeStatusColors` **with its icon**
- [ ] Rows the sync queue owns show `BgeSyncBadge` from
      `BgeSyncStatusScope.stateOf`
- [ ] Checked at 320dp and 200% text scale
- [ ] Checked in dark, light, and high contrast
- [ ] A test file in the screen's package has a `group('accessibility audit')`
      naming the screen (`melos run check:a11y-audit`)
- [ ] Strings are ARB-backed with an `@key` description
- [ ] `melos run test` and `melos run test:goldens` pass
