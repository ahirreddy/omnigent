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
  private var source: AgentTreePanel
  private var context: NativeViewContext
  private var collapsed: Set<String> = []
  private var showsGraph = false
  private let refresh: ContentAction
  private let pane = NativeSlot()
  private let picker = NativeSegments(label: "View", id: "agents.view-mode")
  init(_ source: AgentTreePanel, in context: NativeViewContext) {
    (self.source, self.context) = (source, context)
    refresh = ContentAction(
      "Refresh agents", symbol: "arrow.clockwise", iconOnly: true, in: context
    ) {}
    super.init(frame: .zero)
    configurePicker()
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium))
    header.appendSpace()
    header.append(refresh)
    header.append(picker)
    let stack = NativeStack(views: [header, contentDivider()])
    stack.append(pane, share: 1)
    addSubview(stack)
    show(source, in: context)
  }
  private func configurePicker() {
    let modes = [
      ("list.bullet", "List view"), ("point.3.connected.trianglepath.dotted", "Graph view"),
    ]
    picker.show(["", ""], selected: 0)
    for (index, mode) in modes.enumerated() {
      #if os(macOS)
        picker.setImage(
          NSImage(systemSymbolName: mode.0, accessibilityDescription: mode.1), forSegment: index)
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
  }
  func show(_ next: AgentTreePanel, in context: NativeViewContext) {
    (source, self.context) = (next, context)
    refresh.isHidden = source.actions.refresh == nil
    (refresh.isEnabled, picker.isEnabled) = (context.isEnabled, context.isEnabled)
    refresh.invoke = { [weak self] in self?.source.actions.refresh?() }
    refresh.explain("Refresh")
    updatePane()
    invalidateMeasurement()
  }
  private func updatePane() {
    picker.explain(showsGraph ? "Graph view" : "List view")
    let state = source.state
    if state.nodes.isEmpty {
      pane.content =
        state.errorMessage.map {
          inspectorCentered(
            contentLabel(
              "Couldn't load the agents: \($0)", font: context.font(.caption1),
              color: Theme.failure.resolve(in: context)))
        } ?? inspectorCentered(inspectorSpinner())
    } else if showsGraph {
      let open = source.actions.open
      pane.reuse(
        { AgentGraphView(state: state, open: open, in: self.context) },
        { $0.show(state: state, open: open, in: self.context) })
    } else {
      let model = AgentTreeListModel(state: state, collapsed: collapsed, open: source.actions.open)
      { [weak self] id in
        guard let self else { return }
        if !self.collapsed.insert(id).inserted { self.collapsed.remove(id) }
        self.updatePane()
      }
      let style = AgentTreeCellStyle(environment: context)
      pane.reuse({ AgentTreeListView() }, { $0.update(model, style: style) })
    }
  }
}
extension AgentTreeActivity {
  var tileSymbol: String {
    switch self {
    case .needsYou: "questionmark"
    case .failed: "exclamationmark"
    case .disconnected: "bolt.horizontal"
    case .done: "checkmark"
    case .idle: "pause.fill"
    case .launching, .working, .other: "ellipsis"
    }
  }
  var tileTint: ThemeColor {
    switch self {
    case .needsYou: Theme.attention
    case .failed: Theme.failure
    case .done: Theme.success
    case .launching, .working, .disconnected, .idle, .other: ThemeColor.secondary
    }
  }
}
struct ChangedFilesFallback {
  let state: ConversationViewState
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NativeSlot()
    update(pane, in: context)
    return pane
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let pane = view as? NativeSlot else { return }
    let files = state.sections.filter { $0.id.hasPrefix("files-") }.flatMap(
      SectionReading.changedFiles)
    if files.isEmpty {
      pane.content = inspectorEmpty("No changes", symbol: "plus.forwardslash.minus", in: context)
      return
    }
    pane.reuse({ SessionChangedFilesView(scrolls: true) }, { $0.show(files) })
  }
}
struct AgentsPanel {
  let state: ConversationViewState
  let open: (@MainActor (String) -> Void)?
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = AgentRows(frame: .zero)
    content.show(self, in: context)
    return NativeScrollPane(content: content)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? NativeScrollPane)?.content as? AgentRows)?.show(self, in: context)
  }
}
private final class AgentRows: NativeSlot {
  private let rows = NativeStack(insets: .init(Theme.Spacing.medium))
  private var hadParent = false
  private var (links, targets): ([PressableContent], [String]) = ([], [])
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
      var views: [NativeView] = parent == nil ? [NativeSlot().named("agents.main")] : []
      views += links
      if children.isEmpty { views.append(NativeSlot()) }
      rows.setViews(views)
      content = rows
    }
    let canOpen = open != nil && context.isEnabled
    if parent != nil, let first = links.first {
      first.content = mainRow("Parent session", symbol: "arrow.turn.left.up", in: context)
      first.button.configureAccessibility(id: "agents.parent", label: "Parent session")
      first.button.isEnabled = canOpen
    } else {
      (rows.subviews.first as? NativeSlot)?.content =
        mainRow(state.agentInfo?.name ?? "main", symbol: "cpu", in: context)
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
      spacing: Theme.Spacing.small, insets: .init(horizontal: 0, vertical: Theme.Spacing.small),
      alignment: .center)
  }
  private func agentRow(_ child: SubagentChild, in context: NativeViewContext) -> NativeView {
    let tint = child.status.tileTint.resolve(in: context)
    let icon: NativeView =
      child.status == .working || child.status == .launching
      ? inspectorSpinner(compact: true)
      : contentIcon(child.status.tileSymbol, size: 14, color: tint)
    let tile = NativeStack(insets: .init(4), views: [icon])
    tile.setSurface(background: tint.withAlphaComponent(0.15), cornerRadius: 6)
    tile.hideFromAccessibility()
    let tileBox = SizedContent(tile, width: 22, height: 22)
    tileBox.explain(child.statusLabel)
    let heading = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    heading.append(contentLabel(child.title, font: context.font(.body), lines: 1), share: 1)
    if let agent = child.agent {
      heading.append(
        contentLabel(agent, font: context.font(.caption1), color: .secondaryText, lines: 1),
        share: 1)
    }
    let text = NativeStack(spacing: Theme.Spacing.tiny, views: [heading])
    if let line = child.error ?? child.activity ?? child.goal {
      let color: NativeColor =
        child.error == nil ? .secondaryText : Theme.failure.resolve(in: context)
      text.append(contentLabel(line, font: context.font(.caption1), color: color, lines: 2))
    }
    let row = NativeStack.iconRow(
      tileBox, text, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small))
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
    var rows = visible(collapsed: collapsed).compactMap { node -> AgentTreeListRow? in
      ids.insert(node.id).inserted ? .agent(node) : nil
    }
    if let errorMessage { rows.insert(.error(errorMessage), at: 0) }
    if nodes.count == 1 { rows.append(.hint) }
    return rows
  }
}
extension AgentTreeNode {
  fileprivate var canFold: Bool { depth > 0 && childCount > 0 }
  fileprivate var rowIdentifier: String { depth == 0 ? "agents.main" : "agents.child-\(id)" }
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
  fileprivate func foldLabel(collapsed: Bool) -> String {
    collapsed ? "Expand sub-agents" : "Collapse sub-agents"
  }
}
struct AgentTreeCellStyle: Equatable {
  let scheme: InterfaceScheme
  let scale: CGFloat
  let failure: NativeColor
  let attention: NativeColor
  let success: NativeColor
  let running: NativeColor
  let border: NativeColor
  init(environment: NativeViewContext) {
    (scheme, scale) = (environment.colorScheme, environment.displayScale)
    failure = Theme.failure.resolve(in: environment)
    attention = Theme.attention.resolve(in: environment)
    success = Theme.success.resolve(in: environment)
    running = Theme.running.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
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
    switch activity {
    case .needsYou, .failed: tint(activity)
    case .working: running
    default: border
    }
  }
  func identityImage(for node: AgentTreeNode) -> NativeImage? {
    if let harness = node.knownHarness {
      return AgentHarnessImageKey(identifier: harness.identifier, scheme: scheme, scale: scale)
        .image()
    }
    return NativeImage.symbol(node.role.systemImage, pointSize: 14, tint: .secondaryLabel)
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
  private var rows: [AgentTreeListRow.ID: AgentTreeListRow] = [:]
  private var displayed: AgentTreeListModel?
  private var style = AgentTreeCellStyle(environment: NativeViewContext())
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
      cell.open = { [weak self] id in self?.open(id) }
      cell.toggle = { [weak self] id in self?.displayed?.toggle(id) }
      return cell
    }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = self.rows[id] else { return }
      if case .agent(let node) = row, let displayed = self.displayed,
        let cell = view as? AgentTreeRowView
      {
        cell.show(
          node, current: displayed.state.currentID == node.id,
          collapsed: displayed.collapsed.contains(node.id), canOpen: displayed.open != nil,
          style: self.style, width: state.width)
      } else if let cell = view as? AgentTreeNoticeRowView, let message = row.message {
        let isError = row != .hint
        cell.show(
          message, isError: isError, color: isError ? self.style.failure : .secondaryLabel,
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
      rows = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
      list.apply(rows: visible.map(\.id))
    } else {
      list.reconfigureVisible()
    }
  }
  private func open(_ id: String) {
    guard let displayed, displayed.state.currentID != id else { return }
    displayed.open?(id)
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
  private var (zoomButtons, zoom): ([ContentAction], CGFloat) = ([], 1)
  private var context: NativeViewContext
  init(state: AgentTreeState, open: (@MainActor (String) -> Void)?, in context: NativeViewContext) {
    self.context = context
    super.init(frame: .zero)
    zoomSurface.content = zoomStack
    addSubviews([zoomHost, zoomSurface])
    configureSemanticGroup()
    configureAccessibility(label: "Agents graph")
    addZoom("Zoom in", "plus.magnifyingglass", AgentGraphGeometry.Zoom.larger)
    addZoom("Zoom out", "minus.magnifyingglass", AgentGraphGeometry.Zoom.smaller)
    addZoom("Actual size", "1.magnifyingglass") { _ in 1 }
    show(state: state, open: open, in: context)
  }
  private func addZoom(
    _ title: String, _ symbol: String, _ adjust: @escaping (CGFloat) -> CGFloat
  ) {
    let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context) { [weak self] in
      guard let self else { return }
      self.zoom = adjust(self.zoomHost.currentZoom)
      self.zoomHost.setZoom(self.zoom)
    }
    button.setButtonTint(.secondaryLabel)
    zoomButtons.append(button)
    zoomStack.append(button, fixed: Self.zoomSide)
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
    let (inset, safe, height) = (Theme.Spacing.small, safeContentRect(in: rect), Self.zoomSide * 3)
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
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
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
    let scroll = UIScrollView()
    let canvas = AgentGraphCanvasView()
    var currentZoom: CGFloat { scroll.zoomScale }
    override init(frame: CGRect) {
      super.init(frame: frame)
      scroll.delegate = self
      scroll.minimumZoomScale = AgentGraphGeometry.Zoom.minimum
      scroll.maximumZoomScale = AgentGraphGeometry.Zoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(canvas)
      addSubview(scroll)
      canvas.revealCard = { [weak self] card in
        guard let self else { return }
        scroll.scrollRectToVisible(card.convert(card.bounds, to: scroll), animated: false)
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
  private var nodes: [AgentTreeNode] = []
  private var cards: [String: AgentGraphButton] = [:]
  private var animating: [AgentGraphButton] = []
  private(set) var geometry = AgentGraphGeometry([])
  var zoom: CGFloat = 0
  private var (currentID, style): (String?, AgentTreeCellStyle?) = (nil, nil)
  private var open: (@MainActor (String) -> Void)?
  var revealCard: ((AgentGraphButton) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    makeTransparentDrawing()
  }
  @discardableResult
  func show(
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
      let button = cards[node.id] ?? AgentGraphButton()
      if cards[node.id] == nil {
        cards[node.id] = button
        button.onActivate = { [weak self] id in
          guard let self, id != self.currentID else { return }
          self.open?(id)
        }
        button.reveal = { [weak self, weak button] in
          if let button { self?.revealCard?(button) }
        }
        addSubview(button)
      }
      button.place(in: frame)
    }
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
  private var current = false
  private var style: AgentTreeCellStyle?
  private var (identity, tile): (NativeImage?, NativeImage?) = (nil, nil)
  private var spinner: NativeSpinner?
  var onActivate: ((String) -> Void)?
  var reveal: (() -> Void)?
  private static var captionFont: NativeFont { .systemFont(ofSize: 10) }
  private static var nameFont: NativeFont { .systemFont(ofSize: 13, weight: .medium) }
  private static var costFont: NativeFont { .monospacedDigit(size: 10) }
  private static let textStyle: NSParagraphStyle = {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    return paragraph
  }()
  var showsActivity: Bool { node?.activity == .working || node?.activity == .launching }
  init() {
    super.init(frame: .zero)
    configurePlainPress(target: self, action: #selector(activate), transparent: true)
    configureAccessibility(role: .button, isElement: true)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ node: AgentTreeNode, current: Bool, canOpen: Bool, style: AgentTreeCellStyle) {
    guard
      self.node != node || self.current != current || isEnabled != canOpen || self.style != style
    else { return }
    if self.node?.role != node.role || self.node?.harness != node.harness || self.style != style {
      identity = style.identityImage(for: node)
    }
    if self.node?.activity != node.activity || self.style != style {
      tile = style.tileImage(for: node.activity)
    }
    (self.node, self.current, self.style, isEnabled) = (node, current, style, canOpen)
    setToolTip("\(node.name): \(node.statusHelp)")
    configureAccessibility(
      id: "agent-graph.\(node.id)", label: node.accessibilityLabel,
      value: node.rowAccessibilityValue, help: node.statusHelp, selected: current)
    if !showsActivity { setSpinning(false) }
    setNeedsRedraw()
  }
  private func directed(_ rect: CGRect) -> CGRect {
    directedFrame(rect, in: bounds.width, rtl: isLayoutRightToLeft)
  }
  private var tileFrame: CGRect {
    CGRect(x: bounds.maxX - Theme.Spacing.small - 18, y: titleY, width: 18, height: 18)
  }
  private var titleY: CGFloat {
    let lines = (node?.preview == nil ? 0 : 1) + (node?.isSettled == false ? 1 : 0)
    return ((bounds.height - 18 - CGFloat(lines) * 14) / 2).rounded(.down)
  }
  func setSpinning(_ active: Bool) {
    if active, spinner == nil {
      let view = NativeSpinner(size: .mini, spinning: true)
      view.configureAccessibility(isElement: false)
      view.setInteractionEnabled(false)
      addSubview(view)
      spinner = view
    } else if !active, let spinner {
      spinner.isSpinning = false
      spinner.removeFromSuperview()
      self.spinner = nil
    }
    spinner?.place(in: directed(tileFrame).insetBy(dx: 2, dy: 2))
  }
  @objc private func activate() { if !current, let id = node?.id { onActivate?(id) } }
  #if os(macOS)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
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
    private func drawImage(_ image: NativeImage?, in rect: CGRect) {
      image?.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5,
        respectFlipped: true, hints: nil)
    }
  #else
    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }
    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      reveal?()
    }
    private func drawImage(_ image: NativeImage?, in rect: CGRect) {
      image?.draw(in: rect, blendMode: .normal, alpha: isEnabled ? 1 : 0.5)
    }
  #endif
  override func draw(_ dirtyRect: CGRect) {
    guard let node, let style, let context = currentGraphicsContext else { return }
    let borderWidth: CGFloat = current ? 2 : 1
    let outline = unsafe CGPath(
      roundedRect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
      cornerWidth: Theme.Radius.small, cornerHeight: Theme.Radius.small, transform: nil)
    context.addPath(outline)
    context.setFillColor((isHighlighted ? NativeColor.surfaceFill : .windowBackground).cgColor)
    context.setStrokeColor(style.outline(node.activity).cgColor)
    context.setLineWidth(borderWidth)
    context.drawPath(using: .fillStroke)
    let tileRect = directed(tileFrame)
    context.fillRoundedRect(
      tileRect, radius: 5, color: style.tint(node.activity).withAlphaComponent(0.15).cgColor)
    if !showsActivity { drawImage(tile, in: tileRect.insetBy(dx: 4, dy: 4)) }
    drawImage(
      identity, in: directed(CGRect(x: Theme.Spacing.small, y: titleY + 1, width: 16, height: 16)))
    drawLabels(node)
  }
  private func drawLabels(_ node: AgentTreeNode) {
    let inset = Theme.Spacing.small
    let titleX = inset + 16 + Theme.Spacing.extraSmall
    var end = tileFrame.minX - Theme.Spacing.extraSmall
    if let cost = node.costLabel {
      let width = min(end - titleX, ceil(cost.size(withAttributes: [.font: Self.costFont]).width))
      drawText(
        cost, at: CGRect(x: end - width, y: titleY + 2, width: width, height: 16),
        font: Self.costFont)
      end -= width + Theme.Spacing.extraSmall
    }
    drawText(
      node.name, at: CGRect(x: titleX, y: titleY, width: max(0, end - titleX), height: 18),
      font: Self.nameFont, color: .primaryLabel)
    var line = CGRect(x: inset, y: titleY + 19, width: bounds.width - 2 * inset, height: 14)
    if let preview = node.preview {
      drawText(preview, at: line, font: Self.captionFont)
      line.origin.y += 14
    }
    if !node.isSettled { drawText(node.statusLabel, at: line, font: Self.captionFont) }
  }
  private func drawText(
    _ string: String, at frame: CGRect, font: NativeFont, color: NativeColor = .secondaryLabel
  ) {
    string.draw(
      in: directed(frame),
      withAttributes: [
        .font: font, .foregroundColor: isEnabled ? color : NativeColor.disabledLabel,
        .paragraphStyle: Self.textStyle,
      ])
  }
}
private final class AgentTreeRowView: InspectorAutoRow {
  private let highlight = NativeView(frame: .zero)
  private let fold = ContentButton(frame: .zero)
  private let button = InteractiveRowButton(frame: .zero)
  private let statusTile = NativeView(frame: .zero)
  private let (statusIcon, identity) = (NativeIcon(), NativeIcon())
  private let title = NativeLabel(lines: 1)
  private let preview = NativeLabel(secondary: true, lines: 1)
  private let model = NativeLabel(secondary: true, lines: 1)
  private let cost = NativeLabel(secondary: true, lines: 1)
  private let spinner = NativeSpinner(size: .mini, spinning: false)
  var open: ((String) -> Void)?
  var toggle: ((String) -> Void)?
  override var defaultRowHeight: CGFloat { platformValue(mac: 30, ios: 44) }
  private struct Presentation: Equatable {
    let node: AgentTreeNode
    let current: Bool
    let collapsed: Bool
    let canOpen: Bool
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
    statusTile.addSubview(statusIcon)
    let passive: [NativeView] = [
      identity, statusTile, statusIcon, spinner, title, preview, model, cost,
    ]
    for element in passive {
      element.configureAccessibility(isElement: false)
      element.setInteractionEnabled(false)
    }
    button.addSubviews([identity, statusTile, title, preview, model, cost, spinner])
    preview.font = .systemFont(ofSize: 11)
    (model.font, cost.font) = (.monospaced(size: 10), .monospacedDigit(size: 10))
  }
  func show(
    _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
    style: AgentTreeCellStyle, width: CGFloat = 0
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
    updateIcons(node, style: style)
    fold.isHidden = !node.canFold
    fold.setButtonImage(
      NativeImage.symbol(
        collapsed ? "chevron.right" : "chevron.down", pointSize: 9, weight: .semibold,
        tint: .secondaryLabel))
    fold.configureAccessibility(
      id: "agents.fold-\(node.id)", label: node.foldLabel(collapsed: collapsed))
    button.isEnabled = canOpen
    button.configureAccessibility(
      id: node.rowIdentifier, label: node.accessibilityLabel, value: node.rowAccessibilityValue,
      selected: current)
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
  private func updateIcons(_ node: AgentTreeNode, style: AgentTreeCellStyle) {
    identity.image = style.identityImage(for: node)
    identity.setIconTint(node.knownHarness == nil ? .secondaryLabel : nil)
    statusTile.isHidden = node.depth == 0
    statusTile.setSurface(
      background: style.tint(node.activity).withAlphaComponent(0.15), cornerRadius: 6)
    let spins = node.showsActivitySpinner
    statusIcon.isHidden = spins
    if !spins { statusIcon.image = style.tileImage(for: node.activity) }
    statusTile.setToolTip(node.statusHelp)
    (spinner.isHidden, spinner.isSpinning) = (!spins, spins)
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
    let foldWidth = platformValue(mac: CGFloat(14), ios: 32)
    let foldGap = platformValue(mac: CGFloat(18), ios: 34)
    let indent = min(rect.width / 2, 8 + CGFloat(max(0, node.depth - 1)) * Theme.Spacing.large)
    let start = indent + (root ? 0 : foldGap)
    fold.place(x: indent, y: floor((rect.height - 22) / 2), width: foldWidth, height: 22)
    button.place(x: start, y: 0, width: max(0, rect.width - start - 6), height: rect.height)
    let (nameStart, width) = (CGFloat(root ? 20 : 48), button.bounds.width)
    let top = !preview.isHidden ? 5 : max(0, floor((rect.height - 20) / 2))
    statusTile.place(x: 0, y: top, width: 22, height: 22)
    statusIcon.place(x: 4, y: 4, width: 14, height: 14)
    identity.place(x: nameStart - 20, y: top + 2, width: 16, height: 16)
    let costX = width - (node.costLabel == nil ? 0 : min(cost.lineWidth, width * 0.25))
    cost.place(x: costX, y: top + 2, width: width - costX, height: 16)
    let modelEnd = max(0, costX - (node.costLabel == nil ? 0 : 4))
    let modelWidth = node.routedModel == nil ? 0 : min(model.lineWidth, width * 0.36)
    let modelX = max(0, modelEnd - modelWidth)
    model.place(x: modelX, y: top + 2, width: modelWidth, height: 16)
    let titleWidth = max(0, modelX - nameStart - (modelWidth == 0 ? 0 : 4))
    let spinnerWidth: CGFloat = root && !spinner.isHidden ? 16 : 0
    title.place(x: nameStart, y: top, width: max(0, titleWidth - spinnerWidth), height: 20)
    let spinnerX = root ? nameStart + min(title.frame.width, title.lineWidth) + 2 : 5
    spinner.place(x: spinnerX, y: top + 5, width: 12, height: 12)
    let previewX: CGFloat = root ? 0 : 28
    preview.place(x: previewX, y: top + 20, width: max(0, width - previewX), height: 16)
    return rowH
  }
  @objc private func toggleChildren() { if let displayed { toggle?(displayed.node.id) } }
}
private final class AgentTreeNoticeRowView: InspectorAutoRow {
  private let icon = NativeIcon(symbol: "exclamationmark.triangle", pointSize: 13)
  let label = NativeLabel()
  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .preferredFont(forTextStyle: .caption1)
    addSubviews([icon, label])
  }
  func show(_ message: String, isError: Bool, color: NativeColor, width: CGFloat = 0) {
    icon.isHidden = !isError
    if isError { icon.show(symbol: "exclamationmark.triangle", pointSize: 13, tintColor: color) }
    (label.value, label.textColor) = (message, color)
    refreshRow(width: width)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    let leading: CGFloat = icon.isHidden ? 10 : 30
    return ceil(max(28, label.height(for: max(1, width - leading - 10)) + 12))
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let leading: CGFloat = icon.isHidden ? 10 : 30
    if !icon.isHidden { icon.place(x: 10, y: floor((rect.height - 14) / 2), width: 14, height: 14) }
    let available = max(1, rect.width - leading - 10)
    let height = label.height(for: available)
    label.place(x: leading, y: floor((rect.height - height) / 2), width: available, height: height)
    return rowHeight(for: rect.width)
  }
}
