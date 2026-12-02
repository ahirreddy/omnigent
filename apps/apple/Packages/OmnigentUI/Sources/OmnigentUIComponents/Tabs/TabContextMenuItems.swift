import SwiftUI

/// The strip and the touch overview resolve the same menu commands for each tab.
enum TabMenuEntry {
  struct Item {
    let title: String
    var symbol: String?
    var identifier: String?
    var help: String?
    var enabled = true
    let run: @MainActor () -> Void
  }

  case action(Item)
  case submenu(String, [Self], symbol: String? = nil, identifier: String? = nil)
  case divider
}

struct TabContextMenuItems: View {
  let entries: [TabMenuEntry]

  var body: some View {
    ForEach(entries.indices, id: \.self) { index in
      switch entries[index] {
      case .divider: Divider()
      case .submenu(let title, let children, _, _):
        Menu(title) { Self(entries: children) }
      case .action(let item): button(item)
      }
    }
  }

  @ViewBuilder private func button(_ item: TabMenuEntry.Item) -> some View {
    let button = Button(action: item.run) {
      if let symbol = item.symbol {
        Label(item.title, systemImage: symbol)
      } else {
        Text(item.title)
      }
    }.disabled(!item.enabled)
    if let identifier = item.identifier {
      button.accessibilityIdentifier(identifier)
    } else {
      button
    }
  }
}

extension TabContextMenu {
  func commands(copy: CopyAction) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = [
      .action(
        .init(
          title: tab.isPinned ? "Unpin Tab" : "Pin Tab", symbol: tab.isPinned ? "pin.slash" : "pin"
        ) {
          actions.setPinned(tab.id, !tab.isPinned)
        })
    ]
    if tab.canDuplicate {
      entries.append(
        .action(
          .init(title: "Duplicate Tab", symbol: "plus.square.on.square") {
            actions.duplicate(tab.id)
          }))
    }
    if tab.canRenameSession, let rename = actions.renameSession {
      entries.append(
        .action(
          .init(
            title: "Rename Session\u{2026}", symbol: "pencil", identifier: "tab-menu-rename-session"
          ) { rename(tab.id) }))
    }
    if let mode = tab.viewMode, let setMode = actions.setViewMode {
      let other: SessionViewMode = mode == .chat ? .terminal : .chat
      entries.append(
        .action(
          .init(
            title: "Show \(other.title)", symbol: other.systemImage,
            identifier: "tab-menu-view-mode"
          ) { setMode(tab.id, other) }))
    }
    if tab.canMoveToNewWindow, let move = actions.moveToNewWindow {
      entries.append(
        .action(
          .init(
            title: "Move Tab to New Window", symbol: "macwindow.badge.plus", enabled: tab.isClosable
          ) { move(tab.id) }))
    }
    entries += panes
    if let link = tab.link {
      entries.append(
        .action(
          .init(title: "Copy Link", symbol: "link") {
            copy(link.absoluteString, confirmation: "Link copied")
          }))
    }
    return entries + closeCommands
  }

  private var closeCommands: [TabMenuEntry] {
    var entries: [TabMenuEntry] = [
      .divider,
      .action(
        .init(title: "Close Tab", symbol: "xmark", enabled: tab.isClosable) {
          actions.close(tab.id)
        }),
      .action(
        .init(title: "Close Other Tabs", enabled: actions.canCloseGroup(tab.id)) {
          actions.closeOthers(tab.id)
        }),
    ]
    if let close = actions.closeAll {
      entries.append(
        .action(.init(title: "Close All Tabs", enabled: actions.canCloseGroup(nil), run: close)))
    }
    entries.append(
      .action(
        .init(title: "Close Tabs to the Right", enabled: canCloseToRight) {
          actions.closeToRight(tab.id)
        }))
    return entries
  }

  private var panes: [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if let split = actions.splitPane {
      entries += [
        .action(
          .init(title: "Split Right", symbol: "rectangle.split.2x1") { split(tab.id, .columns) }),
        .action(.init(title: "Split Down", symbol: "rectangle.split.1x2") { split(tab.id, .rows) }),
      ]
    }
    if !numberedPanes.isEmpty, let show = actions.showTabInPane {
      let children: [TabMenuEntry] = numberedPanes.compactMap { target in
        guard target.id != tab.id, let number = target.paneNumber else { return nil }
        return .action(
          .init(title: "Pane \(number) · \(target.displayTitle)") { show(tab.id, target.id) })
      }
      entries.append(.submenu(tab.paneNumber == nil ? "Show in Pane" : "Swap with Pane", children))
    }
    if let move = actions.movePane, let focused = actions.focusedTabID, focused != tab.id {
      entries.append(
        .submenu(
          "Move Beside Focused Pane",
          TabPaneEdge.allCases.map { edge in
            .action(.init(title: edge.label) { move(tab.id, focused, edge) })
          }))
    }
    if numberedPanes.isEmpty, let show = actions.showInPane {
      let target: TabPane = isSplit ? (tab.pane ?? .leading).other : .trailing
      entries.append(
        .action(
          .init(
            title: isSplit ? "Move to \(target.label) Pane" : "Open in Split View",
            symbol: "rectangle.split.2x1",
            identifier: isSplit ? "tab-menu-other-pane" : "tab-menu-split"
          ) {
            show(tab.id, target)
          }))
    }
    return entries
  }
}
