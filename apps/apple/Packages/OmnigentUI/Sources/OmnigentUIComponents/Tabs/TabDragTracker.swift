public import Observation
import SwiftUI

/// Tracks a tab dragged out of the strip so the content can preview and take the drop. The
/// shell puts one in the environment; the strip reports the pointer, the split view its frame.
@Observable
public final class TabDragTracker {
  /// How much of each side of a single pane is a drop target that splits the window.
  static let edgeShare = 0.3

  /// The dragged tab, while it is over the content.
  public private(set) var draggedID: String?
  /// Its pane in a split window.
  private(set) var draggedPane: TabPane?
  /// The pointer, in global coordinates, while it is below the strip.
  private(set) var location: CGPoint?
  /// The other pane, while the tab is over that pane's section of the strip.
  private(set) var section: TabPane?
  /// The content area, in global coordinates.
  @ObservationIgnored var contentFrame: CGRect = .zero
  @ObservationIgnored var tileLayout: PaneLayout<String>?
  var tileTarget: TabTileDrop? {
    guard let tileLayout, let location, contentFrame.contains(location),
      let drop = TabTileDrop.find(
        in: tileLayout, size: contentFrame.size,
        at: CGPoint(x: location.x - contentFrame.minX, y: location.y - contentFrame.minY)),
      drop.id != draggedID
    else { return nil }
    return drop
  }
  /// The content shows two panes.
  @ObservationIgnored var isSplit = false
  /// Where the panes' divider is, in global coordinates, so the strip's sections line up.
  var dividerX: CGFloat?

  /// Creates a tracker.
  public init() {}

  /// The pane a release would show the dragged tab in. In a split it is the other pane, under
  /// the pointer or under the strip section the tab is over; else either edge of the content.
  public var target: TabPane? {
    if let section { return section }
    guard tileLayout == nil else { return nil }
    guard let location, contentFrame.width > 0, contentFrame.contains(location) else {
      return nil
    }
    if isSplit {
      let pane: TabPane = location.x < (dividerX ?? contentFrame.midX) ? .leading : .trailing
      return pane == draggedPane ? nil : pane
    }
    let share = (location.x - contentFrame.minX) / contentFrame.width
    if share < Self.edgeShare { return .leading }
    return share > 1 - Self.edgeShare ? .trailing : nil
  }

  /// The drag moved.
  /// - Parameters:
  ///   - id: The tab.
  ///   - pane: Its pane, in a split window.
  ///   - location: The pointer in global coordinates, or `nil` while it is over the strip.
  ///   - section: The other pane, while the pointer is over that pane's section of the strip.
  func update(id: String, pane: TabPane?, location: CGPoint?, section: TabPane? = nil) {
    if draggedID != id { draggedID = id }
    if draggedPane != pane { draggedPane = pane }
    if self.location != location { self.location = location }
    if self.section != section { self.section = section }
  }

  /// The drag ended.
  func end() {
    draggedID = nil
    draggedPane = nil
    location = nil
    section = nil
  }
}

/// The text a tab drags as on iPad, so only a tab from this app's strip drops into a pane.
nonisolated enum TabDropPayload {
  static let prefix = "omnigent-tab:"

  static func text(for id: String) -> String { prefix + id }

  static func tabID(in text: String) -> String? {
    text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
  }
}

#if os(iOS)
  import CoreTransferable
  import UniformTypeIdentifiers

  /// Only one strip or overview accepts a reorder, even when two windows show the same session.
  nonisolated struct TabReorderDrag: Codable, Transferable {
    let scope: UUID
    let tab: String

    static var transferRepresentation: some TransferRepresentation {
      CodableRepresentation(contentType: UTType(exportedAs: "ai.omnigent.tab-overview-card"))
        .visibility(.ownProcess)
      ProxyRepresentation(exporting: { (drag: Self) in TabDropPayload.text(for: drag.tab) })
        .visibility(.ownProcess)
    }

    static func source(in items: [Self], scope: UUID) -> String? {
      guard items.count == 1, let item = items.first, item.scope == scope else { return nil }
      return item.tab
    }
  }

  extension View {
    func tabReorder(
      _ tab: String, in scope: UUID, move: @escaping (String, String) -> Bool
    ) -> some View {
      draggable(TabReorderDrag(scope: scope, tab: tab))
        .dropDestination(for: TabReorderDrag.self) { items, _ in
          guard let source = TabReorderDrag.source(in: items, scope: scope) else { return false }
          return move(source, tab)
        }
    }
  }
#endif
