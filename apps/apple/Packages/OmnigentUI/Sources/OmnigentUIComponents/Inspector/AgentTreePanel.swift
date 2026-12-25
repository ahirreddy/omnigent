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
  private let pane = NativeSlot(frame: .zero)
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
    (refresh.isHidden, refresh.isEnabled, picker.isEnabled) = (
      source.actions.refresh == nil, context.isEnabled, context.isEnabled
    )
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
      let model = AgentTreeListModel(
        state: state, collapsed: collapsed, open: source.actions.open
      ) { [weak self] id in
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

// MARK: - InspectorPanels

struct ChangedFilesFallback {
  let state: ConversationViewState

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NativeSlot(frame: .zero)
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
  private var links: [PressableContent] = []
  private var targets: [String] = []
  private var open: (@MainActor (String) -> Void)?

  func show(_ source: AgentsPanel, in context: NativeViewContext) {
    let state = source.state
    let parent = state.header.settings?.parentId.flatMap { $0 == state.header.id ? nil : $0 }
    open = source.open
    let children = SubagentGroup(state: state)?.children ?? []
    let ids = [parent].compactMap { $0 } + children.map(\.id)
    if content == nil || ids != targets || hadParent != (parent != nil) {
      (hadParent, targets) = (parent != nil, ids)
      links = ids.map { id in
        PressableContent(NativeView(), label: "", in: context) { [weak self] in self?.open?(id) }
      }
      var views: [NativeView] = parent == nil ? [NativeSlot(frame: .zero).named("agents.main")] : []
      views += links
      if children.isEmpty { views.append(NativeSlot(frame: .zero)) }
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
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.small), views: [contentIcon(symbol)])
    row.append(contentLabel(name, font: context.font(.callout, weight: .semibold)), share: 1)
    return row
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
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small),
      alignment: .start, views: [tileBox])
    row.append(text, share: 1)
    if child.status == .done || child.status == .idle { row.setOpacity(0.75) }
    return row
  }
}

// MARK: - AgentTreeListRow & Styles

nonisolated enum AgentTreeListRow: Equatable, Identifiable, Sendable {
  case agent(AgentTreeNode)
  case error(String)
  case hint

  enum ID: Hashable, Sendable {
    case agent(String)
    case error
    case hint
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
  var canFold: Bool { depth > 0 && childCount > 0 }
  var rowIdentifier: String { depth == 0 ? "agents.main" : "agents.child-\(id)" }
  var routedModelHelp: String? { self.routedModel.map { "Smart routing picked \($0)" } }
  var costHelp: String? { costLabel.map { $0.hasPrefix("~") ? "Estimated cost" : "Cost" } }
  var accessibleCost: String? { costLabel.map { "\(costHelp ?? "Cost") \($0)" } }
  var showsActivitySpinner: Bool {
    self.activity == .working || (depth > 0 && self.activity == .launching)
  }

  var rowAccessibilityValue: String {
    [self.statusDetail, self.preview, routedModelHelp, accessibleCost].compactMap { $0 }.joined(
      separator: ", ")
  }

  func foldLabel(collapsed: Bool) -> String {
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
    (scheme, scale, failure, attention, success) = (
      environment.colorScheme, environment.displayScale, Theme.failure.resolve(in: environment),
      Theme.attention.resolve(in: environment), Theme.success.resolve(in: environment)
    )
    (running, border) = (
      Theme.running.resolve(in: environment), ThemeColor.border.resolve(in: environment)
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
    switch activity {
    case .needsYou, .failed: tint(activity)
    case .working: running
    default: border
    }
  }

  func identityImage(for node: AgentTreeNode) -> NativeImage? {
    if let harness = node.knownHarness {
      return AgentHarnessImageKey(
        identifier: harness.identifier, scheme: scheme, scale: scale
      ).image()
    }
    return NativeImage.symbol(node.role.systemImage, pointSize: 14, tint: .secondaryLabel)
  }

  func tileImage(for activity: AgentTreeActivity) -> NativeImage? {
    NativeImage.symbol(activity.tileSymbol, pointSize: 10, weight: .bold, tint: tint(activity))
  }
}

// MARK: - AgentTreeListView

struct AgentTreeListModel {
  let state: AgentTreeState
  let collapsed: Set<String>
  let open: (@MainActor (String) -> Void)?
  let toggle: @MainActor (String) -> Void
}

final class AgentTreeListView: NativeLayoutView {
  let list = NativeListView<Int, AgentTreeListRow.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 38, ios: 62)))
  private var rows: [AgentTreeListRow.ID: AgentTreeListRow] = [:]
  private var displayed: AgentTreeListModel?
  private var style = AgentTreeCellStyle(environment: NativeViewContext())

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.tableView.configureAccessibility(label: "Agents")
    list.reuseID = {
      if case .agent = $0 { return "agent" }
      return "notice"
    }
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
    let previous = displayed
    let styleChanged = style != nextStyle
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
      (list.selectionMode, list.activatesOnReturn, list.activatesOnSpace) = (
        .single(allowsEmpty: true), true, true
      )
      list.canSelect = {
        if case .agent = $0 { return true }
        return false
      }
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
