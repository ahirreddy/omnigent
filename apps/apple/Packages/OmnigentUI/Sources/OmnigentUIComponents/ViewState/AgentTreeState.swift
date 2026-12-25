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
  private static let info: [Self: (raw: String, title: String)] = [
    .launching: ("launching", "Launching"), .working: ("working", "Working"),
    .needsYou: ("needs_you", "Needs you"), .done: ("done", "Done"), .failed: ("failed", "Failed"),
    .disconnected: ("disconnected", "Disconnected"), .idle: ("idle", "Idle"),
    .other: ("other", "Other"),
  ]
  /// Wire key carried by a `child-<id>` section's `state` detail.
  public var rawValue: String { Self.info[self]?.raw ?? "other" }
  /// Display title when the core supplies none.
  public var title: String { Self.info[self]?.title ?? "Other" }
  var isTallied: Bool { self != .done && self != .idle && self != .other }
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
  private static let symbols: [Self: String] = [
    .explore: "magnifyingglass", .research: "book", .plan: "safari",
    .review: "doc.text.magnifyingglass", .test: "flask", .docs: "doc.text",
    .code: "chevron.left.forwardslash.chevron.right", .generic: "cpu",
  ]
  /// SF Symbol for the role.
  public var systemImage: String { Self.symbols[self] ?? "cpu" }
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
    let appearance = core.harness.map { HarnessAppearance(harness: $0) }
    return appearance?.identifier == "fallback" ? nil : appearance
  }
  var accessibilityLabel: String {
    let label = knownHarness.flatMap { $0.label == core.name ? nil : $0.label }
    return [core.name, label, core.statusLabel].joinedNonNil(", ")
  }
  var statusHelp: String { "\(core.statusLabel)\(core.statusDetail.map { ": \($0)" } ?? "")" }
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
    nodes: [AgentTreeNode], currentID: String, isLoading: Bool = false, errorMessage: String? = nil
  ) {
    (self.nodes, self.currentID, self.isLoading) = (nodes, currentID, isLoading)
    self.errorMessage = errorMessage
  }
  /// Visible nodes after hiding descendants of `collapsed` ids.
  public func visible(collapsed: Set<String>) -> [AgentTreeNode] {
    var hidden = Set<String>()
    return nodes.filter { node in
      guard let parent = node.parentID, hidden.contains(parent) || collapsed.contains(parent)
      else { return true }
      hidden.insert(node.id)
      return false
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
  static func layout(_ nodes: [AgentTreeNode]) -> (centers: [String: CGPoint], size: CGSize) {
    guard let root = nodes.first else { return ([:], .zero) }
    let (gapX, gapY): (CGFloat, CGFloat) = (32, 36)
    var (children, placed): ([String: [String]], Set<String>) = ([:], [root.id])
    for node in nodes.dropFirst() {
      if let parent = node.parentID, placed.contains(parent), placed.insert(node.id).inserted {
        children[parent, default: []].append(node.id)
      }
    }
    func span(_ kids: [String], measure: (String) -> CGFloat) -> CGFloat {
      kids.reduce(0) { $0 + measure($1) } + CGFloat(max(kids.count - 1, 0)) * gapX
    }
    var widths: [String: CGFloat] = [:]
    func width(_ id: String) -> CGFloat {
      let result = max(nodeSize.width, span(children[id] ?? [], measure: width))
      widths[id] = result
      return result
    }
    let totalWidth = width(root.id)
    var (centers, bottom): ([String: CGPoint], CGFloat) = ([:], 0)
    func place(_ id: String, center centerX: CGFloat, top: CGFloat) {
      (centers[id], bottom) = (
        CGPoint(x: centerX, y: top + nodeSize.height / 2), max(bottom, top + nodeSize.height)
      )
      let kids = children[id] ?? []
      var left = centerX - span(kids) { widths[$0] ?? 0 } / 2
      for kid in kids {
        let kidWidth = widths[kid] ?? nodeSize.width
        place(kid, center: left + kidWidth / 2, top: top + nodeSize.height + gapY)
        left += kidWidth + gapX
      }
    }
    place(root.id, center: totalWidth / 2, top: 0)
    return (centers, CGSize(width: totalWidth, height: bottom))
  }
}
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
    let (layout, box, pad): (_, _, CGFloat) = (
      AgentTreeLayout.layout(nodes), AgentTreeLayout.nodeSize, 24
    )
    size = CGSize(width: layout.size.width + 2 * pad, height: layout.size.height + 2 * pad)
    let frames = layout.centers.mapValues {
      CGRect(
        x: $0.x + pad - box.width / 2, y: $0.y + pad - box.height / 2, width: box.width,
        height: box.height)
    }
    self.frames = frames
    edges = nodes.enumerated().compactMap { index, node in
      guard let parent = node.parentID, let from = frames[parent], let to = frames[node.id]
      else { return nil }
      let (start, end) = (CGPoint(x: from.midX, y: from.maxY), CGPoint(x: to.midX, y: to.minY))
      let mid = (start.y + end.y) / 2
      let path = CGMutablePath()
      path.move(to: start)
      path.addCurve(
        to: end, control1: CGPoint(x: start.x, y: mid), control2: CGPoint(x: end.x, y: mid))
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
    (self.id, self.sectionID, self.startedAt) = (id, sectionID ?? "child-\(id)", startedAt)
    (self.title, self.agent, self.goal, self.activity) = (title, agent, goal, activity)
    (self.error, self.status, self.statusLabel) = (error, status, statusLabel ?? status.title)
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
    status == .needsYou ? .attention : status == .failed ? .failure : .secondary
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
      let detail = { (key: String) in section.details.first { $0.id == key }?.text.nilIfEmpty }
      let waiting = state.decisions.contains {
        $0.isMirrored && $0.targetSessionId == id && !state.phase(of: $0).isAnswered
      }
      let status =
        waiting ? .needsYou : (detail("state").flatMap(AgentTreeActivity.init(rawValue:)) ?? .idle)
      return SubagentChild(
        id: id, sectionID: section.id, title: section.title, agent: detail("agent"),
        goal: detail("goal"), activity: detail("activity"), error: detail("error"),
        status: status,
        statusLabel: waiting || section.summary.isEmpty ? status.title : section.summary,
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
      ?? state.sections.first { $0.id.hasPrefix("child-") && $0.sessionId == card.targetSessionId }?
      .title
    return ["Subagent", title].joinedNonNil()
  }
}
nonisolated extension DecisionCard {
  /// Whether this card was mirrored from a child session.
  public var isMirrored: Bool {
    !core.carryingSessionId.isEmpty && !core.targetSessionId.isEmpty
      && core.targetSessionId != core.carryingSessionId
  }
}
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
    (self.settings, self.isSavingSwitch, self.runError) = (settings, isSavingSwitch, runError)
    (self.switchError, self.prompt, self.isSavingPrompt) = (switchError, prompt, isSavingPrompt)
    (self.promptError, self.isRunning, self.runSummary) = (promptError, isRunning, runSummary)
  }
  var showsAdminControls: Bool {
    if case .ready(let record) = settings { record.canManageWorkspace } else { true }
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
