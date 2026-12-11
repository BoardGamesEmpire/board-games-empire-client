/// Reusable, presentation-only widgets.
///
/// Convention for this package: widgets receive localized strings and state as
/// parameters — no localization delegates, no blocs, no repository types.
/// Wiring those is the consuming layer's job (`app_shell` for shell chrome,
/// feature packages for their screens).
///
/// Everything here is justified by duplication that already existed, and the
/// migration is complete rather than aspirational — `BgePage` is used by
/// every page-shaped screen, at 71 call sites in `lib/`, `BgeSubmitButton` by
/// all 6 submit controls,
/// `BgeTextField` by every form field in 29 files (#165), `BgeDropdownField`
/// by all 4 form menus (#649), `BgeErrorState` by every whole-surface retry
/// view, at 32 call sites in `lib/` (#102), `BgeFormActions` by every form
/// that shows a submit's failure, at 16 call sites in `lib/` (#211),
/// `rejectSubmit` by the forms that refuse a submit, at 23 call sites in
/// `lib/` (#230),
/// `ReadAgainWhenUncovered` by all 3 screens that read the
/// server again when uncovered (#41, #455), `BgeKeyedSliverList` by the
/// nine row lists #549 covers and the lists built since, at 16 call sites in
/// `lib/`, `BgeShelf` by the home page's game sections and
/// its events (#615, #669), `BgeFocusRing` by the game covers and the event
/// cards on them (#669), `BgePointerFocus` by those covers, which take focus
/// from a tap (#707), and by every `BgeRowFocusRing`, whose rows take focus
/// from a tap only with `focusOnTap` (#709, #758), `BgeRowFocusRing` by
/// every tappable `ListTile` and selection tile outside `packages/ui`, 45
/// call sites (#758),
/// `BgeCoverTile` by
/// the home shelves' covers and the Games and Collection grids' tiles (#707,
/// #710), `BgeKeyedSliverGrid`,
/// `bgeCoverGridDelegate`, `BgeLayoutToggle` and `BgeRememberedLayout` by
/// those two grids and their list or thumbnails choice (#710),
/// `BgeUnfoldingCoverGrid` by the same two grids, which open a base game's
/// expansions under its row (#711),
/// `BgeFocusHandoffScope` and `BgeFocusHandoff` by the Games and Collection
/// lists and grids, whose games change form (#769, #711),
/// `handFocusOnAfterFrame` and `focusAndShow` by the 16 post-frame hand-offs
/// and 6 direct ones of the admin dashboard, the staff households list,
/// the household list, detail and invite list, the DataGateway list, detail
/// and worklist, the notifications list and row, and the catalog's search
/// (#745, #741),
/// `keepFocusShownAfterFrame` by `BgeFormActions`, the profile form and the
/// settings groups, whose notices arrive above a focused Save (#741),
/// `BgeHeadingAnchor` by the household list and the invite inbox, whose
/// headings the household screen asks for with `handFocusToHeadingBeneath`
/// as it leaves after a Leave or a Delete (#743),
/// `BgeRefreshBanner` by the 8 stale-data banners, on 4 lists, 2 detail
/// screens, the home events section and the catalog's from-cache screens and
/// quick look (#573, #607), `BgeRefreshButton` by the 3 lists with a Refresh
/// action: the household and collection lists, which a pull refreshes too,
/// and the API key list, which takes no pull, at 3 call sites in `lib/`
/// (#314, #717, #1028), `BgeInertButton` by buttons that keep focus while
/// they can do nothing, at 30 call sites in `lib/` (#607, #807),
/// `BgeExtendedFab` by all 7 extended floating buttons, which it rings
/// inside their edge on keyboard focus (#760) and whose label, a
/// `BgeFabLabel`, it keeps on screen at large text (#50), `replaceSnackBar`
/// by every SnackBar, at 8 uses in `lib/` (#343, #413), `closeWhenSettled`
/// by the 12 screens and sheets that save and then leave, at 13 call sites
/// in `lib/`, two of them the household settings screen's Leave and Delete,
/// all outside this package (#464, #477),
/// `SessionMessenger` by those 12, the collection's add sheet and the
/// household's Recently deleted list, which say every bar through it, at 14
/// constructor calls in `lib/`, all outside this package (#464, #694, #413),
/// and
/// `BgeLoadingState`, `BgeEmptyState` and `BgeStateSliver` by the loading,
/// empty and denied surfaces of the feature screens, at 40, 51 and 74 call
/// sites in `lib/` (#49, #807). `BgeOnlineOnly`, `BgeOnlineOnlyLabel`,
/// `BgeOnlineOnlyNote`, `BgeOnlineOnlyMenu` and `BgeOnlineOnlyPopupMenuItem`
/// are on the controls that write straight to the server, at 38, 13, 10, 4
/// and 4 call sites in `lib/` (#49, #807). Each `lib/` count is of
/// constructor calls in every package, this one included: 3 of
/// `BgeInertButton`'s, 1 of `BgeOnlineOnlyLabel`'s and 1 of
/// `BgeOnlineOnlyNote`'s are inside this package's own widgets.
/// `BgeMenuButton` is both of the navigation shell's menu buttons, a first
/// page's and the rail's (#414).
/// `showBgeDialog` opens every dialog the app pushes, at 24 call sites in
/// `lib/`, all outside this package (#762, #1096).
/// `replaceSnackBar`'s 8 uses are 7 method calls and the filter sheet's one
/// tear-off. One of the calls is inside this package, in `SessionMessenger`,
/// which every screen that saves and then leaves says its bars through, and
/// which hides a bar it said once that bar's session has ended (#413).
///
/// Two surfaces deliberately do NOT use `BgePage`: `CrashReportPrompt` and
/// `BuildErrorView` render above the navigator with no `Scaffold` of their
/// own, so they are not pages. They share only the width constraint, which
/// they take from `BgeTokens.contentMaxWidth`.
///
/// New widgets belong here once a second call site wants them — not in
/// anticipation of one. Four exceptions, each by decision and told below:
/// `showBgePopup`, `BgeSearchField`, `BgeSyncStatusRelayScope` and
/// `BgeDangerZone`.
/// `showBgePopup` came here with one call site, the game quick look, because
/// #707 placed the sheet-or-dialog launcher in this package for #709's
/// picker to open the same way. That picker, the collection entry picker, is
/// now its second.
/// `BgePopupCoverObserver` is part of it: the navigation shell installs one
/// on its nested navigator, so a pop-up opened from a page there hears of
/// the pages it opens (#414).
/// `BgeSearchField` came here with #715, whose Collection list was its one
/// call site, because #516's two lists, an event's Games tab and its Offer
/// games page, were designed with it to filter the same way as the user types.
/// Those two are its second and third.
/// `BgeSwitchField` moved here from the collection entry sheet, which has two
/// of them, for the server settings' reset-password switch, which #807 adds
/// in the same change: its third call site.
/// `BgeAvatar` came with #547 for two call sites at once, the household roster
/// and the event attendee rows, which name a person the same way (#603).
/// `BgeFieldNote` came with #547 for two call sites at once, the line under
/// the reach menu on the event form and on the profile form.
/// `BgeSyncBadge` and `BgeSyncStatusScope` came with #47 for every row the
/// sync queue owns at once: the household list's private badge, generalised,
/// the offer page's not-synced reason, and the collection and event rows,
/// which said nothing before. `BgeSyncMark` is part of them: `BgeCoverTile`
/// draws it, for a cover in the Collection grid, which has no room for the
/// badge's words. `BgeSyncStatusRelayScope` and `BgeSyncStatusData` came
/// with #960 for one call site, the collection entry picker, by that
/// issue's decision: they put the session's scope back over a pop-up on the
/// root navigator, which is above it, and belong beside the scope.
/// `BgeNestedRowsBox` came with #1048 for two call sites at once, the Games
/// and Collection lists, which hold a base game's expansions in it once
/// there are more than four.
/// `BgeExpansionsRow` came with #1048 for three call sites at once, the
/// Games list's row and the Collection list's entry and stack rows, which
/// carry a base game's 🧩 control at their end. `foldNested`, `BgeOpenRows`
/// and `BgeFoldedHandoffs` came with it for two call sites each, the Games
/// and Collection lists, which lay out, hold open and hand focus across a
/// base game's nested rows the same way.
/// `BgeOuterRoute` came with #1012 for two call sites at once, the auth shell
/// and the navigation shell inside it, whose pages are on navigators of their
/// own and don't otherwise hear of the pop-ups over the root one.
/// `BgePinnedFooter` came out of `BgePage` with #1037, for its second call
/// site: the catalog's quick look, a pop-up that pins a counting action
/// under its own scroll view and holds its footer to the page's rules.
/// `BgeDangerZone` came with #1272 for one call site, the household settings
/// screen, by that issue's decision: it is the shared section that every
/// settings screen's destructive actions go in, last on the page, so each
/// screen that gains one outlines and heads it the same way.
library;

export 'src/banners/bge_inline_banner.dart';
export 'src/banners/bge_offline_strip.dart';
export 'src/banners/bge_refresh_banner.dart';
export 'src/banners/bge_snack_bars.dart';
export 'src/banners/unverified_session_banner.dart';
export 'src/buttons/bge_extended_fab.dart';
export 'src/buttons/bge_fab_label.dart';
export 'src/buttons/bge_inert_button.dart';
export 'src/buttons/bge_refresh_button.dart';
export 'src/buttons/bge_submit_button.dart';
export 'src/connectivity/bge_connectivity_scope.dart';
export 'src/connectivity/bge_online_only.dart';
export 'src/connectivity/bge_online_only_menu.dart';
export 'src/connectivity/bge_online_only_popup_menu_item.dart';
export 'src/focus/bge_focus_handoff.dart';
export 'src/focus/bge_focus_park.dart';
export 'src/focus/bge_focus_ring.dart';
export 'src/focus/bge_heading_anchor.dart';
export 'src/focus/bge_pointer_focus.dart';
export 'src/focus/bge_row_focus_ring.dart';
export 'src/focus/focus_is_free.dart';
export 'src/focus/hand_focus_on.dart';
export 'src/focus/keep_focus_shown.dart';
export 'src/forms/bge_dropdown_field.dart';
export 'src/forms/bge_field_note.dart';
export 'src/forms/bge_form_actions.dart';
export 'src/forms/bge_rejected_submit.dart';
export 'src/forms/bge_search_field.dart';
export 'src/forms/bge_switch_field.dart';
export 'src/forms/bge_text_field.dart';
export 'src/images/bge_avatar.dart';
export 'src/images/bge_cover_expansions.dart' show BgeCoverExpansions;
export 'src/images/bge_cover_tile.dart';
export 'src/images/bge_image_source.dart';
export 'src/images/bge_stack_marker.dart';
export 'src/images/bge_thumbnail.dart';
export 'src/layout/bge_danger_zone.dart';
export 'src/layout/bge_heading.dart';
export 'src/layout/bge_keyed_sliver_grid.dart';
export 'src/layout/bge_keyed_sliver_list.dart';
export 'src/layout/bge_layout_toggle.dart';
export 'src/layout/bge_navigation_menu.dart';
export 'src/layout/bge_nested_rows_box.dart';
export 'src/layout/bge_outlined_row.dart';
export 'src/layout/bge_page.dart';
export 'src/layout/bge_pinned_footer.dart';
export 'src/layout/bge_row_expansions.dart';
export 'src/layout/bge_shelf.dart';
export 'src/layout/bge_unfolding_cover_grid.dart';
export 'src/popups/bge_dialog.dart';
export 'src/popups/bge_popup.dart';
export 'src/popups/bge_web_semantics.dart';
export 'src/routes/any_route_over.dart';
export 'src/routes/bge_outer_route.dart';
export 'src/routes/close_when_settled.dart';
export 'src/routes/read_again_when_uncovered.dart';
export 'src/routes/session_messenger.dart';
export 'src/states/bge_empty_state.dart';
export 'src/states/bge_error_state.dart';
export 'src/states/bge_loading_state.dart';
export 'src/states/bge_state_sliver.dart';
export 'src/sync/bge_sync_badge.dart';
export 'src/sync/bge_sync_status_relay.dart';
export 'src/sync/bge_sync_status_scope.dart';
