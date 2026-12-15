import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ConnectedServerView {
  func applyGrids(to state: inout SidebarViewState) {
    let tabs = session.tabs
    state.gridAccount = tabs.gridAccount
    state.gridSessions = Set(tabs.currentGrid?.sessions ?? [])
    state.grids = tabs.savedGrids.map { grid in
      SidebarGrid(id: grid.id, title: grid.title(sessionTitle))
    }
  }

  func configureGridMenu(_ actions: inout SessionListActions) {
    let tabs = session.tabs
    guard tabs.gridAccount != nil else { return }
    actions.gridTargetsForMenu = {
      guard let active = tabs.currentSessionID else { return [] }
      let cells = tabs.currentGrid?.sessions ?? [active]
      guard cells.count < 4 else { return [] }
      return cells.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) }
    }
    actions.openInGrid = tabs.gridSplit
  }

  func sessionTitle(_ id: String) -> String? {
    connection.sessionList.sessionWithoutActivity(id)?.title
  }

  func sessionChat(_ chat: ConversationContainer, ownerID: String, sideChatOf source: String?)
    -> any PageContent
  {
    SessionChatPage(chat: chat, session: session, ownerID: ownerID, source: source)
  }

  func gridPage(_ id: String) -> any PageContent {
    let tabs = session.tabs
    guard let grid = tabs.currentGrid, grid.id == id else {
      return UnavailablePage(
        title: "Grid Unavailable", symbol: "square.grid.2x2",
        message: "Choose a saved grid or a session in the sidebar.",
        showSessions: { selectionBinding.value = nil })
    }
    let cells = grid.sessions.map { SidebarGrid(id: $0, title: sessionTitle($0) ?? $0) }
    let terminal = Set(grid.sessions.filter { tabs.viewMode($0) == .terminal })
    return SessionGridPage(
      window: self, grid: grid, cells: cells, focused: tabs.currentSessionID ?? grid.lastActive,
      terminal: terminal, panel: tabs.shownPanel.value)
  }
}

private struct SessionGridPage: PageContent {
  let window: ConnectedServerView
  let grid: SessionGrid
  let cells: [SidebarGrid]
  let focused: String
  let terminal: Set<String>
  let panel: Bool
  var tabs: SessionTabGroups { window.session.tabs }

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SessionGridSurface(frame: .zero)
    view.show(self, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionGridSurface)?.show(self, in: context)
  }

  var title: String { grid.title(window.sessionTitle) }

  var arranger: PaneArrangerButton {
    PaneArrangerButton(
      layout: grid.layout, focused: focused,
      title: { window.sessionTitle($0) ?? $0 }, select: tabs.focusGridCell,
      apply: { tabs.arrangeGrid(grid.id, layout: $0, focus: $1) },
      closeTitle: "Remove from Grid", closeTab: tabs.removeGridCell)
  }

  var actions: TabActions {
    var actions = TabActions(select: tabs.focusGridCell)
    actions.resizePane = { path, ratio in
      guard let account = tabs.gridAccount else { return }
      tabs.gridLibrary.update(grid.id, in: account) {
        $0.layout = $0.layout.resizing(at: path, to: ratio)
      }
    }
    return actions
  }

  func persistChoices() {
    guard let account = tabs.gridAccount,
      grid.terminalSessions != terminal || grid.showsWorkspace != panel
    else { return }
    tabs.gridLibrary.update(grid.id, in: account) {
      $0.terminalSessions = terminal
      $0.showsWorkspace = panel
    }
  }
}

private final class SessionGridSurface: NativeSlot {
  private let title = NativeSlot()
  private let arranger = NativeSlot()
  private let panel = NativeSlot()
  private let panes = NativeSlot()
  private var page: SessionGridPage?
  private var keyboardFocusRequests: [String: Int] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    let bar = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 16, vertical: 6), alignment: .center)
    bar.append(title)
    bar.appendSpace()
    bar.append(arranger)
    bar.append(panel)
    let column = NativeStack(views: [bar, contentDivider()])
    column.append(panes, share: 1)
    content = column
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ page: SessionGridPage, in context: NativeViewContext) {
    if self.page?.grid.id != page.grid.id { keyboardFocusRequests.removeAll() }
    self.page = page
    page.persistChoices()
    context.sessionTitle?(page.title, "")
    let control = ContentAction(page.title, in: context) { page.rename(in: context) }
    control.identify("session-grid-name")
    #if os(macOS)
      control.font = context.font(.headline)
      control.cell?.lineBreakMode = .byTruncatingTail
      let menu = NSMenu()
      let rename = menu.addItem(
        withTitle: "Rename Grid", action: #selector(NSButton.performClick(_:)), keyEquivalent: "")
      rename.target = control
      control.menu = menu
    #else
      control.menu = UIMenu(children: [
        UIAction(title: "Rename Grid") { _ in page.rename(in: context) }
      ])
    #endif
    title.content = control
    if let view = arranger.content {
      page.arranger.update(view, in: context)
    } else {
      arranger.content = page.arranger.makeView(in: context)
    }
    let toggle = ContentAction("Workspace", symbol: "sidebar.right", iconOnly: true, in: context) {
      page.tabs.shownPanel.value.toggle()
    }
    toggle.explain("Toggle Workspace")
    panel.content = toggle
    let requests = keyboardFocusRequests
    let layout = TabSplitView(
      page.cells, shownID: page.focused, split: nil, layout: page.grid.layout,
      actions: page.actions,
      updateContent: { view, cell, local in
        page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
      },
      content: { cell, local in
        let view = WindowPage(frame: .zero)
        page.show(cell, in: view, context: local, focus: requests[cell.id] ?? 0)
        return view
      })
    if let view = panes.content {
      layout.update(view, in: context)
    } else {
      panes.content = layout.makeView(in: context)
    }
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard let page, flags == [.command, .option, .shift],
        event.keyCode == 30 || event.keyCode == 33
      else { return super.performKeyEquivalent(with: event) }
      page.tabs.stepGridCell(event.keyCode == 30 ? 1 : -1)
      if let id = page.tabs.currentSessionID { keyboardFocusRequests[id, default: 0] += 1 }
      return true
    }
  #endif
}

extension SessionGridPage {
  fileprivate func show(
    _ cell: SidebarGrid, in view: NativeView, context: NativeViewContext, focus: Int
  ) {
    var values = context
    values.gridComposerFocusRequest = focus
    (view as? WindowPage)?.apply(in: values) {
      guard let chat = window.chat(cell.id) else {
        return WaitingPage(title: "Loading conversation…")
      }
      let terminalAvailable =
        chat.terminals.map { TerminalAdapter.status($0.terminals.harness) != .none } == true
      return GridCellPage(cell: cell, page: self, chat: chat, terminalAvailable: terminalAvailable)
    }
  }

  fileprivate func rename(in context: NativeViewContext) {
    let value = NativeValue.local(grid.name ?? title)
    let size = CGSize(width: 340, height: 118)
    context.presentSheet("Rename Grid", size: size, showsDone: false) { sheet in
      let form = NativeStack(spacing: 12, insets: .init(16))
      let field = ContentField("Grid name", text: value, in: sheet)
      field.field.identify("session-grid-rename")
      let save = ContentAction("Save", in: sheet) {
        tabs.renameGrid(grid.id, to: value.value)
        sheet.dismiss()
      }
      field.onSubmit = save.invoke
      let cancel = ContentAction("Cancel", in: sheet, action: sheet.dismiss)
      #if os(macOS)
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "\r"
        for button in [cancel, save] {
          button.isBordered = true
          button.bezelStyle = .push
        }
      #endif
      let controls = NativeStack(.horizontal, spacing: 10, alignment: .center)
      controls.appendSpace()
      controls.append(cancel)
      controls.append(save)
      form.append(field)
      form.appendSpace()
      form.append(controls)
      form.attachmentDidChange = { [weak field] attached in
        if attached { Task { @MainActor [weak field] in field?.focus() } }
      }
      return form
    }
  }
}

private struct GridCellPage: PageContent {
  let cell: SidebarGrid
  let page: SessionGridPage
  let chat: ConversationContainer
  let terminalAvailable: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SessionGridDropView(content: GridCellSurface(frame: .zero))
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let drop = view as? SessionGridDropView, let column = drop.content as? GridCellSurface
    else { return }
    let tabs = page.tabs
    let mode = page.terminal.contains(cell.id) ? SessionViewMode.terminal : .chat
    let header = SessionGridPaneBar(
      cell: cell, number: page.grid.layout.paneNumbers[cell.id], grid: page.grid.id,
      account: tabs.gridAccount, focused: cell.id == page.focused,
      mode: terminalAvailable ? mode : nil, select: { tabs.focusGridCell(cell.id) },
      switchMode: { mode in
        tabs.focusGridCell(cell.id)
        tabs.setViewMode(mode, for: cell.id)
      }, expand: { tabs.showChat(cell.id) }, remove: { tabs.removeGridCell(cell.id) })
    if let bar = column.bar.content {
      header.update(bar, in: context)
    } else {
      column.bar.content = header.makeView(in: context)
    }
    if let view = column.main.content, column.conversation === chat.conversation {
      chat.update(view, in: context)
    } else {
      column.conversation = chat.conversation
      column.main.content = chat.makeView(in: context)
    }
    drop.configure(
      account: tabs.gridAccount, grid: page.grid.id, acceptsSessions: page.cells.count < 4,
      move: { tabs.moveGridCell($0, beside: cell.id, edge: $1) },
      split: { tabs.gridSplit($0, beside: cell.id, edge: $1) })
  }

  private final class GridCellSurface: NativeSlot {
    let bar = NativeSlot()
    let main = NativeSlot()
    weak var conversation: ConversationStore?

    override init(frame: CGRect) {
      super.init(frame: frame)
      let column = NativeStack(views: [bar])
      column.append(main, share: 1)
      content = column
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }
}
