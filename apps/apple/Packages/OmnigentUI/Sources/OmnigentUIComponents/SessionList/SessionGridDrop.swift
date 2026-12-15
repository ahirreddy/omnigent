import CoreTransferable
import Foundation
public import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// A keyboard move between grid cells asks the new cell's editor to take input.
  public var gridComposerFocusRequest: Int {
    get { self[GridComposerFocusRequestOption.self] }
    set { self[GridComposerFocusRequestOption.self] = newValue }
  }

  private enum GridComposerFocusRequestOption: NativeContextKey {
    static let defaultValue: Int = 0
  }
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

/// A conversation can receive another session at an edge, or a sibling pane at its center.
public final class SessionGridDropView: NativeSlot {
  private var account: String?
  private var grid: String?
  private var acceptsSessions = false
  private var move: (@MainActor (String, TabPaneEdge?) -> Void)?
  private var split: (@MainActor (String, TabPaneEdge) -> Void)?
  private let highlight = CALayer()

  /// Installs the native drop surface around a conversation.
  public init(content: NativeView) {
    super.init(frame: .zero)
    self.content = content
    highlight.isHidden = true
    highlight.borderWidth = 2
    highlight.zPosition = 1
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(highlight)
    #else
      layer.addSublayer(highlight)
      addInteraction(UIDropInteraction(delegate: self))
    #endif
  }

  /// Use a content view when constructing a grid target.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  /// Only cells belonging to this grid and sessions belonging to this account can be dropped.
  public func configure(
    account: String?, grid: String? = nil, acceptsSessions: Bool = true,
    move: (@MainActor (String, TabPaneEdge?) -> Void)? = nil,
    split: @escaping @MainActor (String, TabPaneEdge) -> Void
  ) {
    self.account = account
    self.grid = grid
    self.acceptsSessions = acceptsSessions
    self.move = move
    self.split = split
    #if os(macOS)
      var types: [NSPasteboard.PasteboardType] = []
      if account != nil {
        if acceptsSessions { types.append(Self.sessionType) }
        if grid != nil, move != nil { types.append(Self.cellType) }
      }
      if registeredDraggedTypes != types {
        unregisterDraggedTypes()
        if !types.isEmpty { registerForDraggedTypes(types) }
      }
    #endif
  }

  private func target(at location: CGPoint) -> TabTileDrop? {
    TabTileDrop.find(in: .pane("cell"), size: bounds.size, at: location)
  }

  @discardableResult
  func perform(_ cell: GridCellDrag, at location: CGPoint) -> Bool {
    guard cell.account == account, cell.grid == grid, let move, let target = target(at: location)
    else { return false }
    move(cell.id, target.isCenter ? nil : target.edge)
    return true
  }

  @discardableResult
  func perform(_ row: GridSessionDrag, at location: CGPoint) -> Bool {
    guard acceptsSessions, row.account == account, let split, let target = target(at: location)
    else { return false }
    split(row.id, target.edge)
    return true
  }

  private func preview(cell: Bool, at location: CGPoint) -> Bool {
    guard let target = target(at: location) else {
      highlight.isHidden = true
      return false
    }
    let tint = NativeColor.systemAccent
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    highlight.backgroundColor = tint.withAlphaComponent(0.18).cgColor
    highlight.borderColor = tint.cgColor
    highlight.frame = cell ? target.highlight : target.preview
    highlight.isHidden = false
    CATransaction.commit()
    return true
  }

  #if os(macOS)
    private static let cellType = NSPasteboard.PasteboardType(UTType.gridCell.identifier)
    private static let sessionType = NSPasteboard.PasteboardType(UTType.gridSession.identifier)

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let types = sender.draggingPasteboard.types ?? []
      let cell = types.contains(Self.cellType)
      guard account != nil,
        cell ? grid != nil && move != nil : acceptsSessions && types.contains(Self.sessionType),
        preview(cell: cell, at: convert(sender.draggingLocation, from: nil))
      else { return [] }
      return cell ? .move : .copy
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      highlight.isHidden = true
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      highlight.isHidden = true
      let point = convert(sender.draggingLocation, from: nil)
      let board = sender.draggingPasteboard
      if let data = board.data(forType: Self.cellType),
        let cell = try? JSONDecoder().decode(GridCellDrag.self, from: data)
      {
        return perform(cell, at: point)
      }
      guard let data = board.data(forType: Self.sessionType),
        let row = try? JSONDecoder().decode(GridSessionDrag.self, from: data)
      else { return false }
      return perform(row, at: point)
    }
  #endif
}

#if os(iOS)
  extension SessionGridDropView: UIDropInteractionDelegate {
    private func provider(_ session: any UIDropSession, type: UTType) -> NSItemProvider? {
      session.items.first { $0.itemProvider.hasItemConformingToTypeIdentifier(type.identifier) }?
        .itemProvider
    }

    /// Matches the session and sibling pane formats accepted by the current board.
    public func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      guard account != nil else { return false }
      if grid != nil, move != nil, provider(session, type: .gridCell) != nil { return true }
      return acceptsSessions && provider(session, type: .gridSession) != nil
    }

    /// Updates the split or swap preview as the drag crosses an edge.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let cell = provider(session, type: .gridCell) != nil
      guard preview(cell: cell, at: session.location(in: self)) else {
        return UIDropProposal(operation: .cancel)
      }
      return UIDropProposal(operation: cell ? .move : .copy)
    }

    /// Clears the edge highlight when the pointer leaves.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { highlight.isHidden = true }

    /// Clears the edge highlight after a drag cancellation.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession
    ) { highlight.isHidden = true }

    /// Loads the selected payload and checks the destination when the data arrives.
    public func dropInteraction(
      _ interaction: UIDropInteraction, performDrop session: any UIDropSession
    ) {
      highlight.isHidden = true
      let point = session.location(in: self)
      if let provider = provider(session, type: .gridCell) {
        _ = provider.loadTransferable(type: GridCellDrag.self) { [weak self] result in
          guard case .success(let cell) = result else { return }
          Task { @MainActor in self?.perform(cell, at: point) }
        }
      } else if let provider = provider(session, type: .gridSession) {
        _ = provider.loadTransferable(type: GridSessionDrag.self) { [weak self] result in
          guard case .success(let row) = result else { return }
          Task { @MainActor in self?.perform(row, at: point) }
        }
      }
    }
  }
#endif
