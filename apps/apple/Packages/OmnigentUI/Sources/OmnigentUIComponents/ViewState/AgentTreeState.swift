public import CoreGraphics
public import Foundation
public import OmnigentCoreFFI

/// Agent activity state.
public typealias AgentTreeActivity = OmnigentCoreFFI.AgentActivity
/// Sub-agent role for icon display.
public typealias AgentTreeRole = OmnigentCoreFFI.AgentRole
nonisolated extension AgentActivity: @retroactive CaseIterable {
  /// All activity cases in display order.
  public static let allCases: [AgentActivity] = [
    .launching, .working, .needsYou, .done, .failed, .disconnected, .idle, .other,
  ]
  private var metadata: (raw: String, title: String) {
    switch self {
    case .launching: ("launching", "Launching")
    case .working: ("working", "Working")
    case .needsYou: ("needs_you", "Needs you")
    case .done: ("done", "Done")
    case .failed: ("failed", "Failed")
    case .disconnected: ("disconnected", "Disconnected")
    case .idle: ("idle", "Idle")
    case .other: ("other", "Other")
    }
  }
  /// Wire key carried by a `child-<id>` section's `state` detail.
  public var rawValue: String { metadata.raw }
  /// Display title when the core supplies none.
  public var title: String { metadata.title }
  var isTallied: Bool {
    switch self {
    case .launching, .working, .needsYou, .disconnected, .failed: true
    case .done, .idle, .other: false
    }
  }
  /// Creates an activity from a `child-<id>` section's `state` wire key.
  public init?(rawValue: String) {
    guard let match = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
    self = match
  }
}
nonisolated extension AgentRole: @retroactive CaseIterable {
  /// All agent role cases.
  public static let allCases: [AgentRole] = [
    .explore, .research, .plan, .review, .test, .docs, .code, .generic,
  ]
  /// SF Symbol for the role.
  public var systemImage: String {
    switch self {
    case .explore: "magnifyingglass"
    case .research: "book"
    case .plan: "safari"
    case .review: "doc.text.magnifyingglass"
    case .test: "flask"
    case .docs: "doc.text"
    case .code: "chevron.left.forwardslash.chevron.right"
    case .generic: "cpu"
    }
  }
}
/// One agent node in the spawn tree, wrapping ``AgentNode`` with an optional cost tag.
@dynamicMemberLookup
nonisolated public struct AgentTreeNode: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Core node payload.
  public var core: AgentNode
  /// Formatted agent cost tag, when reported.
  public var costLabel: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, AgentNode> { \.core }
  /// Session id.
  public var id: String {
    get { core.sessionId }
    set { core.sessionId = newValue }
  }
  /// Parent session id, or `nil` for the root.
  public var parentID: String? { core.parentId }
  /// Depth below the root.
  public var depth: Int { Int(core.depth) }
  /// Number of sub-agents under this node.
  public var childCount: Int { Int(core.childCount) }
  /// Creates a node from ``AgentNode``.
  public init(_ core: AgentNode, costLabel: String? = nil) {
    (self.core, self.costLabel) = (core, costLabel)
  }
  var knownHarness: HarnessAppearance? {
    core.harness.flatMap { harness in
      let appearance = HarnessAppearance(harness: harness)
      return appearance.identifier == "fallback" ? nil : appearance
    }
  }
  var accessibilityLabel: String {
    if let label = knownHarness?.label, label != core.name {
      return "\(core.name), \(label), \(core.statusLabel)"
    }
    return "\(core.name), \(core.statusLabel)"
  }
  var statusHelp: String {
    core.statusDetail.map { "\(core.statusLabel): \($0)" } ?? core.statusLabel
  }
}
/// Agents tab spawn tree state.
nonisolated public struct AgentTreeState: Hashable, Sendable {
  /// Nodes in pre-order traversal, root first.
  public var nodes: [AgentTreeNode]
  /// Currently viewed session id.
  public var currentID: String
  /// Whether the first load is in flight.
  public var isLoading: Bool
  /// Latest load error message.
  public var errorMessage: String?
  /// Creates agent tree state.
  public init(
    nodes: [AgentTreeNode], currentID: String, isLoading: Bool = false,
    errorMessage: String? = nil
  ) {
    (self.nodes, self.currentID, self.isLoading) = (nodes, currentID, isLoading)
    self.errorMessage = errorMessage
  }
  /// Visible nodes after hiding descendants of `collapsed` ids.
  public func visible(collapsed: Set<String>) -> [AgentTreeNode] {
    var hidden = Set<String>()
    return nodes.filter { node in
      guard let parent = node.parentID else { return true }
      if hidden.contains(parent) || collapsed.contains(parent) {
        hidden.insert(node.id)
        return false
      }
      return true
    }
  }
}
/// Actions for the Agents tab.
public struct AgentTreeActions {
  /// Open an agent's chat by session id.
  public var open: (@MainActor (String) -> Void)?
  /// Refresh the agent tree.
  public var refresh: (@MainActor () -> Void)?
  /// Creates agent tree actions.
  public init(
    open: (@MainActor (String) -> Void)? = nil, refresh: (@MainActor () -> Void)? = nil
  ) { (self.open, self.refresh) = (open, refresh) }
}
nonisolated enum AgentTreeLayout {
  static let nodeSize = CGSize(width: 180, height: 64)
  static let horizontalGap: CGFloat = 32
  static let verticalGap: CGFloat = 36
  static func layout(_ nodes: [AgentTreeNode]) -> (centers: [String: CGPoint], size: CGSize) {
    guard let root = nodes.first else { return ([:], .zero) }
    var children: [String: [String]] = [:]
    var placed: Set<String> = [root.id]
    for node in nodes.dropFirst() {
      guard let parent = node.parentID, placed.contains(parent), placed.insert(node.id).inserted
      else { continue }
      children[parent, default: []].append(node.id)
    }
    var widths: [String: CGFloat] = [:]
    func width(_ id: String) -> CGFloat {
      let kids = children[id] ?? []
      let total =
        kids.reduce(0) { $0 + width($1) } + CGFloat(max(kids.count - 1, 0)) * horizontalGap
      let result = max(nodeSize.width, total)
      widths[id] = result
      return result
    }
    let totalWidth = width(root.id)
    var centers: [String: CGPoint] = [:]
    var bottom: CGFloat = 0
    func place(_ id: String, center centerX: CGFloat, top: CGFloat) {
      centers[id] = CGPoint(x: centerX, y: top + nodeSize.height / 2)
      bottom = max(bottom, top + nodeSize.height)
      let kids = children[id] ?? []
      let span =
        kids.reduce(0) { $0 + (widths[$1] ?? 0) } + CGFloat(max(kids.count - 1, 0)) * horizontalGap
      var left = centerX - span / 2
      for kid in kids {
        let kidWidth = widths[kid] ?? nodeSize.width
        place(kid, center: left + kidWidth / 2, top: top + nodeSize.height + verticalGap)
        left += kidWidth + horizontalGap
      }
    }
    place(root.id, center: totalWidth / 2, top: 0)
    return (centers, CGSize(width: totalWidth, height: bottom))
  }
}

// MARK: - AgentGraphGeometry
nonisolated struct AgentGraphGeometry {
  struct Edge {
    let nodeIndex: Int
    let path: CGPath
    let bounds: CGRect
  }
  let size: CGSize
  let frames: [String: CGRect]
  let edges: [Edge]
  init(_ nodes: [AgentTreeNode]) {
    let layout = AgentTreeLayout.layout(nodes)
    let nodeSize = AgentTreeLayout.nodeSize
    let padding: CGFloat = 24
    size = CGSize(width: layout.size.width + 2 * padding, height: layout.size.height + 2 * padding)
    let frames = layout.centers.mapValues { center in
      CGRect(
        x: center.x + padding - nodeSize.width / 2, y: center.y + padding - nodeSize.height / 2,
        width: nodeSize.width, height: nodeSize.height)
    }
    self.frames = frames
    edges = nodes.enumerated().compactMap { index, node in
      guard let parent = node.parentID, let from = frames[parent], let to = frames[node.id] else {
        return nil
      }
      let start = CGPoint(x: from.midX, y: from.maxY)
      let end = CGPoint(x: to.midX, y: to.minY)
      let middle = (start.y + end.y) / 2
      let path = CGMutablePath()
      path.move(to: start)
      path.addCurve(
        to: end, control1: CGPoint(x: start.x, y: middle), control2: CGPoint(x: end.x, y: middle))
      return Edge(
        nodeIndex: index, path: path, bounds: path.boundingBoxOfPath.insetBy(dx: -1, dy: -1))
    }
  }
  static func sameTopology(_ first: [AgentTreeNode], _ second: [AgentTreeNode]) -> Bool {
    first.elementsEqual(second) { $0.id == $1.id && $0.parentID == $1.parentID }
  }
  func drawEdges(in context: CGContext, dirtyRect: CGRect, nodes: [AgentTreeNode], color: CGColor) {
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(1.5)
    for edge in edges
    where nodes.indices.contains(edge.nodeIndex) && dirtyRect.intersects(edge.bounds) {
      context.setAlpha(nodes[edge.nodeIndex].activity == .working ? 0.6 : 0.3)
      context.addPath(edge.path)
      context.strokePath()
    }
    context.restoreGState()
  }
  enum Zoom {
    static let minimum: CGFloat = 0.4
    static let maximum: CGFloat = 2
    static func larger(_ scale: CGFloat) -> CGFloat { min(scale * 1.25, maximum) }
    static func smaller(_ scale: CGFloat) -> CGFloat { max(scale / 1.25, minimum) }
  }
}

// MARK: - SubagentState
/// One sub-agent derived from a parent's `child-<id>` section.
nonisolated public struct SubagentChild: Hashable, Sendable, Identifiable {
  /// Child session id.
  public var id: String
  /// Source `child-<id>` section id.
  public var sectionID: String
  /// Session title.
  public var title: String
  /// Agent or tool name.
  public var agent: String?
  /// Assigned goal text.
  public var goal: String?
  /// Latest activity message.
  public var activity: String?
  /// Latest task failure message.
  public var error: String?
  /// Current activity status.
  public var status: AgentTreeActivity
  /// Display label for status.
  public var statusLabel: String
  /// Start timestamp.
  public var startedAt: Date?
  /// Creates a sub-agent child summary.
  public init(
    id: String, sectionID: String? = nil, title: String, agent: String? = nil,
    goal: String? = nil, activity: String? = nil, error: String? = nil,
    status: AgentTreeActivity, statusLabel: String? = nil, startedAt: Date? = nil
  ) {
    self.id = id
    self.sectionID = sectionID ?? "child-\(id)"
    (self.title, self.agent, self.goal, self.activity) = (title, agent, goal, activity)
    (self.error, self.status) = (error, status)
    self.statusLabel = statusLabel ?? status.title
    self.startedAt = startedAt
  }
  /// Display name (goal if set, otherwise title).
  public var name: String { goal ?? title }
}
extension SubagentChild {
  var composerSubtitle: String? { agent == name ? nil : agent }
  var composerShowsProgress: Bool { status == .launching || status == .working }
  var composerAccessibilityLabel: String { "\(name), \(statusLabel)" }
  var composerAccessibilityID: String { "composer-subagent-\(id)" }
  var composerStatusTint: ThemeColor {
    switch status {
    case .needsYou: .attention
    case .failed: .failure
    default: .secondary
    }
  }
}
/// Parent session's sub-agents derived from `child-<id>` sections.
nonisolated public struct SubagentGroup: Hashable, Sendable {
  /// Children in start order.
  public var children: [SubagentChild]
  /// Creates a sub-agent group.
  public init(children: [SubagentChild]) { self.children = children }
  /// Extracts children from `state`'s `child-<id>` sections; `nil` when empty.
  public init?(state: ConversationViewState) {
    let children: [SubagentChild] = state.sections.compactMap { section in
      guard section.id.hasPrefix("child-"), let id = section.sessionId else { return nil }
      let detail = { (key: String) -> String? in
        section.details.first { $0.id == key }?.text.nilIfEmpty
      }
      let waiting = state.decisions.contains { card in
        guard card.isMirrored, card.targetSessionId == id else { return false }
        if case .answered = state.phase(of: card) { return false }
        return true
      }
      let reported = detail("state").flatMap(AgentTreeActivity.init(rawValue:)) ?? .idle
      let status = waiting ? .needsYou : reported
      let label = waiting || section.summary.isEmpty ? status.title : section.summary
      return SubagentChild(
        id: id, sectionID: section.id, title: section.title, agent: detail("agent"),
        goal: detail("goal"), activity: detail("activity"), error: detail("error"),
        status: status, statusLabel: label,
        startedAt: detail("started").flatMap(TimeInterval.init).map(
          Date.init(timeIntervalSince1970:)))
    }
    guard !children.isEmpty else { return nil }
    self.init(children: children)
  }
  /// Children tallied in the composer's sub-agent indicator.
  public var tally: [SubagentChild] { children.filter(\.status.isTallied) }
  /// Context subtitle for a mirrored sub-agent decision card.
  public static func context(for card: DecisionCard, in state: ConversationViewState) -> String? {
    guard card.isMirrored else { return nil }
    let title =
      card.requesterName
      ?? state.sections.first {
        $0.id.hasPrefix("child-") && $0.sessionId == card.targetSessionId
      }?.title
    return ["Subagent", title].compactMap(\.self).joined(separator: " \u{00B7} ")
  }
}
nonisolated extension DecisionCard {
  /// Whether this card was mirrored from a child session.
  public var isMirrored: Bool {
    !core.carryingSessionId.isEmpty && !core.targetSessionId.isEmpty
      && core.targetSessionId != core.carryingSessionId
  }
}

// MARK: - AdvisorViewState
/// Omni Advisor settings view state.
nonisolated public struct AdvisorViewState: Hashable, Sendable {
  /// Load state of advisor settings.
  public enum Settings: Hashable, Sendable {
    case loading
    case failed
    case ready(AdvisorSettingsRecord)
  }
  /// Load state of the admin prompt.
  public enum Prompt: Hashable, Sendable {
    case loading
    case failed(String)
    case ready(AdvisorPromptRecord)
  }
  /// Advisor settings load state.
  public var settings: Settings
  /// Whether a switch mutation is in flight.
  public var isSavingSwitch: Bool
  /// Last switch error message.
  public var switchError: String?
  /// Admin prompt load state; `nil` when caller cannot manage it.
  public var prompt: Prompt?
  /// Whether a prompt save is in flight.
  public var isSavingPrompt: Bool
  /// Last prompt save error message.
  public var promptError: String?
  /// Whether Run now is in flight.
  public var isRunning: Bool
  /// Summary from the last Run now.
  public var runSummary: String?
  /// Error from the last Run now.
  public var runError: String?
  /// Creates advisor settings view state.
  public init(
    settings: Settings, isSavingSwitch: Bool = false, switchError: String? = nil,
    prompt: Prompt? = nil, isSavingPrompt: Bool = false, promptError: String? = nil,
    isRunning: Bool = false, runSummary: String? = nil, runError: String? = nil
  ) {
    (self.settings, self.isSavingSwitch) = (settings, isSavingSwitch)
    (self.switchError, self.prompt, self.isSavingPrompt) = (switchError, prompt, isSavingPrompt)
    (self.promptError, self.isRunning, self.runSummary) = (promptError, isRunning, runSummary)
    self.runError = runError
  }
  var showsAdminControls: Bool {
    if case .ready(let record) = settings { return record.canManageWorkspace }
    return true
  }
}
/// Actions for Omni Advisor controls.
public struct AdvisorActions {
  /// Toggle an advisor scope switch.
  public var setEnabled: (@MainActor (AdvisorScopeRecord, Bool) -> Void)?
  /// Retry loading advisor settings.
  public var retry: (@MainActor () -> Void)?
  /// Retry loading the admin prompt.
  public var retryPrompt: (@MainActor () -> Void)?
  /// Save or reset (`nil`) the workspace prompt, returning the active prompt on success.
  public var savePrompt: (@MainActor (String?) async -> String?)?
  /// Trigger runs now for the specified users.
  public var run: (@MainActor (String) -> Void)?
  /// Creates empty advisor actions.
  public init() {}
}
