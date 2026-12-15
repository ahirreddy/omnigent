public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias AgentList = MacAgentTreeList
#else
  public import UIKit
  private typealias AgentList = MobileAgentTreeList
#endif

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
