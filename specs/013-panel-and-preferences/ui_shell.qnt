// -*- mode: Bluespec; -*-
// Quint model for P3 013-panel-and-preferences (a copy of the 011 model
// `specs/011-ui-redesign/ui_shell.qnt`, which stays as it is):
// exclusivity of the things that open over the window (FR-028, UI-032), the
// Esc order, the new shortcuts (FR-020), the "?" tooltips (FR-021), and the
// redraw guarantee for every one of those transitions.
//
// What 013 changes against the 011 copy (013 plan.md 「Quint のモデルの要否」,
// the three points A-C, and D added by T044):
//   A. `CmdSettings` opens a modal (`Preferences`) instead of the settings
//      card. The card is gone: the field `settings_card`, the tip owner
//      `OfCard`, the hover `HoverCard`, the action `clickCardInside` and the
//      witness `witnessNoCardHelp` are removed with it. The preferences
//      modal has a "?" (a child tip) but no text field, so the 011 helper
//      `topHasHelp` is split: `topHasHelp` (a "?" and hover) now includes
//      `Preferences`, `topHasText` (text focus) does not.
//   B. The dropdowns (the variable of the right panel, the time variable of
//      the playback bar) are a new transient counted by `openCount`. They
//      behave like the FPS popup: opening one closes the other transients,
//      none opens while a modal is open, choosing a row closes it.
//   C. The tooltip shown when the pointer is over a control is the same
//      `hover` as the "?" of 011 (`HoverShell` for the shell, `HoverModal`
//      for the top modal only while a modal is open). Only the meaning of
//      the two values widens; the transitions stay.
//   D. (T044, the team's decision of 2026-12-18, after US6 was added) The
//      panel toggles (Ctrl+B, 「左のパネル」「右のパネル」, the panel strip's
//      button; 013 FR-029) are split from `CmdToggle` as `CmdPanels`. Ctrl+B
//      closes every open transient, so that a dropdown / pinned "?" of a
//      panel never stays open over a panel that is gone. The folding of a
//      section and the drag of a pane border (013 FR-028 / FR-030) are not
//      modeled (tasks.md T044).
//
// Sources: 013 plan.md 「Quint のモデルの要否」, 013 data-model.md 1.1 / 1.4 /
// 4, 013 contracts/gui-behavior.md 3 / 5 / 6; for the rest the 011 sources:
// 011 data-model.md 5.2 / 6.1 / 6.2, 011 spec.md FR-013 / FR-020 / FR-021 /
// FR-028 / FR-029 and its Clarifications.
//
// Everything here changes on the main thread only. The model is about the
// combinations (open thing x modal x event), not about concurrency.
//
// Relation to the older models (they stay as they are):
//   - 003 `ui_viewport.qnt`: `uiRedrawConsistencyInv` is carried over as is.
//   - 005 `layer_sync.qnt`: `popupExclusivityInv` (a modal closes the FPS
//     popup) is carried over as `modalExclusivityInv`, widened from the FPS
//     popup to the five kinds of `Transient`.
//   - 008 `export_progress.qnt`: what happens to input and to the close
//     request while the export runs. Here the export is only the modal value
//     `Exporting`; a quit asked for during it is not modeled (008 FR-002).
//
// Modeled state:
//   - `Transient` (data-model 6.1) is NOT one variable of a sum type: each
//     kind has its own field, and "at most one" is an invariant over their
//     count (plan: do not lean on the type).
//   - `child_tip`: the pinned tooltip inside a modal. It records its parent
//     so that a tip that outlives its parent is visible.
//   - `hover`: where the hovered "?" or control is (shell, top modal).
//   - `modal` plus `picker_over`: the folder picker that opens over the
//     export modal (`closeTopModal` in studio_overlay.zig closes it first).
//   - `text_focus`: a text field of the picker / export modal has the focus.
//   - `quit_requested`, and the 003-style `ui_drawn` / `needs_redraw`.
//   - ghost variables (`last_event`, `prev_ui`, ...) so that properties of a
//     step ("Esc never quits", "a blocked shortcut changes nothing") and the
//     reachability witnesses can be written as state predicates. They are not
//     part of what is compared for the redraw.
//
// Not modeled:
//   - which menu item / which help topic / which preferences category /
//     which row of a dropdown: one value per kind of result.
//   - Space, arrows, `[` `]`, Ctrl+Z (FR-013): they never change this state.
//   - a press on another control while something is open ("the control acts
//     as usual", data-model 6.2): it is the open-action of that control.
//   - geometry, time, Disabled items.
//
// Readings: where the documents leave a case open, a `pure val` below picks
// one reading; the other one is checked by flipping the value in a copy.
//
// Invariants:
//   1. transientExclusiveInv: at most one of menu / FPS popup / pinned
//      tooltip / dropdown / help card is open (FR-028).
//   2. modalExclusivityInv: while a modal is open no transient is open
//      (005 `popupExclusivityInv`, widened).
//   3. childTipParentInv: a child tip exists only while its parent is open
//      and on top; the same for the hovered "?" (`hoverOwnerInv`).
//   4. exportingCleanInv: while exporting there is no transient, no tooltip
//      of any kind, no text focus.
//   5. escNeverQuitsInv / escOneLayerInv / escTipFirstInv: Esc never quits,
//      closes exactly one layer (nothing when nothing is open or while
//      exporting), and a child tip goes before its parent (UI-018, FR-028).
//   6. shortcutBlockedInv: a new shortcut pressed during text input or while
//      a modal is open changes nothing (FR-020).
//   7. uiRedrawConsistencyInv: a changed state has `needs_redraw` until it
//      is drawn (003).
//   8. shapeInv: the folder picker is only over the export modal, text focus
//      only in a picker / export modal, and at most one pinned tooltip
//      (transient or child) exists (FR-021).
module ui_shell {
  type Menu = NoMenu | MenuFile | MenuEdit | MenuView | MenuHelp
  // 013 A: `Preferences` is the preferences modal.
  type Modal = NoModal | Picker | ExportConfig | Exporting | ExportDone | ExportFailed | Preferences
  // 013 B: the open dropdown (`Transient.dropdown`, `DropdownKind`).
  type Dropdown = NoDropdown | DdScalar | DdTimeAxis
  // Parent of the pinned tooltip inside a modal.
  type TipOwner = NoTip | OfModal | OfFolderPicker
  // Where the "?" or control under the cursor is (013 C).
  type Hover = HoverNone | HoverShell | HoverModal
  // Result of a menu item / toolbar button / shortcut (data-model 2.2).
  //   CmdOpen: open_file, open_folder        CmdExport: export_media
  //   CmdSettings: open_preferences (Ctrl+, , ［設定］, 「背景色…」; 013 A)
  //   CmdHelp: show_shortcuts, show_about (no key)
  //   CmdToggle: toggle_* incl. F11, reset_view (not the panels)
  //   CmdPanels: toggle_side_panels (Ctrl+B), toggle_left_panel,
  //              toggle_right_panel, the panel strip's button (013 D)
  type Command = CmdOpen | CmdExport | CmdSettings | CmdHelp | CmdToggle | CmdPanels | CmdQuit
  type Event =
    | EvInit | EvMenuBar | EvMenuItem | EvToolbar | EvFps | EvShellHelp
    | EvChildHelp | EvModalInside | EvOutside | EvEsc
    | EvShortcut | EvWindowClose | EvCloseButton | EvFolderPicker
    | EvFocusText | EvCommitText | EvStartExport | EvFinishExport
    | EvHoverEnter | EvHoverLeave | EvDropdown | EvDropdownRow

  // ---------------------------------------------------------------------
  // Readings (see the header). The values here are the ones the documents
  // and today's code support best.
  // ---------------------------------------------------------------------

  // Esc during text input goes to the text field and only ends the input
  // (today's code: `handleTextKey`; FR-013 "not while typing").
  pure val ESC_TEXT_FIRST: bool = true
  // A press inside a modal but outside its pinned tooltip removes the
  // tooltip (011 data-model 6.2 said so only for the settings card).
  pure val MODAL_INNER_CLICK_DROPS_TIP: bool = true
  // A press on the scrim while the modal has a pinned tooltip removes only
  // the tooltip; the modal stays, and a second press closes it as UI-008
  // does today (the user's answer of 2026-12-14). false: one press closes
  // the top modal together with its tooltip.
  pure val SCRIM_CLICK_TIP_ONLY: bool = true

  type Ui = {
    menu: Menu,
    fps_popup: bool,
    tip_pinned: bool,
    dropdown: Dropdown,
    help_card: bool,
    child_tip: TipOwner,
    hover: Hover,
    modal: Modal,
    picker_over: bool,
    text_focus: bool
  }

  var ui_current: Ui
  var ui_drawn: Ui
  var needs_redraw: bool
  var quit_requested: bool

  // Ghost: the last two input events and the states before them.
  var last_event: Event
  var prev_event: Event
  var prev_ui: Ui
  var prev2_ui: Ui
  var prev_quit: bool

  pure def b2i(b: bool): int = if (b) 1 else 0

  // Number of open transients (data-model 6.1).
  pure def openCount(u: Ui): int =
    b2i(u.menu != NoMenu) + b2i(u.fps_popup) + b2i(u.tip_pinned) +
    b2i(u.dropdown != NoDropdown) + b2i(u.help_card)

  // The top modal can hold a "?" (a child tip, a hovered control).
  pure def topHasHelp(u: Ui): bool =
    u.picker_over or u.modal == Picker or u.modal == ExportConfig or
    u.modal == Preferences

  // The top modal can hold a text field (013 A: not the preferences modal).
  pure def topHasText(u: Ui): bool =
    u.picker_over or u.modal == Picker or u.modal == ExportConfig

  // Layers that one Esc can take away.
  pure def layers(u: Ui): int =
    openCount(u) + b2i(u.child_tip != NoTip) + b2i(u.modal != NoModal) +
    b2i(u.picker_over) + (if (ESC_TEXT_FIRST) b2i(u.text_focus) else 0)

  pure val EMPTY_UI: Ui = {
    menu: NoMenu,
    fps_popup: false,
    tip_pinned: false,
    dropdown: NoDropdown,
    help_card: false,
    child_tip: NoTip,
    hover: HoverNone,
    modal: NoModal,
    picker_over: false,
    text_focus: false,
  }

  // Closes every transient.
  pure def closeTransients(u: Ui): Ui = {
    ...u,
    menu: NoMenu,
    fps_popup: false,
    tip_pinned: false,
    dropdown: NoDropdown,
    help_card: false,
  }

  // Opens a modal: no transient, no tooltip (data-model 6.2).
  pure def openModalUi(m: Modal): Ui = { ...EMPTY_UI, modal: m }

  // Closes the top modal; its tooltip, hover and text focus go with it.
  pure def closeTopModalUi(u: Ui): Ui =
    if (u.picker_over)
      { ...u, picker_over: false, child_tip: NoTip, hover: HoverNone, text_focus: false }
    else EMPTY_UI

  pure def execCommand(u: Ui, c: Command): Ui =
    if (c == CmdOpen) openModalUi(Picker)
    else if (c == CmdExport) openModalUi(ExportConfig)
    else if (c == CmdSettings) openModalUi(Preferences)
    else if (c == CmdHelp) { ...closeTransients(u), help_card: true }
    // 013 D: a panel toggle closes every transient (Ctrl+B included).
    else if (c == CmdPanels) closeTransients(u)
    else u

  pure def escNext(u: Ui): Ui =
    if (u.modal == Exporting) u
    else if (ESC_TEXT_FIRST and u.text_focus) { ...u, text_focus: false }
    else if (u.child_tip != NoTip) { ...u, child_tip: NoTip }
    else if (openCount(u) > 0) closeTransients(u)
    else if (u.modal != NoModal) closeTopModalUi(u)
    else u

  pure def outsideNext(u: Ui): Ui =
    if (u.modal == Exporting) u
    else if (u.modal != NoModal)
      if (SCRIM_CLICK_TIP_ONLY and u.child_tip != NoTip)
        { ...u, child_tip: NoTip, text_focus: false }
      else closeTopModalUi(u)
    else closeTransients(u)

  pure def tipAfterInnerClick(u: Ui): TipOwner =
    if (MODAL_INNER_CLICK_DROPS_TIP) NoTip else u.child_tip

  action init = all {
    ui_current' = EMPTY_UI,
    ui_drawn' = EMPTY_UI,
    needs_redraw' = false,
    quit_requested' = false,
    last_event' = EvInit,
    prev_event' = EvInit,
    prev_ui' = EMPTY_UI,
    prev2_ui' = EMPTY_UI,
    prev_quit' = false,
  }

  // One input event: the new state, the redraw flag (003), and the ghosts.
  action commit(ev: Event, next_ui: Ui, quit: bool): bool = all {
    ui_current' = next_ui,
    ui_drawn' = ui_drawn,
    needs_redraw' = (needs_redraw or next_ui != ui_drawn),
    quit_requested' = quit,
    last_event' = ev,
    prev_event' = last_event,
    prev_ui' = ui_current,
    prev2_ui' = prev_ui,
    prev_quit' = quit_requested,
  }

  // ---------------------------------------------------------------------
  // Shell (menu bar, toolbar, panels, timeline). None of it reacts while a
  // modal is open: a press there is a press on the scrim (`clickOutside`).
  // ---------------------------------------------------------------------

  // A menu title: opens that menu (closing whatever was open); the title of
  // the open menu closes it.
  action clickMenuBar(m: Menu): bool = all {
    m != NoMenu,
    ui_current.modal == NoModal,
    commit(
      EvMenuBar,
      if (ui_current.menu == m) closeTransients(ui_current)
      else { ...closeTransients(ui_current), menu: m },
      quit_requested
    ),
  }

  // An item of the open menu: the menu closes and the command runs.
  action clickMenuItem(c: Command): bool = all {
    ui_current.menu != NoMenu,
    ui_current.modal == NoModal,
    commit(EvMenuItem, execCommand(closeTransients(ui_current), c), quit_requested or c == CmdQuit),
  }

  // ［開く］［書き出し］［設定］［ヘルプ］ and the status bar's ［ショートカット］.
  action clickToolbar(c: Command): bool = all {
    c != CmdQuit,
    c != CmdToggle,
    ui_current.modal == NoModal,
    commit(EvToolbar, execCommand(closeTransients(ui_current), c), quit_requested),
  }

  // The FPS button of the timeline toggles its popup.
  action clickFpsButton: bool = all {
    ui_current.modal == NoModal,
    commit(
      EvFps,
      { ...closeTransients(ui_current), fps_popup: not(ui_current.fps_popup) },
      quit_requested
    ),
  }

  // 013 B: the button of a dropdown (variable / time variable) toggles its
  // list, like the FPS popup.
  action clickDropdown(d: Dropdown): bool = all {
    d != NoDropdown,
    ui_current.modal == NoModal,
    commit(
      EvDropdown,
      {
        ...closeTransients(ui_current),
        dropdown: if (ui_current.dropdown == d) NoDropdown else d,
      },
      quit_requested
    ),
  }

  // 013 B: a row of the open list (a value, or 「時間の候補を探す」): it is
  // chosen and the list closes.
  action clickDropdownRow: bool = all {
    ui_current.dropdown != NoDropdown,
    ui_current.modal == NoModal,
    commit(EvDropdownRow, closeTransients(ui_current), quit_requested),
  }

  // A "?" of a panel / the toolbar / the timeline: pins its tooltip; a second
  // press removes it (FR-021).
  action clickShellHelp: bool = all {
    ui_current.modal == NoModal,
    commit(
      EvShellHelp,
      { ...closeTransients(ui_current), tip_pinned: not(ui_current.tip_pinned) },
      quit_requested
    ),
  }

  // ---------------------------------------------------------------------
  // Inside a modal (013 A: the settings card is gone)
  // ---------------------------------------------------------------------

  // A "?" inside the top modal: the modal stays open; a second press
  // removes the tooltip. Like any press outside the focused text field, it
  // ends text input.
  action clickChildHelp: bool = all {
    topHasHelp(ui_current),
    val owner =
      if (ui_current.picker_over) OfFolderPicker
      else OfModal
    commit(
      EvChildHelp,
      {
        ...ui_current,
        child_tip: if (ui_current.child_tip == owner) NoTip else owner,
        text_focus: false,
      },
      quit_requested
    ),
  }

  // A press inside the top modal, outside its tooltip, not on a text field
  // (in the preferences modal: a category, a pill, a switch).
  action clickModalInside: bool = all {
    topHasHelp(ui_current),
    commit(
      EvModalInside,
      { ...ui_current, child_tip: tipAfterInnerClick(ui_current), text_focus: false },
      quit_requested
    ),
  }

  // A press on a text field of the top modal (file name, size, search, path).
  // The preferences modal has none (013 A).
  action focusText: bool = all {
    topHasText(ui_current),
    commit(
      EvFocusText,
      { ...ui_current, child_tip: tipAfterInnerClick(ui_current), text_focus: true },
      quit_requested
    ),
  }

  // Enter in the text field.
  action commitText: bool = all {
    ui_current.text_focus,
    commit(EvCommitText, { ...ui_current, text_focus: false }, quit_requested),
  }

  // The export modal's folder button: the picker opens over it.
  action openFolderPicker: bool = all {
    ui_current.modal == ExportConfig,
    not(ui_current.picker_over),
    commit(EvFolderPicker, { ...openModalUi(ExportConfig), picker_over: true }, quit_requested),
  }

  // `×`, ［閉じる］, ［キャンセル］, choosing a file / folder: the top modal closes.
  action clickCloseButton: bool = all {
    ui_current.modal != NoModal,
    ui_current.modal != Exporting,
    commit(EvCloseButton, closeTopModalUi(ui_current), quit_requested),
  }

  // ［書き出し］ of the export modal.
  action startExport: bool = all {
    ui_current.modal == ExportConfig,
    not(ui_current.picker_over),
    commit(EvStartExport, openModalUi(Exporting), quit_requested),
  }

  action finishExport(ok: bool): bool = all {
    ui_current.modal == Exporting,
    commit(EvFinishExport, openModalUi(if (ok) ExportDone else ExportFailed), quit_requested),
  }

  // ---------------------------------------------------------------------
  // Presses outside, keys, the window
  // ---------------------------------------------------------------------

  // A press outside every open thing: the empty 3D view, or the scrim of a
  // modal. Nothing happens while exporting.
  action clickOutside: bool =
    commit(EvOutside, outsideNext(ui_current), quit_requested)

  action pressEsc: bool =
    commit(EvEsc, escNext(ui_current), quit_requested)

  // A shortcut added by this feature (Ctrl+O, Ctrl+Shift+O, Ctrl+E, Ctrl+,,
  // Ctrl+B, F11, Ctrl+Q). It can be pressed at any time; during text input
  // and while a modal is open it must do nothing (FR-020).
  action pressShortcut(c: Command): bool = all {
    c != CmdHelp,
    val blocked = ui_current.text_focus or ui_current.modal != NoModal
    commit(
      EvShortcut,
      if (blocked) ui_current else execCommand(ui_current, c),
      quit_requested or (c == CmdQuit and not(blocked))
    ),
  }

  // `q` without Ctrl no longer quits (the user's decision of 2026-12-14):
  // quitting is Ctrl+Q (`pressShortcut(CmdQuit)`), the menu item, and the
  // window's `×` only, so there is no transition for the bare `q`.

  // The window's `×` / Alt+F4. During the export it is remembered and
  // handled afterwards (008); that part is not modeled.
  action closeWindow: bool =
    commit(EvWindowClose, ui_current, quit_requested or ui_current.modal != Exporting)

  // ---------------------------------------------------------------------
  // Hover and drawing
  // ---------------------------------------------------------------------

  // The cursor comes onto a "?" or a control with a tooltip that can react
  // now (013 C: a control of a panel / the playback bar is `HoverShell`, one
  // inside the top modal is `HoverModal`).
  action hoverEnter(h: Hover): bool = all {
    h != HoverNone,
    h != HoverShell or ui_current.modal == NoModal,
    h != HoverModal or topHasHelp(ui_current),
    commit(EvHoverEnter, { ...ui_current, hover: h }, quit_requested),
  }

  action hoverLeave: bool = all {
    ui_current.hover != HoverNone,
    commit(EvHoverLeave, { ...ui_current, hover: HoverNone }, quit_requested),
  }

  // Draws the frame. Not an input event: the ghosts stay.
  action renderFrame: bool = all {
    needs_redraw,
    ui_drawn' = ui_current,
    needs_redraw' = false,
    ui_current' = ui_current,
    quit_requested' = quit_requested,
    last_event' = last_event,
    prev_event' = prev_event,
    prev_ui' = prev_ui,
    prev2_ui' = prev2_ui,
    prev_quit' = prev_quit,
  }

  // After the quit request the event loop ends: nothing changes any more.
  action stutter: bool = all {
    ui_current' = ui_current,
    ui_drawn' = ui_drawn,
    needs_redraw' = needs_redraw,
    quit_requested' = quit_requested,
    last_event' = last_event,
    prev_event' = prev_event,
    prev_ui' = prev_ui,
    prev2_ui' = prev2_ui,
    prev_quit' = prev_quit,
  }

  pure val MENUS: Set[Menu] = Set(MenuFile, MenuEdit, MenuView, MenuHelp)
  pure val COMMANDS: Set[Command] =
    Set(CmdOpen, CmdExport, CmdSettings, CmdHelp, CmdToggle, CmdPanels, CmdQuit)
  pure val HOVERS: Set[Hover] = Set(HoverShell, HoverModal)
  pure val DROPDOWNS: Set[Dropdown] = Set(DdScalar, DdTimeAxis)

  action step =
    if (quit_requested) stutter
    else any {
      nondet m = MENUS.oneOf()
      clickMenuBar(m),
      nondet c = COMMANDS.oneOf()
      clickMenuItem(c),
      nondet c2 = COMMANDS.oneOf()
      clickToolbar(c2),
      clickFpsButton,
      nondet d = DROPDOWNS.oneOf()
      clickDropdown(d),
      clickDropdownRow,
      clickShellHelp,
      clickChildHelp,
      clickModalInside,
      focusText,
      commitText,
      openFolderPicker,
      clickCloseButton,
      startExport,
      nondet ok = Set(true, false).oneOf()
      finishExport(ok),
      clickOutside,
      pressEsc,
      nondet c3 = COMMANDS.oneOf()
      pressShortcut(c3),
      closeWindow,
      nondet h = HOVERS.oneOf()
      hoverEnter(h),
      hoverLeave,
      renderFrame,
    }

  // ---------------------------------------------------------------------
  // Invariants
  // ---------------------------------------------------------------------

  // 1.
  val transientExclusiveInv: bool = openCount(ui_current) <= 1

  // 2. (005 `popupExclusivityInv`, widened to every transient)
  val modalExclusivityInv: bool =
    ui_current.modal == NoModal or openCount(ui_current) == 0

  // 3. (013 A: the settings card clause is gone with the card; the
  // preferences modal joins the modals that can hold a child tip.)
  val childTipParentInv: bool = and {
    ui_current.child_tip != OfModal or
      (not(ui_current.picker_over) and
        (ui_current.modal == Picker or ui_current.modal == ExportConfig or
          ui_current.modal == Preferences)),
    ui_current.child_tip != OfFolderPicker or ui_current.picker_over,
  }

  val hoverOwnerInv: bool = and {
    ui_current.hover != HoverShell or ui_current.modal == NoModal,
    ui_current.hover != HoverModal or topHasHelp(ui_current),
  }

  // 4.
  val exportingCleanInv: bool =
    ui_current.modal != Exporting or ui_current == openModalUi(Exporting)

  // 5.
  val escNeverQuitsInv: bool =
    last_event != EvEsc or quit_requested == prev_quit

  val escOneLayerInv: bool =
    last_event != EvEsc or (
      if (prev_ui.modal == Exporting or layers(prev_ui) == 0) ui_current == prev_ui
      else layers(prev_ui) - layers(ui_current) == 1
    )

  // data-model 6.2, the Esc row: "if there is a child tip, only it goes".
  val escTipFirstInv: bool =
    last_event != EvEsc or prev_ui.child_tip == NoTip or
      ui_current == { ...prev_ui, child_tip: NoTip }

  // 6.
  val shortcutBlockedInv: bool =
    last_event != EvShortcut or
    not(prev_ui.text_focus or prev_ui.modal != NoModal) or
    (ui_current == prev_ui and quit_requested == prev_quit)

  // 7. (003)
  val uiRedrawConsistencyInv: bool =
    needs_redraw or ui_drawn == ui_current

  // 8.
  val shapeInv: bool = and {
    not(ui_current.picker_over) or ui_current.modal == ExportConfig,
    not(ui_current.text_focus) or topHasText(ui_current),
    not(ui_current.tip_pinned and ui_current.child_tip != NoTip),
  }

  val allInvariants: bool = and {
    transientExclusiveInv,
    modalExclusivityInv,
    childTipParentInv,
    hoverOwnerInv,
    exportingCleanInv,
    escNeverQuitsInv,
    escOneLayerInv,
    escTipFirstInv,
    shortcutBlockedInv,
    uiRedrawConsistencyInv,
    shapeInv,
  }

  // ---------------------------------------------------------------------
  // Reachability witnesses: each of these must be VIOLATED by `quint run`
  // (the state it forbids is reachable), otherwise the invariants above
  // could hold only because the model never gets there.
  // ---------------------------------------------------------------------

  // plan 1: with a menu open, opening the FPS popup closes the menu.
  val witnessNoMenuToFps: bool = not(and {
    last_event == EvFps,
    prev_ui.menu != NoMenu,
    ui_current.fps_popup,
    ui_current.menu == NoMenu,
  })

  // plan 2: with a panel tooltip pinned, opening the export modal removes it.
  val witnessNoPinnedToExport: bool = not(and {
    prev_ui.tip_pinned,
    ui_current.modal == ExportConfig,
    not(ui_current.tip_pinned),
  })

  // plan 3: a tooltip pinned inside a modal, then Esc twice: the tooltip
  // goes first, the modal second.
  val witnessNoEscTwice: bool = not(and {
    last_event == EvEsc,
    prev_event == EvEsc,
    prev2_ui.modal == ExportConfig,
    prev2_ui.child_tip == OfModal,
    prev_ui.modal == ExportConfig,
    prev_ui.child_tip == NoTip,
    ui_current.modal == NoModal,
  })

  // The same two steps with presses on the scrim (the user's answer of
  // 2026-12-14): the first press removes only the tooltip, the second one
  // closes the modal.
  val witnessNoScrimTwice: bool = not(and {
    last_event == EvOutside,
    prev_event == EvOutside,
    prev2_ui.modal == ExportConfig,
    prev2_ui.child_tip == OfModal,
    prev_ui.modal == ExportConfig,
    prev_ui.child_tip == NoTip,
    ui_current.modal == NoModal,
  })

  // (011 plan 4, `witnessNoCardHelp`, is removed with the settings card.)

  // 013 plan 1: the preferences modal opens and Esc closes it.
  val witnessNoPrefsEsc: bool = not(and {
    last_event == EvEsc,
    prev_ui.modal == Preferences,
    prev_ui.child_tip == NoTip,
    ui_current.modal == NoModal,
  })

  // 013 plan 2: with a dropdown open, opening a modal closes the dropdown.
  // 013 D (T044): with the variable dropdown open, Ctrl+B closes it.
  val witnessNoPanelsKeyClosesDropdown: bool = not(and {
    last_event == EvShortcut,
    prev_ui.modal == NoModal,
    not(prev_ui.text_focus),
    prev_ui.dropdown == DdScalar,
    ui_current.dropdown == NoDropdown,
    ui_current.modal == NoModal,
  })

  val witnessNoDropdownToModal: bool = not(and {
    prev_ui.modal == NoModal,
    prev_ui.dropdown != NoDropdown,
    ui_current.modal != NoModal,
    ui_current.dropdown == NoDropdown,
  })

  // The quit request is reachable (otherwise escNeverQuitsInv is empty).
  val witnessNoQuit: bool = not(quit_requested)
  // A shortcut is pressed where FR-020 blocks it: during text input / with
  // a modal open (otherwise shortcutBlockedInv is empty).
  val witnessNoBlockedShortcutText: bool =
    not(last_event == EvShortcut and prev_ui.text_focus)
  val witnessNoBlockedShortcutModal: bool =
    not(last_event == EvShortcut and prev_ui.modal != NoModal and not(prev_ui.text_focus))
  // A shortcut does work where it is allowed, with a transient open.
  val witnessNoShortcutOverMenu: bool =
    not(last_event == EvShortcut and prev_ui.menu != NoMenu and ui_current.modal == Picker)
  // Esc with nothing open is pressed (UI-018).
  val witnessNoEscOnEmpty: bool =
    not(last_event == EvEsc and prev_ui == EMPTY_UI)
  // Esc is pressed while exporting.
  val witnessNoEscWhileExporting: bool =
    not(last_event == EvEsc and prev_ui.modal == Exporting)
  // Esc during text input.
  val witnessNoEscInText: bool =
    not(last_event == EvEsc and prev_ui.text_focus)
  // The export runs to both results.
  val witnessNoExportDone: bool = ui_current.modal != ExportDone
  val witnessNoExportFailed: bool = ui_current.modal != ExportFailed
  // The folder picker over the export modal, with its own pinned tooltip.
  val witnessNoFolderPickerTip: bool = ui_current.child_tip != OfFolderPicker
  // A hovered "?" together with a pinned one (data-model 5.2 shows one).
  val witnessNoHoverWithPinned: bool =
    not(ui_current.hover != HoverNone and
      (ui_current.tip_pinned or ui_current.child_tip != NoTip))
  // A pinned child tip and text input at the same time. With the default
  // readings this one must HOLD (see the readings); it is not a witness of
  // the default model and is listed here for the flipped copies.
  val tipAndTextNeverTogether: bool =
    not(ui_current.child_tip != NoTip and ui_current.text_focus)
}
