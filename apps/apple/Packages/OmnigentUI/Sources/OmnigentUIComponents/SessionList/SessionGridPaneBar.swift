public import SwiftUI

/// The title and actions at the top of one conversation in a saved session grid.
public struct SessionGridPaneBar: View {
  let cell: SidebarGrid
  let number: Int?
  let grid: String
  let account: String?
  let focused: Bool
  let mode: SessionViewMode?
  let select: () -> Void
  let switchMode: (SessionViewMode) -> Void
  let expand: () -> Void
  let remove: () -> Void

  /// Creates the controls for a session. A missing mode hides the terminal switch.
  public init(
    cell: SidebarGrid, number: Int?, grid: String, account: String?, focused: Bool,
    mode: SessionViewMode?, select: @escaping () -> Void,
    switchMode: @escaping (SessionViewMode) -> Void, expand: @escaping () -> Void,
    remove: @escaping () -> Void
  ) {
    self.cell = cell
    self.number = number
    self.grid = grid
    self.account = account
    self.focused = focused
    self.mode = mode
    self.select = select
    self.switchMode = switchMode
    self.expand = expand
    self.remove = remove
  }

  /// The grid pane header.
  public var body: some View {
    #if os(macOS)
      MacGridPaneBar(source: self)
    #else
      HStack {
        gridCellTitle(cell)
        Spacer()
        if let mode {
          let terminal = mode == .terminal
          Button(terminal ? "Chat" : "Terminal", systemImage: terminal ? "bubble.left" : "terminal")
          {
            switchMode(terminal ? .chat : .terminal)
          }
          .labelStyle(.iconOnly)
        }
        Button("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") {
          expand()
        }
        .labelStyle(.iconOnly)
        Button("Remove \(cell.title) from Grid", systemImage: "xmark") {
          remove()
        }
        .labelStyle(.iconOnly).help("Remove \(cell.title) from this grid")
      }
      .buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 4)
      .background(focused ? Color.accentColor.opacity(0.16) : .clear)
    #endif
  }

  #if !os(macOS)
    private func gridCellTitle(_ cell: SidebarGrid) -> some View {
      Button {
        select()
      } label: {
        HStack(spacing: 5) {
          if let number { PaneNumberBadge(number) }
          Text(cell.title)
        }
      }
      .buttonStyle(.plain).lineLimit(1)
      .accessibilityIdentifier("grid-pane-title-\(cell.id)")
      .gridCellDrag(cell.id, grid: grid, account: account)
    }
  #endif
}
