import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

struct GridAvailability: ViewModifier {
  let connection: ConnectionStore
  let tabs: SessionTabGroups

  @ViewBuilder func body(content: Content) -> some View {
    #if os(macOS)
      content.onChange(of: account, initial: true) { _, account in tabs.useGrids(account: account) }
    #else
      content
    #endif
  }

  private var account: String? {
    connection.pages?.offered?.sessionGrids == true ? connection.connectedServer?.accountId : nil
  }
}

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

  func normalGridDrop(_ content: some View, for id: String) -> some View {
    content.sessionGridDrop(account: session.tabs.gridAccount) { added, edge in
      session.tabs.gridSplit(added, beside: id, edge: edge)
    }
  }

  @ViewBuilder func gridPage(_ id: String) -> some View {
    if let grid = session.tabs.currentGrid, grid.id == id {
      SessionGridPage(tabs: session.tabs, grid: grid, title: sessionTitle, chat: { chat($0) })
    } else {
      ContentUnavailableView {
        Label("Grid Unavailable", systemImage: "square.grid.2x2")
      } description: {
        Text("Choose a saved grid or a session in the sidebar.")
      } actions: {
        Button("Show Sessions") { selectionBinding.wrappedValue = nil }
      }
    }
  }
}

private struct SessionGridPage: View {
  let tabs: SessionTabGroups
  let grid: SessionGrid
  let title: (String) -> String?
  let chat: (String) -> ConversationContainer?
  @State private var isRenaming = false
  @State private var name = ""
  @State private var keyboardFocusRequests: [String: Int] = [:]

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button(grid.title(title)) { rename() }
          .buttonStyle(.plain).font(.headline)
          .contextMenu { Button("Rename Grid", action: rename) }
        Spacer()
        PaneArrangerButton(
          layout: grid.layout, focused: tabs.currentSessionID ?? grid.lastActive,
          title: { title($0) ?? $0 }, select: tabs.focusGridCell,
          apply: { tabs.arrangeGrid(grid.id, layout: $0, focus: $1) },
          closeTitle: "Remove from Grid", closeTab: tabs.removeGridCell)
        Button("Workspace", systemImage: "sidebar.right") { tabs.shownPanel.wrappedValue.toggle() }
          .labelStyle(.iconOnly).help("Toggle Workspace")
      }
      .padding(.horizontal).padding(.vertical, 6)
      Divider()
      TabSplitView(
        grid.sessions.map { SidebarGrid(id: $0, title: title($0) ?? $0) },
        shownID: tabs.currentSessionID ?? grid.lastActive, split: nil,
        layout: grid.layout, actions: actions
      ) { cell in gridCell(cell) }
    }
    .navigationTitle(grid.title(title))
    .background {
      HStack {
        Button("Next Grid Cell") { step(1) }
          .keyboardShortcut("]", modifiers: [.command, .option, .shift])
        Button("Previous Grid Cell") { step(-1) }
          .keyboardShortcut("[", modifiers: [.command, .option, .shift])
      }
      .hidden().accessibilityHidden(true)
    }
    .onChange(of: tabs.shownPanel.wrappedValue) { _, shown in
      if let account = tabs.gridAccount {
        tabs.gridLibrary.update(grid.id, in: account) { $0.showsWorkspace = shown }
      }
    }
    .alert("Rename Grid", isPresented: $isRenaming) {
      TextField("Grid name", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Save") { tabs.renameGrid(grid.id, to: name) }
    }
  }

  private func step(_ direction: Int) {
    tabs.stepGridCell(direction)
    if let id = tabs.currentSessionID { keyboardFocusRequests[id, default: 0] += 1 }
  }

  private func rename() {
    name = grid.name ?? grid.title(title)
    isRenaming = true
  }

  private var actions: TabActions {
    var actions = TabActions(select: tabs.focusGridCell)
    actions.resizePane = { path, ratio in
      guard let account = tabs.gridAccount else { return }
      tabs.gridLibrary.update(grid.id, in: account) {
        $0.layout = $0.layout.resizing(at: path, to: ratio)
      }
    }
    return actions
  }

  private func gridCellTitle(_ cell: SidebarGrid) -> some View {
    Button {
      tabs.focusGridCell(cell.id)
    } label: {
      HStack(spacing: 5) {
        if let number = grid.layout.paneNumbers[cell.id] { PaneNumberBadge(number) }
        Text(cell.title)
      }
    }
    .buttonStyle(.plain).lineLimit(1)
    .accessibilityIdentifier("grid-pane-title-\(cell.id)")
    .gridCellDrag(cell.id, grid: grid.id, account: tabs.gridAccount)
  }

  private func gridCell(_ cell: SidebarGrid) -> some View {
    let conversation = chat(cell.id)
    let focused = cell.id == tabs.currentSessionID
    return VStack(spacing: 0) {
      HStack {
        gridCellTitle(cell)
        Spacer()
        if conversation?.state.terminalAvailable == true {
          let terminal = tabs.viewMode(cell.id) == .terminal
          Button(terminal ? "Chat" : "Terminal", systemImage: terminal ? "bubble.left" : "terminal")
          {
            tabs.focusGridCell(cell.id)
            tabs.setViewMode(terminal ? .chat : .terminal, for: cell.id)
          }
          .labelStyle(.iconOnly)
        }
        Button("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
          tabs.showChat(cell.id)
        }
        .labelStyle(.iconOnly)
        Button("Remove \(cell.title) from Grid", systemImage: "xmark") {
          tabs.removeGridCell(cell.id)
        }
        .labelStyle(.iconOnly).help("Remove \(cell.title) from this grid")
      }
      .buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 4)
      .background(focused ? Color.accentColor.opacity(0.16) : .clear)
      if let conversation {
        conversation.environment(
          \.gridComposerFocusRequest, keyboardFocusRequests[cell.id, default: 0])
      } else {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onChange(of: tabs.viewMode(cell.id)) { _, mode in
      if let account = tabs.gridAccount {
        tabs.gridLibrary.update(grid.id, in: account) {
          if mode == .terminal {
            $0.terminalSessions.insert(cell.id)
          } else {
            $0.terminalSessions.remove(cell.id)
          }
        }
      }
    }
    .sessionGridDrop(
      account: tabs.gridAccount, grid: grid.id, acceptsSessions: grid.sessions.count < 4,
      move: { tabs.moveGridCell($0, beside: cell.id, edge: $1) },
      split: { tabs.gridSplit($0, beside: cell.id, edge: $1) })
  }
}
