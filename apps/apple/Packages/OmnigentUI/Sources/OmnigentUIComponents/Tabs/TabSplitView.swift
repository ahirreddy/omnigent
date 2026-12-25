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
  fileprivate let items: [Item]
  fileprivate let shownID: Item.ID
  fileprivate let paneOf: (Item) -> TabPane?
  fileprivate let split: TabSplitState?
  fileprivate let layout: PaneLayout<String>?
  fileprivate let actions: TabActions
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
    self.updateContent = updateContent
    self.content = content
  }
  /// Provides one native view for each side of a two-pane split.
  public init(
    split: TabSplitState?, actions: TabActions,
    updateContent: @escaping (NativeView, TabPane, NativeViewContext) -> Void = { _, _, _ in },
    content: @escaping (TabPane, NativeViewContext) -> NativeView
  ) where Item == TabPane {
    (layout, items, shownID, self.split, self.actions) = (
      nil, split == nil ? [.leading] : TabPane.allCases, split?.focused ?? .leading, split, actions
    )
    paneOf = { $0 }
    self.updateContent = updateContent
    self.content = content
  }
  /// Builds a tab region with its divider and drop targets.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TabSplitSurface<Item>()
    view.show(self, in: context)
    return view
  }
  /// Reconciles panes and actions on the existing tab region.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabSplitSurface<Item>)?.show(self, in: context)
  }
  fileprivate func keptTabs(in region: TabSplitRegion) -> KeptAliveTabs<Item> {
    let tileIDs = region.tree.map { Set($0.keys) } ?? []
    return KeptAliveTabs(
      items, fraction: region.fraction, hinge: region.hinge, layout: region.tree,
      place: { item in
        if !tileIDs.isEmpty, let key = item.id as? String {
          return tileIDs.contains(key) ? .tile(key, isFocused: item.id == shownID) : .hidden
        }
        if let split = region.classic {
          return paneOf(item).map { .pane($0, isFocused: $0 == split.focused) } ?? .hidden
        }
        return item.id == shownID ? .whole : .hidden
      }, updateContent: updateContent, content: content)
  }
  fileprivate func dropLayout(in region: TabSplitRegion) -> PaneLayout<String>? {
    if let tree = region.tree { return tree }
    guard actions.showTabInPane != nil, !region.compact else { return nil }
    if let split = region.classic, let left = split.leadingID, let right = split.trailingID {
      return .split(
        axis: .columns, ratio: region.fraction, first: .pane(left), second: .pane(right))
    }
    return (shownID as? String).map { .pane($0) }
  }
}
nonisolated extension TabPane: Identifiable {
  /// Stable identifier for a split pane.
  public var id: Self { self }
}
private struct TabSplitRegion: Equatable {
  var classic: TabSplitState?
  var tree: PaneLayout<String>?
  var fraction: Double
  var hinge: CGRect?
  var compact: Bool
  var layout: WorkspaceDividerLayout? {
    if let tree { return .tiled(tree) }
    return classic == nil ? nil : .classic(fraction, hinge: hinge)
  }
  func preview(path: [Int], ratio: Double) -> Self {
    var next = self
    if let tree { next.tree = tree.resizing(at: path, to: ratio) } else { next.fraction = ratio }
    return next
  }
}
private final class TabSplitSurface<Item: Identifiable>: NativeLayoutView {
  private let (tabs, overlay) = (KeptTabsSurface<Item>(), WorkspacePaneOverlay(frame: .zero))
  private var model: TabSplitView<Item>?
  private var context = NativeViewContext()
  private var (source, preview): (TabSplitRegion?, TabSplitRegion?) = (nil, nil)
  private var refresh = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([tabs, overlay])
    overlay.observeInteractions(on: self)
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.preview = nil }
      self?.requestLayout()
    }
    observeCompactWidthChange { [weak self] in self?.requestLayout() }
  }
  func show(_ next: TabSplitView<Item>, in context: NativeViewContext) {
    (self.context, model, refresh) = (context, next, true)
    arrange(in: bounds)
  }
  override func arrange(in rect: CGRect) {
    guard let model, !rect.isEmpty else { return }
    let saved = region(for: model, width: rect.width)
    let placementChanged = source?.classic != saved.classic || source?.tree != saved.tree
    if source != saved { preview = nil }
    source = saved
    let (current, update) = (preview ?? saved, refresh || placementChanged)
    refresh = false
    tabs.place(in: rect)
    tabs.show(model.keptTabs(in: current), in: context, refresh: update)
    overlay.place(in: rect)
    let tracker = context.isTabContentHidden ? nil : context.tabDragTracker
    let drop = model.dropLayout(in: current)
    if let tracker { track(current, drop: drop, in: tracker) }
    overlay.show(
      .init(
        dividers: controls(for: current, source: saved), classic: current.classic,
        fraction: current.fraction, isTiled: current.tree != nil, drop: drop, actions: model.actions
      ), in: context, focus: { [weak self] in self?.focusPane(at: $0) },
      cancel: { [weak self] in self?.setPreview(nil) })
  }
  private func region(for model: TabSplitView<Item>, width: CGFloat) -> TabSplitRegion {
    let (compact, hinge) = splitCompactAndHinge()
    let tree = compact ? nil : model.layout
    let classic = !compact && tree == nil && TabSplitState.fits(width: width) ? model.split : nil
    return TabSplitRegion(
      classic: classic, tree: tree, fraction: classic?.fraction ?? 0.5, hinge: hinge,
      compact: compact)
  }
  private func track(
    _ region: TabSplitRegion, drop: PaneLayout<String>?, in tracker: TabDragTracker
  ) {
    let frame = tabCoordinates
    (tracker.contentFrame, tracker.tileLayout, tracker.isSplit) = (
      frame, drop, region.classic != nil
    )
    var position: CGFloat?
    if region.classic != nil {
      let panes = TabSplitLayout(width: frame.width, fraction: region.fraction, hinge: region.hinge)
      position = frame.minX + panes.leading + panes.gap / 2
    }
    if tracker.dividerX != position { tracker.dividerX = position }
  }
  private func focusPane(at point: CGPoint) {
    guard let model, let region = preview ?? source, !context.isTabContentHidden else { return }
    if let tree = region.tree {
      if let pane = tree.pane(at: point, in: bounds), pane.key != model.shownID as? String {
        model.actions.select(pane.key)
      }
      return
    }
    let layout = TabSplitLayout(width: bounds.width, fraction: region.fraction, hinge: region.hinge)
    if let pane = layout.pane(at: point.x), let classic = region.classic, pane != classic.focused {
      model.actions.focusPane?(pane)
    }
  }
  private func setPreview(_ value: TabSplitRegion?) {
    guard value != preview else { return }
    preview = value
    requestLayout()
  }
  private func controls(for current: TabSplitRegion, source: TabSplitRegion)
    -> WorkspacePaneDividers?
  {
    guard let layout = current.layout, let saved = source.layout else { return nil }
    return WorkspacePaneDividers(
      layout: layout, source: saved,
      drag: { [weak self] path, ratio in self?.setPreview(source.preview(path: path, ratio: ratio))
      },
      commit: { [weak self] path, ratio in
        self?.setPreview(nil)
        if source.tree != nil {
          self?.model?.actions.resizePane?(path, ratio)
        } else {
          self?.model?.actions.setSplitFraction?(ratio)
        }
      })
  }
}
nonisolated struct TabSplitLayout: Equatable {
  static let adjustStep = 0.05
  var leading: CGFloat
  var gap: CGFloat
  var trailing: CGFloat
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
    let minimum = TabSplitState.minimumPaneWidth
    if let hinge, hinge.minX >= minimum, width - hinge.maxX >= minimum {
      (leading, gap, trailing, isAtHinge) = (hinge.minX, hinge.width, width - hinge.maxX, true)
      return
    }
    gap = TabSplitMetrics.divider
    let room = max(0, width - gap)
    leading = min(
      max((room * TabSplitState.clamp(fraction)).rounded(), minimum), max(minimum, room - minimum))
    trailing = max(0, room - leading)
  }
  func frame(of pane: TabPane, in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.minX + (pane == .leading ? 0 : leading + gap), y: bounds.minY,
      width: pane == .leading ? leading : trailing, height: bounds.height)
  }
  func pane(at position: CGFloat) -> TabPane? {
    position < leading ? .leading : (position >= leading + gap ? .trailing : nil)
  }
  static func fraction(at position: CGFloat, width: CGFloat) -> Double {
    guard width > 0 else { return 0.5 }
    let minimum = TabSplitState.minimumPaneWidth
    let clamped = min(max(position, minimum), max(minimum, width - minimum))
    return TabSplitState.clamp(Double(clamped / width))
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
  var id: String
  var edge: TabPaneEdge
  var preview: CGRect
  var paneFrame: CGRect
  var isCenter: Bool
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
    let frame = pane.frame
    let (horizontal, vertical) = (
      (point.x - frame.minX) / frame.width, (point.y - frame.minY) / frame.height
    )
    let edge: TabPaneEdge =
      min(horizontal, 1 - horizontal) < min(vertical, 1 - vertical)
      ? (horizontal < 0.5 ? .left : .right) : (vertical < 0.5 ? .above : .below)
    let side: CGRectEdge =
      switch edge {
      case .left: .minXEdge
      case .right: .maxXEdge
      case .above: .minYEdge
      case .below: .maxYEdge
      }
    let span = edge.axis == .columns ? frame.width : frame.height
    return Self(
      id: pane.key, edge: edge, preview: frame.divided(atDistance: span / 2, from: side).slice,
      paneFrame: frame,
      isCenter: frame.insetBy(dx: frame.width / 4, dy: frame.height / 4).contains(point))
  }
}
enum WorkspaceDividerLayout: Equatable {
  case classic(Double, hinge: CGRect? = nil)
  case tiled(PaneLayout<String>)
  case terminal(TerminalSplitLayout)
  func grips(in area: CGRect) -> [WorkspaceDividerGeometry] {
    switch self {
    case .classic(let fraction, let hinge):
      [
        .init(
          divider: PaneDivider(path: [], axis: .columns, ratio: fraction, area: area),
          style: .classic(TabSplitLayout(width: area.width, fraction: fraction, hinge: hinge)))
      ]
    case .tiled(let tree):
      tree.geometry(in: area).dividers.map { .init(divider: $0, style: .tiled) }
    case .terminal(let tree):
      tree.geometry(in: area).dividers.map { .init(divider: $0, style: .terminal) }
    }
  }
}
struct WorkspaceDividerGeometry: Equatable {
  enum Style: Equatable {
    case classic(TabSplitLayout)
    case tiled, terminal
  }
  let divider: PaneDivider
  let style: Style
  private var classic: TabSplitLayout? {
    if case .classic(let layout) = style { layout } else { nil }
  }
  var isClassic: Bool { classic != nil }
  var isLocked: Bool { classic?.isAtHinge == true }
  var identifier: String {
    switch style {
    case .classic: "tab-split-divider"
    case .tiled: "tab-tiles-divider"
    case .terminal: "terminal-split-divider"
    }
  }
  var label: String {
    switch style {
    case .classic: String(localized: "Split divider")
    case .tiled: String(localized: "Resize tab panes")
    case .terminal: String(localized: "Resize terminal panes")
    }
  }
  var value: String {
    let percent = divider.ratio * 100
    return "\(Int(isClassic ? percent : percent.rounded())) percent"
  }
  var frame: CGRect {
    let area = divider.area
    let center = classic.map { area.minX + $0.leading + $0.gap / 2 } ?? divider.offset
    let width = isLocked ? TabSplitMetrics.divider : TabSplitMetrics.handle
    return divider.axis == .columns
      ? CGRect(x: center - width / 2, y: area.minY, width: width, height: area.height)
      : CGRect(x: area.minX, y: center - width / 2, width: area.width, height: width)
  }
  func ratio(at point: CGPoint) -> Double {
    isClassic
      ? TabSplitLayout.fraction(at: point.x - divider.area.minX, width: divider.area.width)
      : divider.ratio(at: point)
  }
  func adjusted(_ direction: AdjustmentStep) -> Double {
    let ratio = TabSplitLayout.adjusted(
      divider.ratio, direction: direction, width: isClassic ? divider.area.width : nil)
    return isClassic ? ratio : TerminalSplitLayout.clamped(ratio)
  }
}
struct WorkspaceDividerDrag {
  let start: CGPoint
  private(set) var lastRatio: Double?
  mutating func move(to point: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    guard !grip.isLocked, lastRatio != nil || hypot(point.x - start.x, point.y - start.y) >= 1
    else { return nil }
    let ratio = grip.ratio(at: point)
    guard ratio != lastRatio else { return nil }
    lastRatio = ratio
    return ratio
  }
  func finish(at point: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    lastRatio != nil && !grip.isLocked ? grip.ratio(at: point) : nil
  }
}
struct WorkspacePaneDividers {
  let layout: WorkspaceDividerLayout
  let source: WorkspaceDividerLayout
  let drag: ([Int], Double) -> Void
  let commit: ([Int], Double) -> Void
}
/// Small numeric badge matching a visible tab to its workspace pane.
public struct PaneNumberBadge {
  let number: Int
  /// Creates a badge for the given pane number.
  public init(_ number: Int) { self.number = number }
  /// Displays the pane number with a VoiceOver label.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let font = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.caption2).pointSize, weight: .semibold)
    let label = contentLabel(String(number), font: font, lines: 1)
    label.describeContent("Pane \(number)")
    let stack = NativeStack(.vertical, alignment: .center, views: [label])
    let fit = label.contentSizeThatFits()
    stack.backdrop = ThemeBackdrop(
      .card(tint: .system(NativeColor.primaryText.applyingOpacity(0.1))), in: context, radius: 3)
    return SizedContent(stack, width: max(fit.width + 6, 14), height: max(fit.height, 15))
  }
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
    switch arrangement {
    case .columns, .rows:
      return Self.balanced(leaves[...], axis: arrangement == .columns ? .columns : .rows)
    case .grid:
      let count = Int(Double(leaves.count).squareRoot().rounded())
      var remaining = leaves[...]
      var rows: [Self] = []
      for index in 0..<count {
        let width = (remaining.count + count - index - 1) / (count - index)
        rows.append(Self.balanced(remaining.prefix(width), axis: .columns))
        remaining = remaining.dropFirst(width)
      }
      return Self.balanced(rows[...], axis: .rows)
    }
  }
  private static func balanced(_ nodes: ArraySlice<Self>, axis: TerminalSplitAxis) -> Self {
    if nodes.count == 1 { return nodes[nodes.startIndex] }
    let half = (nodes.count + 1) / 2
    return .split(
      axis: axis, ratio: Double(half) / Double(nodes.count),
      first: balanced(nodes.prefix(half), axis: axis),
      second: balanced(nodes.dropFirst(half), axis: axis))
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
    func handleMouseDown(at location: NSPoint, in source: NSWindow?) {
      guard let window = unsafe window, source === window else { return }
      let point = convert(location, from: nil)
      if bounds.contains(point) { onClick?(point) }
    }
  }
#else
  final class PaneTapRecognizer: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
      super.init(target: nil, action: nil)
      (cancelsTouchesInView, delaysTouchesBegan, delaysTouchesEnded, delegate) = (
        false, false, false, self
      )
    }
    func gestureRecognizer(
      _ recognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
  }
#endif
