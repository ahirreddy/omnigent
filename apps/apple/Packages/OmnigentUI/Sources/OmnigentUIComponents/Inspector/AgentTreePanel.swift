import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Agents tab showing the spawn tree as an indented list or interactive graph.
public struct AgentTreePanel {
  fileprivate let state: AgentTreeState
  fileprivate let actions: AgentTreeActions
  /// Creates the agents panel.
  public init(state: AgentTreeState, actions: AgentTreeActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Creates the agent tree with its list and graph controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    AgentPanelContent(self, in: context)
  }
  /// Refreshes the tree while retaining the current presentation and collapsed branches.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AgentPanelContent)?.show(self, in: context)
  }
}
private final class AgentPanelContent: NativeLayoutView {
  private var (source, context): (AgentTreePanel, NativeViewContext)
  private var (collapsed, showsGraph): (Set<String>, Bool) = ([], false)
  private let refresh: ContentAction
  private let (pane, picker) = (NativeSlot(), NativeSegments(label: "View", id: "agents.view-mode"))
  init(_ source: AgentTreePanel, in context: NativeViewContext) {
    (self.source, self.context) = (source, context)
    refresh = ContentAction(
      "Refresh agents", symbol: "arrow.clockwise", iconOnly: true, in: context
    ) {}
    super.init(frame: .zero)
    picker.show(["", ""], selected: 0)
    let modes = [
      ("list.bullet", "List view"), ("point.3.connected.trianglepath.dotted", "Graph view"),
    ]
    for (index, mode) in modes.enumerated() {
      #if os(macOS)
        let img = NSImage(systemSymbolName: mode.0, accessibilityDescription: mode.1)
        picker.setImage(img, forSegment: index)
        picker.setToolTip(mode.1, forSegment: index)
      #else
        let icon = UIImage(systemName: mode.0)
        icon?.accessibilityLabel = mode.1
        picker.setImage(icon, forSegmentAt: index)
      #endif
    }
    picker.onSelect = { [weak self] index in
      self?.showsGraph = index == 1
      self?.updatePane()
    }
    let header = hRow(
      insets: .init(leading: Space.medium, bottom: Space.small, trailing: Space.medium))
    header.appendSpace()
    header.append(refresh)
    header.append(picker)
    addSubview(NativeStack.columnFilling([header, contentDivider()], fill: pane))
    show(source, in: context)
  }
  func show(_ next: AgentTreePanel, in context: NativeViewContext) {
    (source, self.context) = (next, context)
    (refresh.isHidden, refresh.isEnabled) = (source.actions.refresh == nil, context.isEnabled)
    picker.isEnabled = context.isEnabled
    refresh.invoke = { [weak self] in self?.source.actions.refresh?() }
    refresh.explain("Refresh")
    updatePane()
    invalidateMeasurement()
  }
  private func updatePane() {
    picker.explain(showsGraph ? "Graph view" : "List view")
    let state = source.state
    if state.nodes.isEmpty {
      let failure = state.errorMessage.map {
        contentLabel(
          "Couldn't load the agents: \($0)", font: context.font(.caption1),
          color: context.tint(Theme.failure))
      }
      pane.content = inspectorCentered(failure ?? inspectorSpinner())
    } else if showsGraph {
      pane.reuse { AgentGraphView(in: context) }.show(
        state: state, open: source.actions.open, in: context)
    } else {
      let model = AgentTreeListModel(state: state, collapsed: collapsed, open: source.actions.open)
      {
        [weak self] id in
        self?.collapsed.toggle(id)
        self?.updatePane()
      }
      pane.reuse(AgentTreeListView.init).update(model, style: .init(environment: context))
    }
  }
}
extension AgentTreeActivity {
  private static let specs: [Self: (symbol: String, tint: ThemeColor)] = [
    .needsYou: ("questionmark", Theme.attention), .failed: ("exclamationmark", Theme.failure),
    .disconnected: ("bolt.horizontal", .secondary), .done: ("checkmark", Theme.success),
    .idle: ("pause.fill", .secondary),
  ]
  var tileSymbol: String { Self.specs[self]?.symbol ?? "ellipsis" }
  var tileTint: ThemeColor { Self.specs[self]?.tint ?? .secondary }
}
struct AgentsPanel {
  let state: ConversationViewState
  let open: (@MainActor (String) -> Void)?
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = AgentRows()
    content.show(self, in: context)
    return NativeScrollPane(content: content)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? NativeScrollPane)?.content as? AgentRows)?.show(self, in: context)
  }
}
private final class AgentRows: NativeSlot {
  private let rows = NativeStack(insets: .medium)
  private var (hadParent, links, targets) = (false, [PressableContent](), [String]())
  private var open: (@MainActor (String) -> Void)?
  func show(_ source: AgentsPanel, in context: NativeViewContext) {
    let state = source.state
    let parent = state.header.settings?.parentId.flatMap { $0 == state.header.id ? nil : $0 }
    open = source.open
    let children = SubagentGroup(state: state)?.children ?? []
    let ids = [parent].compactMap(\.self) + children.map(\.id)
    if content == nil || ids != targets || hadParent != (parent != nil) {
      (hadParent, targets) = (parent != nil, ids)
      links = ids.map { id in
        PressableContent(NativeView(), label: "", in: context) { [weak self] in self?.open?(id) }
      }
      rows.setViews(
        (parent == nil ? [NativeSlot().named("agents.main")] : []) + links
          + (children.isEmpty ? [NativeSlot()] : []))
      content = rows
    }
    let canOpen = open != nil && context.isEnabled
    if parent != nil, let first = links.first {
      first.content = mainRow("Parent session", symbol: "arrow.turn.left.up", in: context)
      first.button.configureAccessibility(id: "agents.parent", label: "Parent session")
      first.button.isEnabled = canOpen
    } else {
      (rows.subviews.first as? NativeSlot)?.content = mainRow(
        state.agentInfo?.name ?? "main", symbol: "cpu", in: context)
    }
    if children.isEmpty {
      (rows.subviews.last as? NativeSlot)?.content = contentLabel(
        "Sub-agents this session starts appear here.", font: context.font(.caption1),
        color: .secondaryText)
    }
    for (child, link) in zip(children, links.suffix(children.count)) {
      link.content = agentRow(child, in: context)
      link.button.configureAccessibility(
        id: "agents.child-\(child.id)", label: "\(child.title), \(child.statusLabel)")
      link.button.isEnabled = canOpen
      link.button.explain("Open \(child.title)")
    }
  }
  private func mainRow(_ name: String, symbol: String, in context: NativeViewContext) -> NativeView
  {
    NativeStack.iconRow(
      contentIcon(symbol), contentLabel(name, font: context.font(.callout, weight: .semibold)),
      spacing: Space.small, insets: .init(horizontal: 0, vertical: Space.small), alignment: .center)
  }
  private func agentRow(_ child: SubagentChild, in context: NativeViewContext) -> NativeView {
    let tint = context.tint(child.status.tileTint)
    let icon: NativeView =
      child.status == .working || child.status == .launching
      ? inspectorSpinner(compact: true)
      : contentIcon(child.status.tileSymbol, size: 14, color: tint)
    let tile = NativeStack(insets: .init(4), views: [icon])
    tile.setSurface(background: tint.withAlphaComponent(0.15), cornerRadius: 6)
    tile.hideFromAccessibility()
    let tileBox = SizedContent(tile, width: 22, height: 22)
    tileBox.explain(child.statusLabel)
    let heading = hRow(Space.extraSmall)
    heading.append(contentLabel(child.title, font: context.font(.body), lines: 1), share: 1)
    if let agent = child.agent {
      heading.append(
        contentLabel(agent, font: context.font(.caption1), color: .secondaryText, lines: 1),
        share: 1)
    }
    let detail = (child.error ?? child.activity ?? child.goal).map {
      contentLabel(
        $0, font: context.font(.caption1),
        color: child.error == nil ? .secondaryText : context.tint(Theme.failure), lines: 2)
    }
    let row = NativeStack.iconRow(
      tileBox, vCol(Space.tiny, [heading, detail]), spacing: Space.small,
      insets: .init(top: Space.small, leading: Space.medium, bottom: Space.small))
    if child.status == .done || child.status == .idle { row.setOpacity(0.75) }
    return row
  }
}
nonisolated enum AgentTreeListRow: Equatable, Identifiable, Sendable {
  case agent(AgentTreeNode)
  case error(String)
  case hint
  enum ID: Hashable, Sendable {
    case agent(String)
    case error, hint
  }
  var id: ID {
    switch self {
    case .agent(let node): .agent(node.id)
    case .error: .error
    case .hint: .hint
    }
  }
  var message: String? {
    switch self {
    case .error(let detail): "Couldn't refresh: \(detail)"
    case .hint: "Sub-agents this session starts appear here."
    case .agent: nil
    }
  }
}
extension AgentTreeState {
  func listRows(collapsed: Set<String>) -> [AgentTreeListRow] {
    var ids = Set<String>()
    var rows = visible(collapsed: collapsed).compactMap {
      ids.insert($0.id).inserted ? AgentTreeListRow.agent($0) : nil
    }
    if let errorMessage { rows.insert(.error(errorMessage), at: 0) }
    if nodes.count == 1 { rows.append(.hint) }
    return rows
  }
}
extension AgentTreeNode {
  fileprivate var routedModelHelp: String? { self.routedModel.map { "Smart routing picked \($0)" } }
  fileprivate var costHelp: String? {
    costLabel.map { $0.hasPrefix("~") ? "Estimated cost" : "Cost" }
  }
  fileprivate var accessibleCost: String? { costLabel.map { "\(costHelp ?? "Cost") \($0)" } }
  fileprivate var showsActivitySpinner: Bool {
    self.activity == .working || (depth > 0 && self.activity == .launching)
  }
  fileprivate var rowAccessibilityValue: String {
    [self.statusDetail, self.preview, routedModelHelp, accessibleCost].compactMap(\.self).joined(
      separator: ", ")
  }
}
struct AgentTreeCellStyle: Equatable {
  let scheme: InterfaceScheme
  let scale: CGFloat
  let (failure, attention, success, running, border):
    (NativeColor, NativeColor, NativeColor, NativeColor, NativeColor)
  init(environment env: NativeViewContext) {
    (scheme, scale) = (env.colorScheme, env.displayScale)
    (failure, attention, success, running, border) = (
      env.tint(Theme.failure), env.tint(Theme.attention), env.tint(Theme.success),
      env.tint(Theme.running), env.tint(.border)
    )
  }
  func tint(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou: attention
    case .failed: failure
    case .done: success
    default: .secondaryLabel
    }
  }
  func outline(_ activity: AgentTreeActivity) -> PlatformColor {
    activity == .needsYou || activity == .failed
      ? tint(activity) : (activity == .working ? running : border)
  }
  func identityImage(for node: AgentTreeNode) -> NativeImage? {
    node.knownHarness.map {
      AgentHarnessImageKey(identifier: $0.identifier, scheme: scheme, scale: scale).image()
    } ?? NativeImage.symbol(node.role.systemImage, pointSize: 14, tint: .secondaryLabel)
  }
  func tileImage(for activity: AgentTreeActivity) -> NativeImage? {
    NativeImage.symbol(activity.tileSymbol, pointSize: 10, weight: .bold, tint: tint(activity))
  }
}
private struct AgentTreeListModel {
  let state: AgentTreeState
  let collapsed: Set<String>
  let open: (@MainActor (String) -> Void)?
  let toggle: @MainActor (String) -> Void
}
private final class AgentTreeListView: NativeLayoutView {
  let list = NativeListView<Int, AgentTreeListRow.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 38, ios: 62)))
  private var rows = [AgentTreeListRow.ID: AgentTreeListRow]()
  private var displayed: AgentTreeListModel?
  private var style = AgentTreeCellStyle(environment: .init())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.tableView.configureAccessibility(label: "Agents")
    list.reuseID = { if case .agent = $0 { "agent" } else { "notice" } }
    list.onActivate = { [weak self] id, _ in
      if case .agent(let sessionID) = id { self?.open(sessionID) }
    }
    configurePlatformList()
    list.makeRow = { [weak self] key in
      guard key == "agent" else { return AgentTreeNoticeRowView() }
      let cell = AgentTreeRowView()
      cell.open = { [weak self] in self?.open($0) }
      cell.toggle = { [weak self] in self?.displayed?.toggle($0) }
      return cell
    }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = rows[id] else { return }
      if case .agent(let node) = row, let displayed, let cell = view as? AgentTreeRowView {
        cell.show(
          node, current: displayed.state.currentID == node.id,
          collapsed: displayed.collapsed.contains(node.id), canOpen: displayed.open != nil,
          style: style, width: state.width)
      } else if let cell = view as? AgentTreeNoticeRowView, let message = row.message {
        let isError = row != .hint
        cell.show(
          message, isError: isError, color: isError ? style.failure : .secondaryLabel,
          width: state.width)
      }
    }
    list.onWidthChanged = { ($0 as? InspectorAutoRow)?.measure(width: $1) }
  }
  func update(_ next: AgentTreeListModel, style nextStyle: AgentTreeCellStyle) {
    let (previous, styleChanged) = (displayed, style != nextStyle)
    (displayed, style) = (next, nextStyle)
    let projected =
      previous == nil || previous?.state.nodes != next.state.nodes
      || previous?.collapsed != next.collapsed
      || previous?.state.errorMessage != next.state.errorMessage
    guard
      projected || styleChanged || previous?.state.currentID != next.state.currentID
        || (previous?.open != nil) != (next.open != nil)
    else { return }
    if projected {
      let visible = next.state.listRows(collapsed: next.collapsed)
      rows = visible.keyed(by: \.id)
      list.apply(rows: visible.map(\.id))
    } else {
      list.reconfigureVisible()
    }
  }
  private func open(_ id: String) {
    if let displayed, displayed.state.currentID != id { displayed.open?(id) }
  }
  #if os(macOS)
    private func configurePlatformList() {
      list.selectionMode = .single(allowsEmpty: true)
      (list.activatesOnReturn, list.activatesOnSpace) = (true, true)
      list.canSelect = { if case .agent = $0 { true } else { false } }
    }
  #else
    private func configurePlatformList() {
      (list.selectionMode, list.activationPolicy) = (.none, .singleClick)
      list.canSelect = { [weak self] id in
        guard case .agent(let sessionID) = id, let displayed = self?.displayed else { return false }
        return sessionID != displayed.state.currentID && displayed.open != nil
      }
    }
  #endif
}
private final class AgentGraphView: NativeLayoutView {
  private static let zoomSide: CGFloat = platformValue(mac: 28, ios: 44)
  private let zoomHost = AgentGraphScrollHost()
  private let zoomSurface = NativeBlurSurface(style: .popover, cornerRadius: Theme.Radius.small)
  private let zoomStack = NativeStack()
  private var (zoomButtons, zoom, context): ([ContentAction], CGFloat, NativeViewContext)
  init(in context: NativeViewContext) {
    (zoomButtons, zoom, self.context) = ([], 1, context)
    super.init(frame: .zero)
    zoomSurface.content = zoomStack
    addSubviews([zoomHost, zoomSurface])
    configureSemanticGroup()
    configureAccessibility(label: "Agents graph")
    let zooms: [(String, String, @Sendable (CGFloat) -> CGFloat)] = [
      ("Zoom in", "plus.magnifyingglass", AgentGraphGeometry.Zoom.larger),
      ("Zoom out", "minus.magnifyingglass", AgentGraphGeometry.Zoom.smaller),
      ("Actual size", "1.magnifyingglass", { _ in 1 }),
    ]
    for (title, symbol, adjust) in zooms {
      let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context) {
        [weak self] in
        guard let self else { return }
        zoom = adjust(zoomHost.currentZoom)
        zoomHost.setZoom(zoom)
      }
      button.setButtonTint(.secondaryLabel)
      zoomButtons.append(button)
      zoomStack.append(button, fixed: Self.zoomSide)
    }
  }
  func show(
    state: AgentTreeState, open: (@MainActor (String) -> Void)?, in context: NativeViewContext
  ) {
    self.context = context
    for button in zoomButtons { button.isEnabled = context.isEnabled }
    zoomHost.show(state, zoom: zoom, open: open, environment: context)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    zoomHost.place(in: rect)
    let (inset, safe, height) = (Space.small, safeContentRect(in: rect), Self.zoomSide * 3)
    let left = platformValue(mac: context.isRightToLeft, ios: isLayoutRightToLeft)
    zoomSurface.place(
      x: left ? safe.minX + inset : safe.maxX - Self.zoomSide - inset,
      y: safe.maxY - height - inset, width: Self.zoomSide, height: height)
  }
}
#if os(macOS)
  private final class AgentGraphScrollHost: NSScrollView {
    let canvas = AgentGraphCanvasView()
    var currentZoom: CGFloat { canvas.zoom }
    init() {
      super.init(frame: .zero)
      (drawsBackground, hasHorizontalScroller, hasVerticalScroller) = (false, true, true)
      (autohidesScrollers, documentView) = (true, canvas)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      let topologyChanged = canvas.show(state, open: open, environment: environment)
      if zoom != canvas.zoom || topologyChanged { setZoom(zoom) }
      canvas.updateVisibleActivity(in: documentVisibleRect)
    }
    func setZoom(_ zoom: CGFloat) {
      canvas.zoom = zoom
      let size = canvas.geometry.size
      canvas.setFrameSize(NSSize(width: size.width * zoom, height: size.height * zoom))
      canvas.setBoundsSize(size)
      canvas.updateVisibleActivity(in: documentVisibleRect)
    }
    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      canvas.updateVisibleActivity(in: documentVisibleRect)
    }
  }
#else
  private final class AgentGraphScrollHost: NativeLayoutView, UIScrollViewDelegate {
    let (scroll, canvas) = (UIScrollView(), AgentGraphCanvasView())
    var currentZoom: CGFloat { scroll.zoomScale }
    override init(frame: CGRect) {
      super.init(frame: frame)
      (scroll.delegate, scroll.contentInsetAdjustmentBehavior) = (self, .never)
      scroll.minimumZoomScale = AgentGraphGeometry.Zoom.minimum
      scroll.maximumZoomScale = AgentGraphGeometry.Zoom.maximum
      scroll.addSubview(canvas)
      addSubview(scroll)
      canvas.revealCard = { [weak self] card in
        if let self {
          scroll.scrollRectToVisible(card.convert(card.bounds, to: scroll), animated: false)
        }
      }
    }
    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      canvas.zoom = scroll.zoomScale
      _ = canvas.show(state, open: open, environment: environment)
      syncCanvasSize()
    }
    func setZoom(_ zoom: CGFloat) {
      scroll.setZoomScale(zoom, animated: false)
      syncCanvasSize()
    }
    override func arrange(in rect: CGRect) {
      scroll.place(in: rect)
      updateVisible()
    }
    private func syncCanvasSize() {
      let base = canvas.geometry.size
      canvas.bounds.size = base
      let scaled = CGSize(
        width: base.width * scroll.zoomScale, height: base.height * scroll.zoomScale)
      canvas.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
      scroll.contentSize = scaled
      updateVisible()
    }
    private func updateVisible() {
      let viewport = scroll.convert(scroll.bounds, to: canvas).intersection(canvas.bounds)
      if !viewport.isNull { canvas.updateVisibleActivity(in: viewport) }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { updateVisible() }
  }
#endif
private final class AgentGraphCanvasView: NativeLayoutView {
  private var nodes = [AgentTreeNode]()
  private var (cards, animating) = ([String: AgentGraphButton](), [AgentGraphButton]())
  private(set) var geometry = AgentGraphGeometry([])
  var zoom: CGFloat = 0
  private var (currentID, style): (String?, AgentTreeCellStyle?) = (nil, nil)
  private var open: (@MainActor (String) -> Void)?
  var revealCard: ((AgentGraphButton) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    makeTransparentDrawing()
  }
  @discardableResult func show(
    _ state: AgentTreeState, open: (@MainActor (String) -> Void)?, environment: NativeViewContext
  ) -> Bool {
    let nextStyle = AgentTreeCellStyle(environment: environment)
    let (canOpen, changed) = (self.open != nil, nodes != state.nodes)
    self.open = open
    let topologyChanged = changed && !AgentGraphGeometry.sameTopology(nodes, state.nodes)
    if topologyChanged { placeCards(state.nodes) }
    guard changed || currentID != state.currentID || style != nextStyle || canOpen != (open != nil)
    else { return topologyChanged }
    let redrawEdges =
      topologyChanged
      || !nodes.elementsEqual(state.nodes) {
        ($0.activity == .working) == ($1.activity == .working)
      }
    (nodes, currentID, style) = (state.nodes, state.currentID, nextStyle)
    animating.removeAll(keepingCapacity: true)
    for node in state.nodes {
      guard let button = cards[node.id] else { continue }
      button.show(node, current: node.id == state.currentID, canOpen: open != nil, style: nextStyle)
      if button.showsActivity { animating.append(button) }
    }
    if redrawEdges { setNeedsRedraw() }
    return topologyChanged
  }
  private func placeCards(_ nodes: [AgentTreeNode]) {
    geometry = AgentGraphGeometry(nodes)
    for (id, button) in cards where geometry.frames[id] == nil {
      button.removeFromSuperview()
      cards.removeValue(forKey: id)
    }
    for node in nodes {
      guard let frame = geometry.frames[node.id] else { continue }
      let button = cards[node.id] ?? makeCard(for: node.id)
      button.place(in: frame)
    }
  }
  private func makeCard(for id: String) -> AgentGraphButton {
    let created = AgentGraphButton()
    cards[id] = created
    created.onActivate = { [weak self] target in if let self, target != currentID { open?(target) }
    }
    created.reveal = { [weak self, weak created] in if let created { self?.revealCard?(created) } }
    addSubview(created)
    return created
  }
  func updateVisibleActivity(in visible: CGRect) {
    for button in animating { button.setSpinning(visible.intersects(button.frame)) }
  }
  override func arrange(in rect: CGRect) {}
  override func draw(_ dirtyRect: CGRect) {
    guard let context = currentGraphicsContext else { return }
    geometry.drawEdges(
      in: context, dirtyRect: dirtyRect, nodes: nodes, color: NativeColor.secondaryLabel.cgColor)
  }
}
final class AgentGraphButton: ContentButton {
  private(set) var node: AgentTreeNode?
  private var (current, style): (Bool, AgentTreeCellStyle?) = (false, nil)
  private let (identityIcon, tileIcon) = (NativeIcon(), NativeIcon())
  private let tileBox = NativeLayoutView()
  private let nameLabel = NativeLabel(lines: 1)
  private let costLabel = NativeLabel(secondary: true, lines: 1)
  private let previewLabel = NativeLabel(secondary: true, lines: 1)
  private let statusLabel = NativeLabel(secondary: true, lines: 1)
  private let content = vCol(1, insets: .init(horizontal: Space.small, vertical: 0))
  private var spinner: NativeSpinner?
  var onActivate: ((String) -> Void)?
  var reveal: (() -> Void)?
  var showsActivity: Bool { node?.activity == .working || node?.activity == .launching }
  init() {
    super.init(frame: .zero)
    configurePlainPress(target: self, action: #selector(activate), transparent: true)
    configureAccessibility(role: .button, isElement: true)
    nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
    costLabel.font = .monospacedDigit(size: 10)
    (previewLabel.font, statusLabel.font) = (.systemFont(ofSize: 10), .systemFont(ofSize: 10))
    tileBox.addSubview(tileIcon)
    let top = hRow(Space.extraSmall, alignment: .center)
    top.append(SizedContent(identityIcon, width: 16, height: 16))
    top.append(nameLabel, share: 1)
    top.append(costLabel)
    top.append(SizedContent(tileBox, width: 18, height: 18))
    content.appendSpace()
    for row: NativeView in [top, previewLabel, statusLabel] { content.append(row) }
    content.appendSpace()
    content.setInteractionEnabled(false)
    content.hideFromAccessibility()
    addSubview(content)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func show(_ node: AgentTreeNode, current: Bool, canOpen: Bool, style: AgentTreeCellStyle) {
    guard
      self.node != node || self.current != current || isEnabled != canOpen || self.style != style
    else { return }
    if self.node?.role != node.role || self.node?.harness != node.harness || self.style != style {
      identityIcon.image = style.identityImage(for: node)
    }
    if self.node?.activity != node.activity || self.style != style {
      tileIcon.image = style.tileImage(for: node.activity)
    }
    (self.node, self.current, self.style, isEnabled) = (node, current, style, canOpen)
    (nameLabel.value, costLabel.value, costLabel.isHidden) = (
      node.name, node.costLabel ?? "", node.costLabel == nil
    )
    (previewLabel.value, previewLabel.isHidden) = (node.preview ?? "", node.preview == nil)
    (statusLabel.value, statusLabel.isHidden) = (node.statusLabel, node.isSettled)
    tileIcon.isHidden = showsActivity
    tileBox.setSurface(
      background: style.tint(node.activity).withAlphaComponent(0.15), cornerRadius: 5)
    content.setOpacity(isEnabled ? 1 : 0.5)
    setToolTip("\(node.name): \(node.statusHelp)")
    configureAccessibility(
      id: "agent-graph.\(node.id)", label: node.accessibilityLabel,
      value: node.rowAccessibilityValue, help: node.statusHelp, selected: current)
    if !showsActivity { setSpinning(false) }
    updateSurface()
    requestLayout()
  }
  func setSpinning(_ active: Bool) {
    if active {
      let view = tileBox.ensure(&spinner) {
        let spin = NativeSpinner(size: .mini, spinning: true)
        spin.configureAccessibility(isElement: false)
        spin.setInteractionEnabled(false)
        return spin
      }
      view.place(x: 2, y: 2, width: 14, height: 14)
    } else if let spinner {
      spinner.isSpinning = false
      spinner.removeFromSuperview()
      self.spinner = nil
    }
  }
  private func updateSurface() {
    guard let node, let style else { return }
    setSurface(
      background: isHighlighted ? .surfaceFill : .windowBackground,
      border: style.outline(node.activity), borderWidth: current ? 2 : 1,
      cornerRadius: Theme.Radius.small)
  }
  private func layoutCard() {
    content.place(in: bounds)
    tileIcon.place(x: 4, y: 4, width: 10, height: 10)
    spinner?.place(x: 2, y: 2, width: 14, height: 14)
  }
  @objc private func activate() { if !current, let id = node?.id { onActivate?(id) } }
  #if os(macOS)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func highlight(_ flag: Bool) {
      super.highlight(flag)
      updateSurface()
    }
    override func layout() {
      super.layout()
      layoutCard()
    }
    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      scrollToVisible(bounds)
      return true
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }
  #else
    override var isHighlighted: Bool { didSet { updateSurface() } }
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutCard()
    }
    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      reveal?()
    }
  #endif
}
private final class AgentTreeRowView: InspectorAutoRow {
  private let (highlight, fold) = (NativeView(), ContentButton(frame: .zero))
  private let (button, statusTile) = (InteractiveRowButton(frame: .zero), NativeView())
  private let (statusIcon, identity) = (NativeIcon(), NativeIcon())
  private let (title, preview) = (NativeLabel(lines: 1), NativeLabel(secondary: true, lines: 1))
  private let model = NativeLabel(secondary: true, lines: 1)
  private let cost = NativeLabel(secondary: true, lines: 1)
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  var open: ((String) -> Void)?
  var toggle: ((String) -> Void)?
  override var defaultRowHeight: CGFloat { platformValue(mac: 30, ios: 44) }
  private struct Presentation: Equatable {
    let node: AgentTreeNode
    let (current, collapsed, canOpen): (Bool, Bool, Bool)
    let style: AgentTreeCellStyle
  }
  private var displayed: Presentation?
  override init(frame: CGRect) {
    super.init(frame: frame)
    highlight.setInteractionEnabled(false)
    fold.configurePlainPress(target: self, action: #selector(toggleChildren))
    fold.setImageOnly()
    fold.setButtonTint(.secondaryLabel)
    button.onPress = { [weak self] in
      if let displayed = self?.displayed, !displayed.current { self?.open?(displayed.node.id) }
    }
    addSubviews([highlight, fold, button])
    statusTile.addPassive([statusIcon], interactive: false)
    button.addPassive(
      [identity, statusTile, title, preview, model, cost, spinner], interactive: false)
    preview.font = .systemFont(ofSize: 11)
    (model.font, cost.font) = (.monospaced(size: 10), .monospacedDigit(size: 10))
  }
  func show(
    _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool, style: AgentTreeCellStyle,
    width: CGFloat = 0
  ) {
    let next = Presentation(
      node: node, current: current, collapsed: collapsed, canOpen: canOpen, style: style)
    guard displayed != next else {
      if width > 1 { measure(width: width) }
      return
    }
    displayed = next
    let nameSize: CGFloat = platformValue(
      mac: NativeFont.preferredFont(forTextStyle: .body).pointSize, ios: 15)
    title.value = node.name
    title.font = .systemFont(ofSize: nameSize, weight: node.depth == 0 ? .semibold : .regular)
    (preview.value, preview.isHidden) = (node.preview ?? "", node.preview == nil)
    (model.value, cost.value) = (node.routedModel ?? "", node.costLabel ?? "")
    model.setToolTip(node.routedModelHelp)
    cost.setToolTip(node.costHelp)
    identity.image = style.identityImage(for: node)
    identity.setIconTint(node.knownHarness == nil ? .secondaryLabel : nil)
    statusTile.isHidden = node.depth == 0
    statusTile.setSurface(
      background: style.tint(node.activity).withAlphaComponent(0.15), cornerRadius: 6)
    let spins = node.showsActivitySpinner
    statusIcon.isHidden = spins
    if !spins { statusIcon.image = style.tileImage(for: node.activity) }
    statusTile.setToolTip(node.statusHelp)
    spinner.isHidden = !spins
    (spinner.isSpinning, fold.isHidden) = (spins, !(node.depth > 0 && node.childCount > 0))
    fold.setButtonImage(
      NativeImage.symbol(
        collapsed ? "chevron.right" : "chevron.down", pointSize: 9, weight: .semibold,
        tint: .secondaryLabel))
    fold.configureAccessibility(
      id: "agents.fold-\(node.id)", label: collapsed ? "Expand sub-agents" : "Collapse sub-agents")
    button.isEnabled = canOpen
    button.configureAccessibility(
      id: node.depth == 0 ? "agents.main" : "agents.child-\(node.id)",
      label: node.accessibilityLabel, value: node.rowAccessibilityValue, selected: current)
    button.setToolTip(
      [
        current ? "This chat" : "Open \(node.name)", node.statusHelp, node.routedModelHelp,
        node.accessibleCost,
      ].compactMap(\.self).joined(separator: "\n"))
    highlight.isHidden = !current
    if current { highlight.setSurface(background: .quaternaryFill, cornerRadius: 5) }
    setOpacity(node.isSettled && !current ? 0.6 : 1)
    refreshRow(width: width)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    displayed?.node.preview != nil
      ? platformValue(mac: 46, ios: 56) : platformValue(mac: 30, ios: 44)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let rowH = rowHeight(for: rect.width)
    guard let displayed else { return rowH }
    highlight.place(in: rect.insetBy(dx: 2, dy: 1))
    let (node, root) = (displayed.node, displayed.node.depth == 0)
    let foldW = platformValue(mac: CGFloat(14), ios: 32)
    let foldGap = platformValue(mac: CGFloat(18), ios: 34)
    let indent = min(rect.width / 2, 8 + CGFloat(max(0, node.depth - 1)) * Space.large)
    let start = indent + (root ? 0 : foldGap)
    fold.place(x: indent, y: floor((rect.height - 22) / 2), width: foldW, height: 22)
    button.place(x: start, y: 0, width: max(0, rect.width - start - 6), height: rect.height)
    let (nameStart, width) = (CGFloat(root ? 20 : 48), button.bounds.width)
    let top = !preview.isHidden ? 5 : max(0, floor((rect.height - 20) / 2))
    statusTile.place(x: 0, y: top, width: 22, height: 22)
    statusIcon.place(x: 4, y: 4, width: 14, height: 14)
    identity.place(x: nameStart - 20, y: top + 2, width: 16, height: 16)
    let costX = width - (node.costLabel == nil ? 0 : min(cost.lineWidth, width * 0.25))
    cost.place(x: costX, y: top + 2, width: width - costX, height: 16)
    let modelEnd = max(0, costX - (node.costLabel == nil ? 0 : 4))
    let modelW = node.routedModel == nil ? 0 : min(model.lineWidth, width * 0.36)
    let modelX = max(0, modelEnd - modelW)
    model.place(x: modelX, y: top + 2, width: modelW, height: 16)
    let titleW = max(0, modelX - nameStart - (modelW == 0 ? 0 : 4))
    title.place(
      x: nameStart, y: top, width: max(0, titleW - (root && !spinner.isHidden ? 16 : 0)), height: 20
    )
    spinner.place(
      x: root ? nameStart + min(title.frame.width, title.lineWidth) + 2 : 5, y: top + 5, width: 12,
      height: 12)
    let previewX: CGFloat = root ? 0 : 28
    preview.place(x: previewX, y: top + 20, width: max(0, width - previewX), height: 16)
    return rowH
  }
  @objc private func toggleChildren() { if let displayed { toggle?(displayed.node.id) } }
}
private final class AgentTreeNoticeRowView: InspectorStackRow {
  private let icon: NativeIcon
  private let label: NativeLabel
  init() {
    let icon = NativeIcon(symbol: "exclamationmark.triangle", pointSize: 13)
    let label = NativeLabel()
    (self.icon, self.label) = (icon, label)
    let row = hRow(6, insets: .init(horizontal: 10, vertical: 6), alignment: .center, [])
    row.append(SizedContent(icon, width: 14, height: 14))
    row.append(label, share: 1)
    super.init(row)
    label.font = .preferredFont(forTextStyle: .caption1)
  }
  func show(_ message: String, isError: Bool, color: NativeColor, width: CGFloat = 0) {
    stack.subviews.first?.isHidden = !isError
    if isError { icon.show(symbol: "exclamationmark.triangle", pointSize: 13, tintColor: color) }
    (label.value, label.textColor) = (message, color)
    refreshRow(width: width)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat { max(28, super.rowHeight(for: width)) }
}
