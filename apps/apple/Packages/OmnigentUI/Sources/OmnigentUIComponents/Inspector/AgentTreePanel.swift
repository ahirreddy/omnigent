import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

private typealias AgentList = AgentTreeList

/// The Agents tab over the whole spawn tree (web `SubagentsPanel`): the top-level session, then
/// each sub-agent indented under the agent that started it, as a list or a graph. Choosing an
/// agent opens its chat; the one this chat shows is highlighted.
public struct AgentTreePanel {
  fileprivate let state: AgentTreeState
  fileprivate let actions: AgentTreeActions

  /// Creates the panel.
  /// - Parameters:
  ///   - state: The tree.
  ///   - actions: Open and refresh.
  public init(state: AgentTreeState, actions: AgentTreeActions) {
    self.state = state
    self.actions = actions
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
  #if os(macOS)
    private let picker = NSSegmentedControl()
  #else
    private let picker = UISegmentedControl()
  #endif

  init(_ source: AgentTreePanel, in context: NativeViewContext) {
    self.source = source
    self.context = context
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
    #if os(macOS)
      picker.segmentCount = modes.count
      for (index, mode) in modes.enumerated() {
        picker.setImage(
          NSImage(systemSymbolName: mode.0, accessibilityDescription: mode.1), forSegment: index)
        picker.setToolTip(mode.1, forSegment: index)
      }
      picker.selectedSegment = 0
      picker.target = self
      picker.action = #selector(changeAgentDisplay)
    #else
      for (index, mode) in modes.enumerated() {
        let icon = UIImage(systemName: mode.0)
        icon?.accessibilityLabel = mode.1
        picker.insertSegment(with: icon, at: index, animated: false)
      }
      picker.selectedSegmentIndex = 0
      picker.addTarget(self, action: #selector(changeAgentDisplay), for: .valueChanged)
    #endif
    picker.describeContent("View")
    picker.identify("agents.view-mode")
  }

  @objc private func changeAgentDisplay() {
    #if os(macOS)
      showsGraph = picker.selectedSegment == 1
    #else
      showsGraph = picker.selectedSegmentIndex == 1
    #endif
    updatePane()
  }

  func show(_ next: AgentTreePanel, in context: NativeViewContext) {
    source = next
    self.context = context
    refresh.isHidden = source.actions.refresh == nil
    refresh.isEnabled = context.isEnabled
    refresh.invoke = { [weak self] in self?.source.actions.refresh?() }
    refresh.explain("Refresh")
    picker.isEnabled = context.isEnabled
    updatePane()
    invalidateMeasurement()
  }

  private func updatePane() {
    picker.explain(showsGraph ? "Graph view" : "List view")
    let state = source.state
    if state.nodes.isEmpty {
      if let error = state.errorMessage {
        pane.content = inspectorCentered(
          contentLabel(
            "Couldn't load the agents: \(error)",
            font: context.font(.caption1), color: Theme.failure.resolve(in: context)))
      } else {
        pane.content = inspectorCentered(inspectorSpinner())
      }
    } else if showsGraph {
      let graph = AgentTreeGraph(state: state, open: source.actions.open)
      if let view = graphView {
        graph.update(view, in: context)
      } else {
        pane.content = graph.makeView(in: context)
        graphView = pane.content
      }
    } else {
      let list = AgentList(
        state: state, collapsed: collapsed, open: source.actions.open
      ) { [weak self] id in
        guard let self else { return }
        if !self.collapsed.insert(id).inserted { self.collapsed.remove(id) }
        self.updatePane()
      }
      if let view = pane.content as? BoundControl<AgentList> {
        view.apply(list, in: context)
      } else {
        pane.content = list.makeView(in: context)
      }
    }
  }

  private weak var graphView: NativeView?
}

struct AgentStatusTile {
  let activity: AgentTreeActivity

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let tint = activity.tileTint.resolve(in: context)
    let icon: NativeView
    switch activity {
    case .working, .launching: icon = inspectorSpinner(compact: true)
    default: icon = contentIcon(activity.tileSymbol, size: 14, color: tint)
    }
    let tile = NativeStack(insets: .init(4), views: [icon])
    #if os(macOS)
      tile.wantsLayer = true
      tile.layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
      tile.layer?.cornerRadius = 6
    #else
      tile.backgroundColor = tint.withAlphaComponent(0.15)
      tile.layer.cornerRadius = 6
      tile.accessibilityElementsHidden = true
    #endif
    return SizedContent(tile, width: 22, height: 22)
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

/// Without a workspace, use the same changed-file rows as Session Info.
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
    let rows = SessionChangedFilesList(files: files, scrolls: true)
    if let list = pane.content as? BoundControl<SessionChangedFilesList> {
      list.apply(rows, in: context)
    } else {
      pane.content = rows.makeView(in: context)
    }
  }
}

/// Flat agent list for sessions without a full spawn tree.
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
      hadParent = parent != nil
      targets = ids
      links = ids.map { id in
        PressableContent(NativeView(), label: "", in: context) { [weak self] in self?.open?(id) }
      }
      rows.reset()
      if parent == nil { rows.append(NativeSlot(frame: .zero).named("agents.main")) }
      for link in links { rows.append(link) }
      if children.isEmpty { rows.append(NativeSlot(frame: .zero)) }
      content = rows
    }
    if parent != nil, let first = links.first {
      first.content = mainRow("Parent session", symbol: "arrow.turn.left.up", in: context)
      first.button.describeContent("Parent session")
      first.button.identify("agents.parent")
      first.button.isEnabled = open != nil && context.isEnabled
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
      link.button.identify("agents.child-\(child.id)")
      link.button.isEnabled = open != nil && context.isEnabled
      link.button.describeContent("\(child.title), \(child.statusLabel)")
      link.button.explain("Open \(child.title)")
    }
  }

  private func mainRow(_ name: String, symbol: String, in context: NativeViewContext) -> NativeView
  {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.small))
    row.append(contentIcon(symbol))
    row.append(contentLabel(name, font: context.font(.callout, weight: .semibold)), share: 1)
    return row
  }

  private func agentRow(_ child: SubagentChild, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small),
      alignment: .start)
    let tile = AgentStatusTile(activity: child.status).makeView(in: context)
    tile.explain(child.statusLabel)
    row.append(tile)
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
    row.append(text, share: 1)
    if child.status == .done || child.status == .idle {
      #if os(macOS)
        row.alphaValue = 0.75
      #else
        row.alpha = 0.75
      #endif
    }
    return row
  }
}

// MARK: - AgentTreeGraph

/// The spawn tree scrolls both ways. Never reopen the chat already on screen.
struct AgentTreeGraph {
  let state: AgentTreeState
  let open: (@MainActor (String) -> Void)?

  var openOtherAgent: (@MainActor (String) -> Void)? {
    guard let open else { return nil }
    let current = state.currentID
    return { id in if id != current { open(id) } }
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      AgentGraphContent(self, in: context)
    #else
      MobileAgentGraph(state: state, open: openOtherAgent).makeView(in: context)
    #endif
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? AgentGraphContent)?.show(self, in: context)
    #else
      (view as? BoundControl<MobileAgentGraph>)?.apply(
        MobileAgentGraph(state: state, open: openOtherAgent), in: context)
    #endif
  }
}

#if os(macOS)
  private final class AgentGraphContent: NativeLayoutView {
    private let graph: BoundControl<MacAgentGraph>
    private let controls = NativeStack()
    private let material: ThemeBackdrop

    init(_ source: AgentTreeGraph, in context: NativeViewContext) {
      graph = MacAgentGraph(state: source.state, zoom: 1, open: source.openOtherAgent)
        .makeView(in: context)
      material = ThemeBackdrop(.glass(interactive: true), in: context, radius: Theme.Radius.small)
      super.init(frame: .zero)
      addSubview(graph)
      addSubview(controls)
      controls.backdrop = material
      setAccessibilityRole(.group)
      setAccessibilityLabel("Agents graph")
      setAccessibilityElement(true)
      addZoom("Zoom in", "plus.magnifyingglass", AgentGraphGeometry.Zoom.larger)
      addZoom("Zoom out", "minus.magnifyingglass", AgentGraphGeometry.Zoom.smaller)
      addZoom("Actual size", "1.magnifyingglass", { _ in 1 })
    }

    private func addZoom(
      _ title: String, _ symbol: String, _ adjust: @escaping (CGFloat) -> CGFloat
    ) {
      let button = ContentAction(
        title, symbol: symbol, iconOnly: true, in: graph.context.environment
      ) { [weak self] in
        guard let self else { return }
        let current = self.graph.configuration
        self.graph.apply(
          MacAgentGraph(state: current.state, zoom: adjust(current.zoom), open: current.open),
          in: self.graph.context.environment)
      }
      button.contentTintColor = .secondaryLabelColor
      controls.append(button, fixed: 28)
    }

    func show(_ source: AgentTreeGraph, in context: NativeViewContext) {
      graph.apply(
        MacAgentGraph(
          state: source.state, zoom: graph.configuration.zoom, open: source.openOtherAgent),
        in: context)
      material.configure(.glass(interactive: true), in: context, radius: Theme.Radius.small)
      for case let button as ContentAction in controls.subviews {
        button.isEnabled = context.isEnabled
      }
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      graph.place(in: rect)
      let inset = Theme.Spacing.small
      let left = graph.context.environment.isRightToLeft
      controls.place(
        in: CGRect(
          x: left ? inset : rect.maxX - 28 - inset, y: rect.maxY - 84 - inset,
          width: 28, height: 84))
    }
  }
#endif

// MARK: - AgentTreeListRow

/// The same ordered rows feed the native Agents lists on all devices.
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
  var routedModelHelp: String? { routedModel.map { "Smart routing picked \($0)" } }
  var costHelp: String? { costLabel.map { $0.hasPrefix("~") ? "Estimated cost" : "Cost" } }
  var accessibleCost: String? { costLabel.map { "\(costHelp ?? "Cost") \($0)" } }
  var showsActivitySpinner: Bool { activity == .working || (depth > 0 && activity == .launching) }

  var rowAccessibilityValue: String {
    [statusDetail, preview, routedModelHelp, accessibleCost].compactMap { $0 }.joined(
      separator: ", ")
  }

  func foldLabel(collapsed: Bool) -> String {
    collapsed ? "Expand sub-agents" : "Collapse sub-agents"
  }
}

// MARK: - AgentTreeCellStyle

struct AgentTreeCellStyle: Equatable {
  let scheme: InterfaceScheme
  let scale: CGFloat
  let failure: NativeColor
  let attention: NativeColor
  let success: NativeColor

  init(environment: NativeViewContext) {
    scheme = environment.colorScheme
    scale = environment.displayScale
    failure = Theme.failure.resolve(in: environment)
    attention = Theme.attention.resolve(in: environment)
    success = Theme.success.resolve(in: environment)
  }

  func tint(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou: attention
    case .failed: failure
    case .done: success
    default:
      #if os(macOS)
        .secondaryLabelColor
      #else
        .secondaryLabel
      #endif
    }
  }
}

struct AgentGraphCardStyle: Equatable {
  let cell: AgentTreeCellStyle
  let running: NativeColor
  let border: NativeColor

  init(_ environment: NativeViewContext) {
    cell = AgentTreeCellStyle(environment: environment)
    running = Theme.running.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }

  func outline(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou, .failed: cell.tint(activity)
    case .working: running
    default: border
    }
  }
}

// MARK: - MacAgentTreeList

/// Cross-platform Agents list backed by ``NativeListView``.
struct AgentTreeList: NativeControlConfiguration {
  let state: AgentTreeState
  let collapsed: Set<String>
  let open: (@MainActor (String) -> Void)?
  let toggle: @MainActor (String) -> Void

  typealias Coordinator = Void
  typealias Control = AgentTreeListView

  func makeControl(context: Context) -> AgentTreeListView { AgentTreeListView() }

  func refresh(_ view: AgentTreeListView, context: Context) {
    view.update(self, style: AgentTreeCellStyle(environment: context.environment))
  }
}

final class AgentTreeListView: NativeLayoutView {
  let list: NativeListView<Int, AgentTreeListRow.ID>
  private var rows: [AgentTreeListRow.ID: AgentTreeListRow] = [:]
  private var ordered: [AgentTreeListRow] = []
  private var displayed: AgentTreeList?
  private var style = AgentTreeCellStyle(environment: NativeViewContext())

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 38))
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 62))
    #endif
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.reuseID = { id in
      if case .agent = id { return "agent" }
      return "notice"
    }
    list.onActivate = { [weak self] id, _ in
      if case .agent(let sessionID) = id { self?.open(sessionID) }
    }
    #if os(macOS)
      list.tableView.setAccessibilityLabel("Agents")
      list.selectionMode = .single(allowsEmpty: true)
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.canSelect = { id in
        if case .agent = id { return true }
        return false
      }
      list.rowHeight = .measured(estimated: 38) { [weak self] id, width in
        guard let self, let row = self.rows[id] else { return 38 }
        return self.macRowHeight(row, width: width)
      }
      list.makeRow = { [weak self] key in
        guard key == "agent" else { return AgentTreeNoticeCell() }
        let cell = AgentTreeTableCell()
        cell.open = { [weak self] id in self?.open(id) }
        cell.toggle = { [weak self] id in self?.displayed?.toggle(id) }
        return cell
      }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let row = self.rows[id] else { return }
        if case .agent(let node) = row, let displayed = self.displayed,
          let cell = view as? AgentTreeTableCell
        {
          cell.show(
            node, current: displayed.state.currentID == node.id,
            collapsed: displayed.collapsed.contains(node.id), canOpen: displayed.open != nil,
            style: self.style)
        } else if let cell = view as? AgentTreeNoticeCell, let message = row.message {
          cell.label.stringValue = message
          cell.label.textColor = row == .hint ? .secondaryLabelColor : self.style.failure
        }
      }
    #else
      list.tableView.accessibilityLabel = "Agents"
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.canSelect = { [weak self] id in
        guard case .agent(let sessionID) = id, let displayed = self?.displayed else { return false }
        return sessionID != displayed.state.currentID && displayed.open != nil
      }
      list.makeUIKitCell = { _, key in
        if key == "agent" { return MobileAgentTreeCell(style: .default, reuseIdentifier: key) }
        return UITableViewCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = self.rows[id] else { return }
        switch row {
        case .agent(let node):
          guard let cell = cell as? MobileAgentTreeCell, let displayed = self.displayed else {
            return
          }
          cell.show(
            node, current: node.id == displayed.state.currentID,
            collapsed: displayed.collapsed.contains(node.id),
            canOpen: displayed.open != nil, style: self.style)
          cell.open = { [weak self] id in self?.open(id) }
          cell.toggle = { [weak self] id in self?.displayed?.toggle(id) }
        case .error, .hint:
          var content = cell.defaultContentConfiguration()
          content.text = row.message
          content.textProperties.font = .preferredFont(forTextStyle: .caption1)
          content.textProperties.color = row == .hint ? .secondaryLabel : self.style.failure
          if case .error = row {
            content.image = UIImage(systemName: "exclamationmark.triangle")
            content.imageProperties.tintColor = content.textProperties.color
          }
          cell.contentConfiguration = content
          cell.backgroundConfiguration = .clear()
          cell.selectionStyle = .none
        }
      }
    #endif
  }

  func update(_ next: AgentTreeList, style nextStyle: AgentTreeCellStyle) {
    let previous = displayed
    displayed = next
    let styleChanged = style != nextStyle
    style = nextStyle
    let projected =
      previous == nil || previous?.state.nodes != next.state.nodes
      || previous?.collapsed != next.collapsed
      || previous?.state.errorMessage != next.state.errorMessage
    guard
      projected || styleChanged || previous?.state.currentID != next.state.currentID
        || (previous?.open != nil) != (next.open != nil)
    else { return }

    if projected {
      let oldByID = rows
      let visible = next.state.listRows(collapsed: next.collapsed)
      ordered = visible
      rows = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
      list.apply(rows: visible.map(\.id))
      #if os(macOS)
        let width = max(1, list.tableView.tableColumns.first?.width ?? list.bounds.width)
        var resized = Set<AgentTreeListRow.ID>()
        for row in visible {
          if let prior = oldByID[row.id], prior != row,
            macRowHeight(prior, width: width) != macRowHeight(row, width: width)
          {
            resized.insert(row.id)
          }
        }
        if !resized.isEmpty { list.invalidateRowHeights(resized) }
      #endif
    } else {
      list.reconfigureVisible()
    }
  }

  private func open(_ id: String) {
    guard let displayed, displayed.state.currentID != id else { return }
    displayed.open?(id)
  }

  #if os(macOS)
    private func macRowHeight(_ row: AgentTreeListRow, width: CGFloat) -> CGFloat {
      if case .agent(let node) = row { return node.preview == nil ? 30 : 46 }
      let text = NSAttributedString(
        string: row.message ?? "",
        attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)])
      let bounds = text.boundingRect(
        with: NSSize(width: max(1, width - 28), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return max(28, ceil(bounds.height) + 12)
    }
  #endif
}

#if os(macOS)
  private final class AgentTreeNoticeCell: NSTableCellView {
    let label = NSTextField(wrappingLabelWithString: "")

    init() {
      super.init(frame: .zero)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      addSubview(label)
      label.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
        label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        label.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }
#endif
