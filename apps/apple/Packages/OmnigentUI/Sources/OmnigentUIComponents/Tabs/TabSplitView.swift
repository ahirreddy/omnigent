import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Displays kept-alive window tabs as a single pane, classic split, or tiled layout.
public struct TabSplitView<Item: Identifiable> {
  fileprivate let (items, shownID): ([Item], Item.ID)
  fileprivate let paneOf: (Item) -> TabPane?
  fileprivate let (split, layout, actions): (TabSplitState?, PaneLayout<String>?, TabActions)
  private let updateContent: (NativeView, Item, NativeViewContext) -> Void
  private let content: (Item, NativeViewContext) -> NativeView
  /// Shows the selected tabs in the saved pane layout.
  public init(
    _ tabs: [Item], shownID: String, split: TabSplitState?, layout: PaneLayout<String>? = nil,
    actions: TabActions,
    updateContent: @escaping (NativeView, Item, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (Item, NativeViewContext) -> NativeView
  ) where Item.ID == String {
    (items, self.shownID, self.layout, self.split, self.actions) = (
      tabs, shownID, layout, split, actions
    )
    paneOf = { tab in TabPane.allCases.first { split?.activeID($0) == tab.id } }
    (self.updateContent, self.content) = (updateContent, content)
  }
  /// Provides one native view for each side of a two-pane split.
  public init(
    split: TabSplitState?, actions: TabActions,
    updateContent: @escaping (NativeView, TabPane, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (TabPane, NativeViewContext) -> NativeView
  ) where Item == TabPane {
    (layout, items) = (nil, split == nil ? [.leading] : TabPane.allCases)
    (shownID, self.split, self.actions) = (split?.focused ?? .leading, split, actions)
    (paneOf, self.updateContent, self.content) = ({ $0 }, updateContent, content)
  }
  /// Builds a tab region with its divider and drop targets.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    TabSplitSurface<Item>().tabWith { $0.show(self, in: context) }
  }
  /// Reconciles panes and actions on the existing tab region.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabSplitSurface<Item>)?.show(self, in: context)
  }
  fileprivate func keptTabs(in reg: TabSplitRegion) -> KeptAliveTabs<Item> {
    let tileIDs = reg.tree.map { Set($0.keys) } ?? []
    return KeptAliveTabs(
      items, fraction: reg.fraction, hinge: reg.hinge, layout: reg.tree,
      place: { item in
        if !tileIDs.isEmpty, let key = item.id as? String {
          return tileIDs.contains(key) ? .tile(key, isFocused: item.id == shownID) : .hidden
        }
        if let split = reg.classic {
          return paneOf(item).map { .pane($0, isFocused: $0 == split.focused) } ?? .hidden
        }
        return item.id == shownID ? .whole : .hidden
      }, updateContent: updateContent, content: content)
  }
  fileprivate func dropLayout(in reg: TabSplitRegion) -> PaneLayout<String>? {
    if let tree = reg.tree { return tree }
    guard actions.showTabInPane != nil, !reg.compact else { return nil }
    if let split = reg.classic, let left = split.leadingID, let right = split.trailingID {
      return .split(axis: .columns, ratio: reg.fraction, first: .pane(left), second: .pane(right))
    }
    return (shownID as? String).map { .pane($0) }
  }
}
nonisolated extension TabPane: Identifiable {
  /// Stable identifier for a split pane.
  public var id: Self { self }
}
private struct TabSplitRegion: Equatable {
  var (classic, tree): (TabSplitState?, PaneLayout<String>?)
  var (fraction, hinge, compact): (Double, CGRect?, Bool)
  var layout: WorkspaceDividerLayout? {
    tree.map(WorkspaceDividerLayout.tiled) ?? classic.map { _ in .classic(fraction, hinge: hinge) }
  }
  func preview(path: [Int], ratio: Double) -> Self {
    var next = self
    if let tree { next.tree = tree.resizing(at: path, to: ratio) } else { next.fraction = ratio }
    return next
  }
}
private final class TabSplitSurface<Item: Identifiable>: NativeLayoutView {
  private let (tabs, overlay) = (KeptTabsSurface<Item>(), WorkspacePaneOverlay())
  private var (model, ctx): (TabSplitView<Item>?, TabCtx) = (nil, .init())
  private var source: TabSplitRegion?
  private var (preview, refresh): (TabSplitRegion?, Bool) = (nil, false)
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([tabs, overlay])
    overlay.observeInteractions(on: self)
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.preview = nil }
      self?.requestLayout()
    }
    onHorizontalSizeClassChange { [weak self] in self?.requestLayout() }
  }
  func show(_ next: TabSplitView<Item>, in context: TabCtx) {
    (ctx, model, refresh) = (context, next, true)
    arrange(in: bounds)
  }
  override func arrange(in rect: CGRect) {
    guard let model, !rect.isEmpty else { return }
    let (compact, hinge) = tabSplitHinge()
    let tree = compact ? nil : model.layout
    let classic =
      !compact && tree == nil && TabSplitState.fits(width: rect.width) ? model.split : nil
    let saved = TabSplitRegion(
      classic: classic, tree: tree, fraction: classic?.fraction ?? 0.5, hinge: hinge,
      compact: compact)
    let moved = source?.classic != saved.classic || source?.tree != saved.tree
    if source != saved { preview = nil }
    source = saved
    let (cur, update) = (preview ?? saved, refresh || moved)
    refresh = false
    tabs.place(in: rect)
    tabs.show(model.keptTabs(in: cur), in: ctx, refresh: update)
    overlay.place(in: rect)
    let drop = model.dropLayout(in: cur)
    if !ctx.isTabContentHidden, let trk = ctx.tabDragTracker {
      let box = tabCoordinates
      (trk.contentFrame, trk.tileLayout, trk.isSplit) = (box, drop, cur.classic != nil)
      let pos: CGFloat? = cur.classic.map { _ in
        let lay = TabSplitLayout(width: box.width, fraction: cur.fraction, hinge: cur.hinge)
        return box.minX + lay.leading + lay.gap / 2
      }
      if trk.dividerX != pos { trk.dividerX = pos }
    }
    let divs: WorkspacePaneDividers? =
      if let lay = cur.layout, let base = saved.layout {
        WorkspacePaneDividers(
          layout: lay, source: base,
          drag: { [weak self] in self?.setPreview(saved.preview(path: $0, ratio: $1)) },
          commit: { [weak self] path, ratio in
            self?.setPreview(nil)
            if saved.tree != nil {
              self?.model?.actions.resizePane?(path, ratio)
            } else {
              self?.model?.actions.setSplitFraction?(ratio)
            }
          })
      } else { nil }
    let pres = WorkspacePaneOverlay.Presentation(
      dividers: divs, classic: cur.classic, fraction: cur.fraction, isTiled: cur.tree != nil,
      drop: drop, actions: model.actions)
    overlay.show(
      pres, in: ctx, focus: { [weak self] in self?.focusPane(at: $0) },
      cancel: { [weak self] in self?.setPreview(nil) })
  }
  private func focusPane(at point: CGPoint) {
    guard let model, let reg = preview ?? source, !ctx.isTabContentHidden else { return }
    if let tree = reg.tree {
      if let pane = tree.pane(at: point, in: bounds), pane.key != model.shownID as? String {
        model.actions.select(pane.key)
      }
      return
    }
    let lay = TabSplitLayout(width: bounds.width, fraction: reg.fraction, hinge: reg.hinge)
    if let pane = lay.pane(at: point.x), let classic = reg.classic, pane != classic.focused {
      model.actions.focusPane?(pane)
    }
  }
  private func setPreview(_ value: TabSplitRegion?) {
    guard value != preview else { return }
    preview = value
    requestLayout()
  }
}
nonisolated struct TabSplitLayout: Equatable {
  static let adjustStep = 0.05
  var (leading, gap, trailing): (CGFloat, CGFloat, CGFloat)
  var isAtHinge = false
  static func adjusted(_ fraction: Double, direction: AdjustmentStep, width: CGFloat? = nil)
    -> Double
  {
    let step = direction == .increment ? adjustStep : -adjustStep
    guard let width else { return fraction + step }
    return Self.fraction(
      at: (Self.fraction(at: fraction * width, width: width) + step) * width, width: width)
  }
  init(width: CGFloat, fraction: Double, hinge: CGRect? = nil) {
    let minW = TabSplitState.minimumPaneWidth
    if let hinge, hinge.minX >= minW, width - hinge.maxX >= minW {
      (leading, gap, trailing, isAtHinge) = (hinge.minX, hinge.width, width - hinge.maxX, true)
      return
    }
    gap = TabSplitMetrics.divider
    let room = max(0, width - gap)
    leading = min(
      max((room * TabSplitState.clamp(fraction)).rounded(), minW), max(minW, room - minW))
    trailing = max(0, room - leading)
  }
  func frame(of pane: TabPane, in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.minX + (pane == .leading ? 0 : leading + gap), y: bounds.minY,
      width: pane == .leading ? leading : trailing, height: bounds.height)
  }
  func pane(at pos: CGFloat) -> TabPane? {
    pos < leading ? .leading : (pos >= leading + gap ? .trailing : nil)
  }
  static func fraction(at pos: CGFloat, width: CGFloat) -> Double {
    guard width > 0 else { return 0.5 }
    let minW = TabSplitState.minimumPaneWidth
    return TabSplitState.clamp(Double(min(max(pos, minW), max(minW, width - minW)) / width))
  }
}
/// Edge where a tab is inserted relative to another pane.
nonisolated public enum TabPaneEdge: String, CaseIterable, Hashable, Sendable {
  case left, right, above, below
  /// Split axis created by inserting at this edge.
  public var axis: TerminalSplitAxis { self == .left || self == .right ? .columns : .rows }
  /// Whether the inserted tab precedes its neighbor in reading order.
  public var isBefore: Bool { self == .left || self == .above }
  /// Display label for menus.
  public var label: String { rawValue.capitalized }
}
nonisolated struct TabTileDrop {
  var (id, edge, preview, paneFrame, isCenter): (String, TabPaneEdge, CGRect, CGRect, Bool)
  var highlight: CGRect { isCenter ? paneFrame : preview }
  @MainActor func perform(_ source: String, actions: TabActions) -> Bool {
    guard source != id else { return false }
    if isCenter {
      guard let show = actions.showTabInPane else { return false }
      show(source, id)
    } else {
      guard let move = actions.movePane else { return false }
      move(source, id, edge)
    }
    return true
  }
  static func find(in layout: PaneLayout<String>, size: CGSize, at point: CGPoint) -> Self? {
    layout.pane(at: point, in: CGRect(origin: .zero, size: size)).map { target(in: $0, at: point) }
  }
  static func find(in panes: [PaneGeometry<String>.Pane], at point: CGPoint) -> Self? {
    panes.first { $0.frame.contains(point) }.map { target(in: $0, at: point) }
  }
  private static func target(in pane: PaneGeometry<String>.Pane, at point: CGPoint) -> Self {
    let box = pane.frame
    let (hor, ver) = ((point.x - box.minX) / box.width, (point.y - box.minY) / box.height)
    let edge: TabPaneEdge =
      min(hor, 1 - hor) < min(ver, 1 - ver)
      ? (hor < 0.5 ? .left : .right) : (ver < 0.5 ? .above : .below)
    let side: CGRectEdge =
      switch edge {
      case .left: .minXEdge
      case .right: .maxXEdge
      case .above: .minYEdge
      case .below: .maxYEdge
      }
    let span = edge.axis == .columns ? box.width : box.height
    let center = box.insetBy(dx: box.width / 4, dy: box.height / 4).contains(point)
    return Self(
      id: pane.key, edge: edge, preview: box.divided(atDistance: span / 2, from: side).slice,
      paneFrame: box, isCenter: center)
  }
}
enum WorkspaceDividerLayout: Equatable {
  case classic(Double, hinge: CGRect? = nil)
  case tiled(PaneLayout<String>)
  case terminal(TerminalSplitLayout)
  func grips(in area: CGRect) -> [WorkspaceDividerGeometry] {
    switch self {
    case .classic(let frac, let hinge):
      let div = PaneDivider(path: [], axis: .columns, ratio: frac, area: area)
      return [
        .init(divider: div, style: .classic(.init(width: area.width, fraction: frac, hinge: hinge)))
      ]
    case .tiled(let tree):
      return tree.geometry(in: area).dividers.map { .init(divider: $0, style: .tiled) }
    case .terminal(let tree):
      return tree.geometry(in: area).dividers.map { .init(divider: $0, style: .terminal) }
    }
  }
}
struct WorkspaceDividerGeometry: Equatable {
  enum Style: Equatable {
    case classic(TabSplitLayout)
    case tiled, terminal
  }
  let (divider, style): (PaneDivider, Style)
  private var classic: TabSplitLayout? { if case .classic(let lay) = style { lay } else { nil } }
  var isClassic: Bool { classic != nil }
  var isLocked: Bool { classic?.isAtHinge == true }
  var identifier: String { meta.id }
  var label: String { meta.label }
  private var meta: (id: String, label: String) {
    switch style {
    case .classic: ("tab-split-divider", sloc("Split divider"))
    case .tiled: ("tab-tiles-divider", sloc("Resize tab panes"))
    case .terminal: ("terminal-split-divider", sloc("Resize terminal panes"))
    }
  }
  var value: String {
    "\(Int(isClassic ? divider.ratio * 100 : (divider.ratio * 100).rounded())) percent"
  }
  var frame: CGRect {
    let (area, wid) = (divider.area, isLocked ? TabSplitMetrics.divider : TabSplitMetrics.handle)
    let mid = classic.map { area.minX + $0.leading + $0.gap / 2 } ?? divider.offset
    return divider.axis == .columns
      ? CGRect(x: mid - wid / 2, y: area.minY, width: wid, height: area.height)
      : CGRect(x: area.minX, y: mid - wid / 2, width: area.width, height: wid)
  }
  func ratio(at point: CGPoint) -> Double {
    isClassic
      ? TabSplitLayout.fraction(at: point.x - divider.area.minX, width: divider.area.width)
      : divider.ratio(at: point)
  }
  func adjusted(_ dir: AdjustmentStep) -> Double {
    let next = TabSplitLayout.adjusted(
      divider.ratio, direction: dir, width: isClassic ? divider.area.width : nil)
    return isClassic ? next : TerminalSplitLayout.clamped(next)
  }
}
struct WorkspaceDividerDrag {
  let start: CGPoint
  private(set) var lastRatio: Double?
  mutating func move(to pos: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    guard !grip.isLocked, lastRatio != nil || hypot(pos.x - start.x, pos.y - start.y) >= 1 else {
      return nil
    }
    let ratio = grip.ratio(at: pos)
    guard ratio != lastRatio else { return nil }
    lastRatio = ratio
    return ratio
  }
  func finish(at pos: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    lastRatio != nil && !grip.isLocked ? grip.ratio(at: pos) : nil
  }
}
struct WorkspacePaneDividers {
  let (layout, source): (WorkspaceDividerLayout, WorkspaceDividerLayout)
  let (drag, commit): (([Int], Double) -> Void, ([Int], Double) -> Void)
}
enum PaneArrangement: String, CaseIterable {
  case columns = "Columns"
  case rows = "Rows"
  case grid = "Grid"
  var symbol: String {
    switch self {
    case .columns: "rectangle.split.2x1"
    case .rows: "rectangle.split.1x2"
    case .grid: "square.grid.2x2"
    }
  }
}
extension PaneLayout {
  func arranged(_ arrangement: PaneArrangement) -> Self {
    let leaves = keys.map(Self.pane)
    if arrangement != .grid {
      return Self.balanced(leaves[...], axis: arrangement == .columns ? .columns : .rows)
    }
    let count = Int(Double(leaves.count).squareRoot().rounded())
    var (rem, rows): (ArraySlice<Self>, [Self]) = (leaves[...], [])
    for idx in 0..<count {
      let wid = (rem.count + count - idx - 1) / (count - idx)
      rows.append(Self.balanced(rem.prefix(wid), axis: .columns))
      rem = rem.dropFirst(wid)
    }
    return Self.balanced(rows[...], axis: .rows)
  }
  private static func balanced(_ nodes: ArraySlice<Self>, axis: TerminalSplitAxis) -> Self {
    if nodes.count == 1 { return nodes[nodes.startIndex] }
    let half = (nodes.count + 1) / 2
    let fst = balanced(nodes.prefix(half), axis: axis)
    let snd = balanced(nodes.dropFirst(half), axis: axis)
    return .split(axis: axis, ratio: Double(half) / Double(nodes.count), first: fst, second: snd)
  }
  /// Moves a visible pane to an edge of another, or swaps their contents at the center.
  public func moving(_ source: Key, to target: Key, edge: TabPaneEdge?) -> Self {
    guard source != target, keys.contains(source), keys.contains(target) else { return self }
    guard let edge, let rest = removing(source) else { return swapping(source, target) }
    return rest.splitting(target, with: source, axis: edge.axis, before: edge.isBefore)
  }
}
#if os(macOS)
  class MacWindowEventMonitorView: NSView {
    private var monitor: Any?
    var eventMask: NSEvent.EventTypeMask { [] }
    func handleMonitorEvent(_ event: NSEvent) -> NSEvent? { event }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard unsafe window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: eventMask) { [weak self] event in
        self?.handleMonitorEvent(event) ?? event
      }
    }
    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
  final class PaneClickMonitor: MacWindowEventMonitorView {
    var onClick: (@MainActor (CGPoint) -> Void)?
    override var isFlipped: Bool { true }
    override var eventMask: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown] }
    override func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
      handleMouseDown(at: event.locationInWindow, in: event.window)
      return event
    }
    func handleMouseDown(at loc: NSPoint, in src: NSWindow?) {
      guard let win = unsafe window, src === win else { return }
      let pos = convert(loc, from: nil)
      if bounds.contains(pos) { onClick?(pos) }
    }
  }
#else
  final class PaneTapRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
      super.init(target: nil, action: nil)
      (cancelsTouchesInView, delaysTouchesBegan) = (false, false)
      (delaysTouchesEnded, delegate) = (false, self)
    }
    func gestureRecognizer(
      _ rec: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
  }
#endif
