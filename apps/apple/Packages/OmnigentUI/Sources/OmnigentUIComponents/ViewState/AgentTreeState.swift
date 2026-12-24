public import CoreGraphics
public import Foundation
public import OmnigentCoreFFI

/// Where an agent stands (the core's `AgentActivity`); the raw value is its key, as a `child-<id>`
/// section's `state` detail carries it.
public typealias AgentTreeActivity = OmnigentCoreFFI.AgentActivity

/// What a sub-agent does, for its icon (the core's `AgentRole`).
public typealias AgentTreeRole = OmnigentCoreFFI.AgentRole

nonisolated extension AgentActivity: @retroactive CaseIterable {
  /// All activity cases in display order.
  public static let allCases: [AgentActivity] = [
    .launching, .working, .needsYou, .done, .failed, .disconnected, .idle, .other,
  ]

  /// Wire key carried by a `child-<id>` section's `state` detail.
  public var rawValue: String {
    switch self {
    case .launching: "launching"
    case .working: "working"
    case .needsYou: "needs_you"
    case .done: "done"
    case .failed: "failed"
    case .disconnected: "disconnected"
    case .idle: "idle"
    case .other: "other"
    }
  }

  /// Creates an activity from a `child-<id>` section's `state` wire key.
  public init?(rawValue: String) {
    switch rawValue {
    case "launching": self = .launching
    case "working": self = .working
    case "needs_you": self = .needsYou
    case "done": self = .done
    case "failed": self = .failed
    case "disconnected": self = .disconnected
    case "idle": self = .idle
    case "other": self = .other
    default: return nil
    }
  }

  /// The word for it, where the core gave none.
  public var title: String {
    switch self {
    case .launching: "Launching"
    case .working: "Working"
    case .needsYou: "Needs you"
    case .done: "Done"
    case .failed: "Failed"
    case .disconnected: "Disconnected"
    case .idle: "Idle"
    case .other: "Other"
    }
  }

  /// The composer's sub-agent count lists it (web `SubagentTaskIndicator`): starting, working,
  /// waiting on the user, disconnected or failed. Finished and idle agents drop out.
  public var isTallied: Bool {
    switch self {
    case .launching, .working, .needsYou, .disconnected, .failed: true
    case .done, .idle, .other: false
    }
  }
}

nonisolated extension AgentRole: @retroactive CaseIterable {
  /// All agent role cases.
  public static let allCases: [AgentRole] = [
    .explore, .research, .plan, .review, .test, .docs, .code, .generic,
  ]

  /// The SF Symbol.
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

/// One agent of the spawn tree, wrapping the core's ``AgentNode`` plus UI cost tag.
nonisolated public struct AgentTreeNode: Hashable, Sendable, Identifiable {
  /// The core node payload.
  public var core: AgentNode
  /// What the agent cost (`$0.42`, `~$0.10` estimated), when the server reports it.
  public var costLabel: String?

  /// Its session.
  public var id: String {
    get { core.sessionId }
    set { core.sessionId = newValue }
  }
  /// The agent it runs under; `nil` for the root.
  public var parentID: String? {
    get { core.parentId }
    set { core.parentId = newValue }
  }
  /// Levels below the root.
  public var depth: Int {
    get { Int(core.depth) }
    set { core.depth = UInt32(max(0, newValue)) }
  }
  /// Its name.
  public var name: String {
    get { core.name }
    set { core.name = newValue }
  }
  /// The harness reported for this session, if known.
  public var harness: String? {
    get { core.harness }
    set { core.harness = newValue }
  }
  /// What it does.
  public var role: AgentTreeRole {
    get { core.role }
    set { core.role = newValue }
  }
  /// Where it stands.
  public var activity: AgentTreeActivity {
    get { core.activity }
    set { core.activity = newValue }
  }
  /// "Working", "Needs you"...
  public var statusLabel: String {
    get { core.statusLabel }
    set { core.statusLabel = newValue }
  }
  /// The first error line behind a failure.
  public var statusDetail: String? {
    get { core.statusDetail }
    set { core.statusDetail = newValue }
  }
  /// Finished or idle, so shown dimmed.
  public var isSettled: Bool {
    get { core.isSettled }
    set { core.isSettled = newValue }
  }
  /// Its latest message, one line.
  public var preview: String? {
    get { core.preview }
    set { core.preview = newValue }
  }
  /// The model smart routing picked for it.
  public var routedModel: String? {
    get { core.routedModel }
    set { core.routedModel = newValue }
  }
  /// Sub-agents listed under it.
  public var childCount: Int {
    get { Int(core.childCount) }
    set { core.childCount = UInt32(max(0, newValue)) }
  }

  /// Creates a node directly from the core's ``AgentNode``.
  public init(_ core: AgentNode, costLabel: String? = nil) {
    self.core = core
    self.costLabel = costLabel
  }

  /// Creates a node from UI values.
  public init(
    id: String, parentID: String? = nil, depth: Int = 0, name: String,
    harness: String? = nil, role: AgentTreeRole = .generic, activity: AgentTreeActivity = .idle,
    statusLabel: String = "Idle", statusDetail: String? = nil, isSettled: Bool = false,
    preview: String? = nil, routedModel: String? = nil, childCount: Int = 0
  ) {
    self.core = AgentNode(
      sessionId: id, parentId: parentID, depth: UInt32(max(0, depth)), name: name, role: role,
      activity: activity, statusLabel: statusLabel, statusDetail: statusDetail,
      isSettled: isSettled, preview: preview, routedModel: routedModel,
      childCount: UInt32(max(0, childCount)), isSideChat: false, harness: harness)
  }

  var knownHarness: HarnessAppearance? {
    guard let harness else { return nil }
    let appearance = HarnessAppearance(harness: harness)
    return appearance.identifier == "fallback" ? nil : appearance
  }

  var accessibilityLabel: String {
    if let label = knownHarness?.label, label != name {
      return "\(name), \(label), \(statusLabel)"
    }
    return "\(name), \(statusLabel)"
  }

  /// "Working: tunnel closed".
  public var statusHelp: String {
    statusDetail.map { "\(statusLabel): \($0)" } ?? statusLabel
  }
}

/// The Agents tab's spawn tree, from the session's top-level ancestor (web `SubagentsPanel`).
nonisolated public struct AgentTreeState: Hashable, Sendable {
  /// The agents, root first, each followed by its own sub-agents.
  public var nodes: [AgentTreeNode]
  /// The session this chat shows, highlighted in the tree.
  public var currentID: String
  /// The first read is in flight.
  public var isLoading: Bool
  /// Why the latest read failed.
  public var errorMessage: String?

  /// Creates the state.
  public init(
    nodes: [AgentTreeNode], currentID: String, isLoading: Bool = false,
    errorMessage: String? = nil
  ) {
    self.nodes = nodes
    self.currentID = currentID
    self.isLoading = isLoading
    self.errorMessage = errorMessage
  }

  /// The nodes shown with `collapsed` folded: a folded agent hides everything under it.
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

/// The Agents tab's actions.
public struct AgentTreeActions {
  /// Opens an agent's chat.
  public var open: (@MainActor (String) -> Void)?
  /// Reads the tree again.
  public var refresh: (@MainActor () -> Void)?

  /// Creates actions.
  public init(
    open: (@MainActor (String) -> Void)? = nil, refresh: (@MainActor () -> Void)? = nil
  ) {
    self.open = open
    self.refresh = refresh
  }
}

/// The graph view's top-down layout (web `subagentGraphLayout`): each agent centered over its
/// sub-agents, siblings side by side.
nonisolated public enum AgentTreeLayout {
  /// A node's size.
  public static let nodeSize = CGSize(width: 180, height: 64)
  /// Space between siblings.
  public static let horizontalGap: CGFloat = 32
  /// Space between levels.
  public static let verticalGap: CGFloat = 36

  /// Node centers, and the size the tree takes, with its top-left corner at the origin.
  public static func layout(_ nodes: [AgentTreeNode]) -> (centers: [String: CGPoint], size: CGSize)
  {
    guard let root = nodes.first else { return ([:], .zero) }
    // Parents come first, so taking each id once under a parent already placed can't form a cycle.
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

/// Logical graph coordinates stay the same while either native scroll view zooms.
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

/// One sub-agent of the parent, from its `child-<id>` section.
nonisolated public struct SubagentChild: Hashable, Sendable, Identifiable {
  /// The child session's id.
  public var id: String
  /// The `child-<id>` section it came from.
  public var sectionID: String
  /// Its title.
  public var title: String
  /// The agent or tool ("researcher", "Codex").
  public var agent: String?
  /// What it was asked to do.
  public var goal: String?
  /// Its latest message.
  public var activity: String?
  /// Why its latest task failed.
  public var error: String?
  /// Where it stands.
  public var status: AgentTreeActivity
  /// The word for where it stands ("Working", or a task status as reported).
  public var statusLabel: String
  /// When it started.
  public var startedAt: Date?

  /// Creates a child.
  /// - Parameters:
  ///   - id: Child session id.
  ///   - sectionID: Section id.
  ///   - title: Title.
  ///   - agent: Agent or tool.
  ///   - goal: Goal.
  ///   - activity: Latest message.
  ///   - error: Failure.
  ///   - status: Status.
  ///   - statusLabel: Status word; the status's title when `nil`.
  ///   - startedAt: Start.
  public init(
    id: String, sectionID: String? = nil, title: String, agent: String? = nil,
    goal: String? = nil, activity: String? = nil, error: String? = nil,
    status: AgentTreeActivity, statusLabel: String? = nil, startedAt: Date? = nil
  ) {
    self.id = id
    self.sectionID = sectionID ?? "child-\(id)"
    self.title = title
    self.agent = agent
    self.goal = goal
    self.activity = activity
    self.error = error
    self.status = status
    self.statusLabel = statusLabel ?? status.title
    self.startedAt = startedAt
  }

  /// What its row is called (web `subagentLabel`): its task, else its title.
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

/// The parent's sub-agents, from its `child-<id>` sections, for the composer's count and the
/// Agents tab.
nonisolated public struct SubagentGroup: Hashable, Sendable {
  /// Children in the order the core lists them (by start).
  public var children: [SubagentChild]

  /// Creates a group.
  /// - Parameter children: Children.
  public init(children: [SubagentChild]) {
    self.children = children
  }

  /// The children of `state`'s `child-<id>` sections; `nil` when the session has none. A child
  /// with an unanswered mirrored request needs the user whatever its section says, so a pending
  /// request is never hidden.
  /// - Parameter state: The parent conversation.
  public init?(state: ConversationViewState) {
    let children: [SubagentChild] = state.sections.compactMap { section in
      guard section.id.hasPrefix("child-"), let id = section.sessionId else { return nil }
      let detail = { (key: String) -> String? in
        section.details.first { $0.id == key }.map(\.text).flatMap { $0.isEmpty ? nil : $0 }
      }
      let waiting = state.decisions.contains { card in
        guard card.isMirrored, card.targetSessionId == id else { return false }
        switch state.phase(of: card) {
        case .pending, .resolving, .failed: return true
        case .answered: return false
        }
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

  /// The children the composer's count lists, in order: see ``AgentTreeActivity/isTallied``.
  public var tally: [SubagentChild] { children.filter(\.status.isTallied) }

  /// "Subagent · Write auth tests" for a mirrored card, when its child is known.
  /// - Parameters:
  ///   - card: A card.
  ///   - state: The parent conversation.
  /// - Returns: The context, or `nil` when the card is not mirrored.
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
  /// The card was mirrored from another (child) session.
  public var isMirrored: Bool {
    !carryingSessionId.isEmpty && !targetSessionId.isEmpty && targetSessionId != carryingSessionId
  }
}

// MARK: - AdvisorViewState

/// Omni Advisor in Settings, as the web's `ProactiveAgentSettingControl` and
/// `ProactiveAgentAdminControls`: the caller's switch, and for admins the workspace switch, the
/// prompt every user's runs follow, and Run now.
nonisolated public struct AdvisorViewState: Hashable, Sendable {
  /// Where the settings stand.
  public enum Settings: Hashable, Sendable {
    /// Being read.
    case loading
    /// The first read failed.
    case failed
    /// Read.
    case ready(AdvisorSettingsRecord)
  }

  /// Where the prompt stands (admins).
  public enum Prompt: Hashable, Sendable {
    /// Being read.
    case loading
    /// The read failed, with why.
    case failed(String)
    /// Read: the prompt in use and whether an admin replaced the built-in one.
    case ready(AdvisorPromptRecord)
  }

  /// The settings.
  public var settings: Settings
  /// A switch change is in flight.
  public var isSavingSwitch: Bool
  /// The last switch change the server refused, in its words.
  public var switchError: String?
  /// The prompt; `nil` for a caller who can't manage it.
  public var prompt: Prompt?
  /// A prompt save is in flight.
  public var isSavingPrompt: Bool
  /// The last prompt save the server refused.
  public var promptError: String?
  /// Run now is in flight.
  public var isRunning: Bool
  /// What the last Run now did, as the web says it.
  public var runSummary: String?
  /// Why the last Run now failed.
  public var runError: String?

  /// Creates the state.
  public init(
    settings: Settings, isSavingSwitch: Bool = false, switchError: String? = nil,
    prompt: Prompt? = nil, isSavingPrompt: Bool = false, promptError: String? = nil,
    isRunning: Bool = false, runSummary: String? = nil, runError: String? = nil
  ) {
    self.settings = settings
    self.isSavingSwitch = isSavingSwitch
    self.switchError = switchError
    self.prompt = prompt
    self.isSavingPrompt = isSavingPrompt
    self.promptError = promptError
    self.isRunning = isRunning
    self.runSummary = runSummary
    self.runError = runError
  }

  /// The admin's group shows unless the server says the caller can't manage the workspace;
  /// while the settings load it shows, as on the web.
  public var showsAdminControls: Bool {
    if case .ready(let record) = settings { return record.canManageWorkspace }
    return true
  }
}

/// Whose switch a change flips, backed directly by ``AdvisorScopeRecord``.
public typealias AdvisorSwitch = AdvisorScopeRecord

/// What Omni Advisor's controls do.
public struct AdvisorActions {
  /// Flip a switch.
  public var setEnabled: (@MainActor (AdvisorScopeRecord, Bool) -> Void)?
  /// Read the settings again after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Read the prompt again after a failure.
  public var retryPrompt: (@MainActor () -> Void)?
  /// Save the prompt for every user (`nil` restores the built-in one); returns the prompt now
  /// in use, or `nil` when the save failed.
  public var savePrompt: (@MainActor (String?) async -> String?)?
  /// Start runs now for the users typed (commas or spaces; `*` is everyone).
  public var run: (@MainActor (String) -> Void)?

  /// Creates actions; every one is optional.
  public init() {}
}
