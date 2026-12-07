import CoreTransferable
import Foundation
public import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
  /// A keyboard move between grid cells asks the new cell's editor to take input.
  @Entry public var gridComposerFocusRequest = 0
}

/// A saved grid or target session shown by its title.
nonisolated public struct SidebarGrid: Hashable, Sendable, Identifiable {
  /// The grid or session identifier.
  public var id: String
  /// Its displayed title.
  public var title: String

  /// Creates a sidebar grid or session target.
  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

extension SidebarGrid {
  var labelInfo: SidebarNavigationItem.LabelInfo {
    .init(title: title, symbol: "square.grid.2x2", identifier: "sidebar-grid-\(id)")
  }

  @MainActor func label(delete: (@MainActor () -> Void)?) -> some View {
    Label(title, systemImage: labelInfo.symbol)
      .accessibilityIdentifier(labelInfo.identifier)
      .contextMenu {
        if let delete {
          Button(Self.deleteTitle, systemImage: "trash", role: .destructive, action: delete)
        }
      }
  }

  static var deleteTitle: String { String(localized: "Delete Grid") }

  @MainActor func deleteAction(in actions: SidebarActions) -> (@MainActor () -> Void)? {
    guard let delete = actions.deleteGrid else { return nil }
    return { delete(id) }
  }
}

extension UTType {
  nonisolated static let gridSession = UTType(
    exportedAs: "ai.omnigent.session-grid-row")
  nonisolated static let gridCell = UTType(exportedAs: "ai.omnigent.session-grid-cell")
}

/// The text proxy keeps existing sidebar project, pin and nest destinations working.
nonisolated struct GridSessionDrag: Codable, Transferable {
  let id: String
  let account: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .gridSession)
    ProxyRepresentation(exporting: { (row: Self) in SidebarDragItem.session(row.id).payload })
  }
}

nonisolated struct GridCellDrag: Codable, Transferable {
  let id: String
  let grid: String
  let account: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .gridCell)
  }
}

extension View {
  /// A grid's cell title can be dragged to swap or rearrange its panes.
  @ViewBuilder public func gridCellDrag(_ id: String, grid: String, account: String?) -> some View {
    if let account { draggable(GridCellDrag(id: id, grid: grid, account: account)) } else { self }
  }

  /// Accept a sidebar session on an edge of this conversation.
  public func sessionGridDrop(
    account: String?, grid: String? = nil, acceptsSessions: Bool = true,
    move: (@MainActor (String, TabPaneEdge?) -> Void)? = nil,
    split: @escaping @MainActor (String, TabPaneEdge) -> Void
  ) -> some View {
    modifier(
      GridDropTarget(
        account: account, grid: grid, acceptsSessions: acceptsSessions, move: move, split: split))
  }
}

private struct GridDropTarget: ViewModifier {
  let account: String?
  let grid: String?
  let acceptsSessions: Bool
  let move: (@MainActor (String, TabPaneEdge?) -> Void)?
  let split: @MainActor (String, TabPaneEdge) -> Void
  @State private var size = CGSize.zero
  @State private var preview: CGRect?

  @ViewBuilder func body(content: Content) -> some View {
    if let account {
      content
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          size = $0
        }
        .onDrop(
          of: (acceptsSessions ? [.gridSession] : []) + (grid == nil ? [] : [.gridCell]),
          delegate: GridDropDelegate(
            account: account, grid: grid, size: size, preview: $preview, move: move, split: split)
        )
        .overlay(alignment: .topLeading) {
          if let preview {
            Rectangle().fill(Color.accentColor.opacity(0.18))
              .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) }
              .frame(width: preview.width, height: preview.height)
              .offset(x: preview.minX, y: preview.minY)
              .allowsHitTesting(false)
          }
        }
    } else {
      content
    }
  }
}

private struct GridDropDelegate: DropDelegate {
  let account: String
  let grid: String?
  let size: CGSize
  @Binding var preview: CGRect?
  let move: (@MainActor (String, TabPaneEdge?) -> Void)?
  let split: @MainActor (String, TabPaneEdge) -> Void

  func dropUpdated(info: DropInfo) -> DropProposal? {
    let cell = info.hasItemsConforming(to: [.gridCell])
    let bounds = CGRect(origin: .zero, size: size)
    preview = cell && isCenter(info.location) ? bounds : target(info.location)?.preview
    return DropProposal(operation: cell ? .move : .copy)
  }

  private func isCenter(_ point: CGPoint) -> Bool {
    CGRect(origin: .zero, size: size).insetBy(dx: size.width / 4, dy: size.height / 4).contains(
      point)
  }

  private func target(_ point: CGPoint) -> TabTileDrop? {
    TabTileDrop.find(in: .pane("cell"), size: size, at: point)
  }

  func dropExited(info: DropInfo) { preview = nil }

  func performDrop(info: DropInfo) -> Bool {
    defer { preview = nil }
    guard let edge = target(info.location)?.edge else { return false }
    if let grid, let move, let provider = info.itemProviders(for: [.gridCell]).first {
      let position = isCenter(info.location) ? nil : edge
      _ = provider.loadTransferable(type: GridCellDrag.self) { result in
        guard case .success(let cell) = result, cell.account == account, cell.grid == grid else {
          return
        }
        Task { @MainActor in move(cell.id, position) }
      }
      return true
    }
    guard let provider = info.itemProviders(for: [.gridSession]).first else { return false }
    _ = provider.loadTransferable(type: GridSessionDrag.self) { result in
      guard case .success(let row) = result, row.account == account else { return }
      Task { @MainActor in split(row.id, edge) }
    }
    return true
  }
}

extension SidebarView {
  @ViewBuilder var gridSection: some View {
    if !state.grids.isEmpty {
      Section("Grids", isExpanded: expansion(of: "Grids")) {
        ForEach(state.grids) { grid in
          gridRow(grid)
        }
      }
    }
  }

  func gridRow(_ grid: SidebarGrid) -> some View {
    grid.label(delete: grid.deleteAction(in: actions))
      .tag(SidebarDestination.grid(grid.id))
      .sidebarSelection(selection == .grid(grid.id))
  }

}
