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
    case loading, failed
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
/// One person or group granted access to a shared session.
nonisolated public struct ShareGrant: Hashable, Sendable, Identifiable {
  /// Access level for a grant.
  public enum Role: String, Hashable, Sendable, CaseIterable {
    case read, edit
    /// Display label.
    public var title: String { self == .read ? "Read" : "Edit" }
  }
  /// Stable grant identifier.
  public var id: String
  /// User email or group name.
  public var principal: String
  /// Granted access role.
  public var role: Role
  /// Creates a share grant.
  public init(id: String, principal: String, role: Role) {
    (self.id, self.principal, self.role) = (id, principal, role)
  }
}
/// Share sheet view state.
nonisolated public struct ShareViewState: Hashable, Sendable {
  /// Available general access options.
  public var generalAccessOptions: [String]
  /// Selected general access option.
  public var generalAccess: String
  /// Whether view-access users can browse workspace files.
  public var workspaceFiles: Bool
  /// Explicit user and group grants.
  public var grants: [ShareGrant]
  /// Shareable session URL.
  public var link: URL?
  /// Mobile QR code session URL.
  public var mobileLink: URL?
  /// Whether a share mutation is in flight.
  public var isSaving: Bool
  /// Last save failure message.
  public var errorMessage: String?
  /// Allowed grant roles.
  public var roles: [ShareGrant.Role] = ShareGrant.Role.allCases
  /// Whether the server restricts sharing to read-only.
  public var isReadOnlySharing = false
  /// Reason sharing is blocked for this session's directory, if any.
  public var blockedReason: String?
  /// Managing automation name when shares are synced from an automation.
  public var managedBy: String?
  /// Creates share sheet state.
  public init(
    generalAccessOptions: [String] = ["Restricted", "Anyone in the workspace can view"],
    generalAccess: String = "Restricted", workspaceFiles: Bool = false, grants: [ShareGrant] = [],
    link: URL? = nil, isSaving: Bool = false, errorMessage: String? = nil
  ) {
    (self.generalAccessOptions, self.generalAccess) = (generalAccessOptions, generalAccess)
    (self.workspaceFiles, self.grants, self.link) = (workspaceFiles, grants, link)
    (self.isSaving, self.errorMessage) = (isSaving, errorMessage)
  }
}
/// Actions for the Share sheet.
public struct ShareActions {
  /// Read currently open workspace file link when showing the Share sheet.
  public var mobileFile: (@MainActor () -> (path: String, link: URL)?)?
  /// Ensure workspace file sharing is enabled before displaying a file QR code.
  public var prepareMobileFile: (@MainActor () async -> Bool)?
  /// Update general access selection.
  public var setGeneralAccess: (@MainActor (String) -> Void)?
  /// Toggle workspace file browsing.
  public var setWorkspaceFiles: (@MainActor (Bool) -> Void)?
  /// Grant access to a principal with a role.
  public var addGrant: (@MainActor (String, ShareGrant.Role) -> Void)?
  /// Update an existing grant's role.
  public var setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)?
  /// Revoke an existing grant.
  public var removeGrant: (@MainActor (ShareGrant) -> Void)?
  /// Open the managing automation's share sheet.
  public var openManagingAutomation: (@MainActor () -> Void)?
  /// Creates share sheet actions.
  public init(
    setGeneralAccess: (@MainActor (String) -> Void)? = nil,
    setWorkspaceFiles: (@MainActor (Bool) -> Void)? = nil,
    addGrant: (@MainActor (String, ShareGrant.Role) -> Void)? = nil,
    setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)? = nil,
    removeGrant: (@MainActor (ShareGrant) -> Void)? = nil
  ) {
    (self.setGeneralAccess, self.setWorkspaceFiles) = (setGeneralAccess, setWorkspaceFiles)
    (self.addGrant, self.setRole, self.removeGrant) = (addGrant, setRole, removeGrant)
  }
}
/// Fork/clone dialog view state.
nonisolated public struct ForkViewState: Hashable, Sendable, Identifiable {
  /// Kind of fork operation.
  public enum Kind: Hashable, Sendable {
    case session
    case fromMessage(rowID: String)
    case anotherDirectory
  }
  /// Stable dialog identifier.
  public var id: String
  /// Fork operation kind.
  public var kind: Kind
  /// Available target agents.
  public var agents: [CreationAgent]
  /// Selected agent id.
  public var agentID: String
  /// Target directory path.
  public var directory: String
  /// Recent directory choices.
  public var recentDirectories: [String]
  /// Whether the copy requires selecting a host or sandbox destination.
  public var needsDestination = true
  /// Whether the hosts/agents catalog is loading.
  public var isLoadingCatalog = false
  /// Whether the host is verifying the chosen directory.
  public var isCheckingDirectory = false
  /// Whether creation has started and the sheet may close.
  public var isCreating = false
  /// Placeholder title when none is typed.
  public var namePlaceholder = "Fork of the original"
  /// Directory rejected by the host, cleared on edit.
  public var rejectedDirectory: String?
  /// Whether the fork request is in flight.
  public var isForking: Bool
  /// Last attempt error message.
  public var errorMessage: String?
  /// Reason starting the copy is unavailable, if any.
  public var startUnavailableReason: String?
  /// Host, sandbox, model, effort, and approval options.
  public var options = ForkOptions()
  /// Creates fork dialog state.
  public init(
    id: String, kind: Kind, agents: [CreationAgent], agentID: String, directory: String,
    recentDirectories: [String] = [], isForking: Bool = false, errorMessage: String? = nil,
    startUnavailableReason: String? = nil
  ) {
    (self.startUnavailableReason, self.errorMessage) = (startUnavailableReason, errorMessage)
    (self.recentDirectories, self.directory, self.agentID) = (recentDirectories, directory, agentID)
    (self.id, self.kind, self.agents, self.isForking) = (id, kind, agents, isForking)
  }
  /// Validates the selected destination before submission, returning a blocking message or `nil`.
  public func startProblem(_ choices: ForkChoices) -> String? {
    guard needsDestination else { return nil }
    if isLoadingCatalog { return "Loading hosts…" }
    guard choices.isSandbox else { return hostProblem(choices) }
    guard kind != .anotherDirectory, options.offersSandbox else {
      return "Choose an available host."
    }
    if options.isCheckingBranches { return "Checking current branches…" }
    if let problem = options.sandboxProblem { return problem }
    let staleModels = options.modelSelection.map { $0 != choices.selection } == true
    return staleModels || options.isLoadingModels ? "Loading models…" : options.modelProblem
  }
  private func hostProblem(_ choices: ForkChoices) -> String? {
    guard let id = choices.hostID else {
      return startUnavailableReason ?? "Choose a host to continue on."
    }
    guard let host = options.hosts.first(where: { $0.id == id }) else {
      return options.hosts.isEmpty
        ? (startUnavailableReason ?? "Choose an available host.") : "Choose an available host."
    }
    if let reason = host.unavailableReason { return reason }
    guard let path = choices.directory.trimmedNonEmpty else { return "Choose a working directory." }
    return HostMoveRules.resolvedWorkspace(path, home: "/") == nil || path.contains("\0")
      ? "Enter an absolute directory or a path under ~/." : nil
  }
  /// Dialog title.
  public var title: String {
    kind == .session
      ? "Clone session"
      : kind == .anotherDirectory ? "Continue in another directory" : "Fork from this response"
  }
  /// Confirm button verb.
  public var verb: String {
    kind == .session ? "Clone" : kind == .anotherDirectory ? "Continue" : "Fork"
  }
  var initialChoices: ForkChoices {
    var initial = ForkChoices(agentID: agentID, directory: directory, start: needsDestination)
    guard needsDestination else { return initial }
    initial.hostID = options.sourceHostID
    let available = options.hosts.first { $0.unavailableReason == nil }
    let sameProvider = options.sandboxes.first {
      $0.provider != nil && $0.provider == options.sourceSandboxProvider
    }
    if options.offersSandbox, kind != .anotherDirectory, sameProvider != nil || available == nil {
      initial.selectHost(
        nil, sandbox: true, provider: (sameProvider ?? options.sandboxes.first)?.provider)
    } else if let host = available ?? options.hosts.first {
      initial.selectHost(host.id)
    }
    return initial
  }
}
/// Actions for the fork dialog.
public struct ForkActions {
  /// Notify when the sheet disappears to release active requests.
  public var disappeared: (@MainActor () -> Void)?
  /// Execute the fork with the user's choices.
  public var forkWith: @MainActor (ForkChoices) -> Void
  /// Load models when agent, host, or sandbox provider changes.
  public var selectionChanged: (@MainActor (ForkSelection) -> Void)?
  /// Notify when a sandbox provider is chosen to load profiles and repositories.
  public var sandboxSelected: (@MainActor (_ provider: String?) -> Void)?
  /// Sandbox repository picker actions.
  public var repositories: SandboxRepositoriesActions?
  /// Sandbox profile picker actions.
  public var profiles: SandboxProfilesActions?
  /// Browse a directory on a host (`nil` path for home).
  public var browse:
    (
      @MainActor (_ hostID: String?, _ path: String?) async -> Result<
        FolderListing, FolderBrowseError
      >
    )?
  /// Dismiss the fork dialog.
  public var cancel: @MainActor () -> Void
  /// Creates fork actions.
  public init(
    forkWith: @escaping @MainActor (ForkChoices) -> Void,
    selectionChanged: (@MainActor (ForkSelection) -> Void)? = nil,
    cancel: @escaping @MainActor () -> Void
  ) { (self.forkWith, self.selectionChanged, self.cancel) = (forkWith, selectionChanged, cancel) }
}
/// Host destination option for the fork dialog.
public typealias ForkHostOption = OmnigentCoreFFI.ForkHost
/// New-sandbox destination option for the fork dialog.
public typealias ForkSandboxOption = OmnigentCoreFFI.SandboxProviderOption
nonisolated extension ForkHost: @retroactive Identifiable {
  /// Host id.
  public var id: String { hostId }
}
nonisolated extension SandboxProviderOption: @retroactive Identifiable {
  /// Provider id, or empty string for the server default.
  public var id: String { provider ?? "" }
  /// Creates a sandbox provider option with `maxRepos = 1`.
  public init(provider: String?, label: String) {
    self.init(provider: provider, label: label, maxRepos: 1)
  }
}
/// Run-configuration options offered by the fork dialog.
nonisolated public struct ForkOptions: Hashable, Sendable {
  /// Source host id eligible for directory reuse.
  public var sourceHostID: String?
  /// Preferred sandbox provider from the source session.
  public var sourceSandboxProvider: String?
  /// Selection whose models are currently shown.
  public var modelSelection: ForkSelection?
  /// Whether destination models are loading.
  public var isLoadingModels = false
  /// Advisory notice when model preview is unavailable.
  public var modelNotice: String?
  /// Blocking error when the destination cannot run the agent.
  public var modelProblem: String?
  /// Suggested compatible model id.
  public var selectedModel: String?
  /// Suggested reasoning effort.
  public var selectedEffort: String?
  /// Efforts supported by the destination's default model.
  public var defaultEfforts: [String] = []
  /// Original session's approval mode.
  public var originalApprovalMode: String?
  /// Candidate hosts, source host first.
  public var hosts: [ForkHostOption]
  /// Whether forking into a new sandbox is offered.
  public var offersSandbox: Bool
  /// Available sandbox provider options.
  public var sandboxes: [ForkSandboxOption]
  /// Sandbox repository picker state.
  public var repositories: SandboxRepositoriesState
  /// Whether original repositories are being checked for current branches.
  public var isCheckingBranches: Bool
  /// Sandbox profile picker state, when profiles apply.
  public var profiles: SandboxProfilesState?
  /// Validation error blocking sandbox launch.
  public var sandboxProblem: String?
  /// Available models for the selected agent and destination.
  public var models: [ModelOption]
  /// Approval mode options keyed by agent id.
  public var approvalModes: [String: [ApprovalModeOption]]
  /// Harness display names keyed by agent id.
  public var harnessNames: [String: String] = [:]
  /// Creates fork options.
  public init(
    hosts: [ForkHostOption] = [], offersSandbox: Bool = false, sandboxes: [ForkSandboxOption] = [],
    repositories: SandboxRepositoriesState = SandboxRepositoriesState(),
    isCheckingBranches: Bool = false, profiles: SandboxProfilesState? = nil,
    models: [ModelOption] = [], approvalModes: [String: [ApprovalModeOption]] = [:]
  ) {
    (self.hosts, self.offersSandbox, self.sandboxes) = (hosts, offersSandbox, sandboxes)
    (self.repositories, self.isCheckingBranches) = (repositories, isCheckingBranches)
    (self.profiles, self.models, self.approvalModes) = (profiles, models, approvalModes)
  }
}
/// Key identifying which model catalog applies in the fork dialog.
nonisolated public struct ForkSelection: Hashable, Sendable {
  /// Selected agent id.
  public let agentID: String
  /// Selected host id when targeting a host.
  public let hostID: String?
  /// Whether targeting a fresh sandbox.
  public let isSandbox: Bool
  /// Selected sandbox provider, or `nil` for default.
  public let provider: String?
}
/// User selections submitted from the fork dialog.
nonisolated public struct ForkChoices: Hashable, Sendable {
  /// Target agent id.
  public var agentID: String
  /// Target directory path.
  public var directory: String
  /// Whether to start the copy immediately.
  public var start: Bool
  /// Target host id; `nil` inherits source.
  public var hostID: String?
  /// Whether to launch in a new sandbox.
  public var isSandbox = false
  /// Selected sandbox provider, or `nil` for default.
  public var sandboxProvider: String?
  /// Model override; `nil` inherits source.
  public var model: String?
  /// Reasoning effort override; `nil` inherits source.
  public var effort: String?
  /// Explicit approval mode override; `nil` inherits original.
  public var approvalMode: String?
  /// Optional new worktree branch name.
  public var branch = ""
  /// Optional custom title.
  public var title = ""
  /// Model-catalog key derived from the current destination and agent.
  public var selection: ForkSelection {
    ForkSelection(
      agentID: agentID, hostID: isSandbox ? nil : hostID, isSandbox: isSandbox,
      provider: isSandbox ? sandboxProvider : nil)
  }
  mutating func selectHost(_ id: String?, sandbox: Bool = false, provider: String? = nil) {
    guard hostID != id || isSandbox != sandbox || sandboxProvider != provider else { return }
    (isSandbox, sandboxProvider, hostID) = (sandbox, provider, id)
    (model, effort, directory, branch) = (nil, nil, "", "")
  }
  mutating func selectAgent(_ id: String) {
    guard agentID != id else { return }
    (agentID, model, effort, approvalMode) = (id, nil, nil, nil)
  }
  /// Creates fork choices.
  public init(agentID: String, directory: String, start: Bool, hostID: String? = nil) {
    (self.agentID, self.directory, self.start, self.hostID) = (agentID, directory, start, hostID)
  }
}
/// One repository a new sandbox clones.
public typealias SandboxRepoChoice = OmnigentCoreFFI.SandboxRepo
/// A repository visible to the caller's GitHub connection.
public typealias GithubRepoOption = OmnigentCoreFFI.GithubRepo
/// A server-defined sandbox profile.
public typealias SandboxProfileOption = OmnigentCoreFFI.SandboxProfile
nonisolated extension SandboxRepo: @retroactive Identifiable {
  /// The repository URL.
  public var id: String { url }
  /// Creates a choice using the repository's default branch.
  public init(url: String) { self.init(url: url, branch: "") }
}
nonisolated extension GithubRepo: @retroactive Identifiable {
  /// The full `owner/name` identifier.
  public var id: String { fullName }
  var cloneURL: String { cloneUrl }
  /// Creates an option using UI property names.
  public init(fullName: String, cloneURL: String, defaultBranch: String?, isPrivate: Bool) {
    self.init(
      fullName: fullName, cloneUrl: cloneURL, defaultBranch: defaultBranch, isPrivate: isPrivate)
  }
}
/// The sandbox repository picker state.
nonisolated public struct SandboxRepositoriesState: Hashable, Sendable {
  /// Chosen repositories in clone order.
  public var repos: [SandboxRepoChoice]
  /// Maximum repositories the provider clones.
  public var maxRepos: Int
  /// GitHub repositories to add; empty when not connected.
  public var githubRepos: [GithubRepoOption]
  /// More GitHub repositories exist than listed.
  public var githubTruncated: Bool
  /// Why GitHub repositories could not be read.
  public var githubError: String?
  /// Branch names by GitHub `owner/name`.
  public var branches: [String: [String]]
  /// Notes about a repository's branch, by URL.
  public var notes: [String: String]
  /// Why the repositories cannot start a sandbox.
  public var problem: String?
  /// Creates repository picker state.
  public init(
    repos: [SandboxRepoChoice] = [], maxRepos: Int = 1, githubRepos: [GithubRepoOption] = [],
    githubTruncated: Bool = false, githubError: String? = nil, branches: [String: [String]] = [:],
    notes: [String: String] = [:], problem: String? = nil
  ) {
    (self.repos, self.maxRepos, self.githubRepos) = (repos, maxRepos, githubRepos)
    (self.githubTruncated, self.githubError) = (githubTruncated, githubError)
    (self.branches, self.notes, self.problem) = (branches, notes, problem)
  }
  /// The chip's label: none, the single repository's name, or a count.
  public func label(name: (String) -> String) -> String {
    repos.isEmpty
      ? "No repository" : repos.count == 1 ? name(repos[0].url) : "\(repos.count) repositories"
  }
}
/// The repository picker's actions.
public struct SandboxRepositoriesActions {
  /// Replace the chosen repositories.
  public var setRepos: @MainActor ([SandboxRepoChoice]) -> Void
  /// Why a typed URL cannot be added.
  public var urlProblem: @MainActor (String, [SandboxRepoChoice]) -> String?
  /// Why a repository branch cannot be used.
  public var branchProblem: @MainActor (_ url: String, _ branch: String) -> String?
  /// A repository's display name.
  public var repoName: @MainActor (String) -> String
  /// Whether two URLs name the same repository.
  public var isSameRepo: @MainActor (String, String) -> Bool
  /// Read a GitHub repository's branches.
  public var loadBranches: (@MainActor (String) -> Void)?
  /// Creates repository picker actions.
  public init(
    setRepos: @escaping @MainActor ([SandboxRepoChoice]) -> Void,
    urlProblem: @escaping @MainActor (String, [SandboxRepoChoice]) -> String?,
    branchProblem: @escaping @MainActor (String, String) -> String?,
    repoName: @escaping @MainActor (String) -> String,
    isSameRepo: @escaping @MainActor (String, String) -> Bool,
    loadBranches: (@MainActor (String) -> Void)? = nil
  ) {
    (self.setRepos, self.urlProblem, self.branchProblem) = (setRepos, urlProblem, branchProblem)
    (self.repoName, self.isSameRepo, self.loadBranches) = (repoName, isSameRepo, loadBranches)
  }
}
nonisolated extension SandboxProfile: @retroactive Identifiable {
  /// Creates a profile option without specifying the provider.
  public init(id: String, name: String, description: String = "", revision: String) {
    self.init(id: id, name: name, description: description, provider: "", revision: revision)
  }
}
/// The sandbox profile picker state.
nonisolated public struct SandboxProfilesState: Hashable, Sendable {
  /// Available profiles.
  public var profiles: [SandboxProfileOption]
  /// Chosen profile.
  public var selected: SandboxProfileOption?
  /// Whether the list is loading.
  public var isLoading: Bool
  /// Why the list could not be read.
  public var error: String?
  /// More profiles match than listed.
  public var hasMore: Bool
  /// Whether the chosen profile changed or disappeared on the server.
  public var isStale: Bool
  /// Creates profile picker state.
  public init(
    profiles: [SandboxProfileOption] = [], selected: SandboxProfileOption? = nil,
    isLoading: Bool = false, error: String? = nil, hasMore: Bool = false, isStale: Bool = false
  ) {
    (self.profiles, self.selected, self.isLoading) = (profiles, selected, isLoading)
    (self.error, self.hasMore, self.isStale) = (error, hasMore, isStale)
  }
  /// Chip label, marking stale selections as "(changed)".
  public var label: String {
    if let selected { return isStale ? "\(selected.name) (changed)" : selected.name }
    if isLoading { return "Loading profiles\u{2026}" }
    if error != nil { return "Profiles unavailable" }
    return profiles.isEmpty ? "No profiles available" : "Choose profile"
  }
}
/// The profile picker's actions.
public struct SandboxProfilesActions {
  /// Choose a profile.
  public var select: @MainActor (SandboxProfileOption) -> Void
  /// Search matching profiles.
  public var search:
    (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)?
  /// Retry loading profiles after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Creates profile picker actions.
  public init(
    select: @escaping @MainActor (SandboxProfileOption) -> Void,
    search: (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)? = nil,
    retry: (@MainActor () -> Void)? = nil
  ) { (self.select, self.search, self.retry) = (select, search, retry) }
}
nonisolated extension SandboxOperation {
  /// Stable action identifier passed to ``SandboxStatusActions/perform``.
  public var identifier: String { self == .wake ? "wake" : "stop" }
}
/// A session's managed sandbox status for the titlebar control and panel.
nonisolated public struct SandboxStatusState: Hashable, Sendable {
  /// Small status mark on the control icon.
  public enum Mark: String, Hashable, Sendable, CaseIterable {
    case progress, running, resting, attention, failed
    private static let labels: [Self: String] = [
      .progress: "In progress", .running: "Running", .resting: "At rest", .attention: "Needs you",
      .failed: "Failed",
    ]
    private static let fromPhase: [SandboxPhase: Self] = [
      .launching: .progress, .waking: .progress, .actionRequired: .attention, .failed: .failed,
      .running: .running,
    ]
    /// The mark for a core sandbox phase.
    public init(_ phase: SandboxPhase) { self = Self.fromPhase[phase] ?? .resting }
    /// Accessibility label for the mark.
    public var label: String { Self.labels[self] ?? "At rest" }
  }
  /// Whether the server reports a component as connected.
  public enum Link: String, Hashable, Sendable {
    case online, offline, unreported
    // swiftlint:disable discouraged_optional_boolean
    /// Creates a link from an optional online flag.
    public init(_ isOnline: Bool?) {
      self = isOnline == true ? .online : isOnline == false ? .offline : .unreported
    }
    // swiftlint:enable discouraged_optional_boolean
    /// Human-readable label for the link state.
    public var label: String {
      self == .online ? "Online" : self == .offline ? "Offline" : "Not reported"
    }
  }
  /// One operation offered for the sandbox.
  public struct Operation: Hashable, Sendable, Identifiable {
    /// Operation identifier passed to ``SandboxStatusActions/perform``.
    public var id: String
    /// Button title.
    public var title: String
    /// Tooltip description.
    public var help: String
    /// Why the operation does not apply now; `nil` when available.
    public var unavailableReason: String?
    /// Whether the operation interrupts running work.
    public var isDestructive: Bool
    /// Creates an operation.
    public init(
      id: String, title: String, help: String = "", unavailableReason: String? = nil,
      isDestructive: Bool = false
    ) {
      (self.id, self.title, self.help) = (id, title, help)
      (self.unavailableReason, self.isDestructive) = (unavailableReason, isDestructive)
    }
    /// Creates an operation from the core's ``SandboxOperationState``.
    public init(_ core: SandboxOperationState) {
      self.init(
        id: core.operation.identifier, title: core.title, help: core.help,
        unavailableReason: core.unavailableReason, isDestructive: core.isDestructive)
    }
  }
  /// Status mark on the icon.
  public var mark: Mark
  /// Provider display name.
  public var title: String
  /// Launch profile name.
  public var profile: String?
  /// Short state summary.
  public var summary: String
  /// Next-step hint when transitioning.
  public var hint: String?
  /// User action details when waiting on input.
  public var details: String?
  /// Launch failure message.
  public var error: String?
  /// Sandbox host connection state.
  public var host = Link.unreported
  /// Agent runner connection state.
  public var runner = Link.unreported
  /// Whether a turn is currently running.
  public var isTurnRunning = false
  /// Supported sandbox operations.
  public var operations: [Operation]
  /// Creates sandbox status state.
  public init(mark: Mark, title: String, summary: String, operations: [Operation] = []) {
    (self.mark, self.title, self.summary, self.operations) = (mark, title, summary, operations)
  }
  /// Creates state directly from the core's ``OmnigentCoreFFI/SandboxState``.
  public init(_ core: OmnigentCoreFFI.SandboxState, isTurnRunning: Bool = false) {
    self.init(
      mark: Mark(core.phase), title: core.title, summary: core.summary,
      operations: core.operations.map(Operation.init))
    (profile, hint, details, error) = (core.profile, core.hint, core.details, core.error)
    (host, runner) = (Link(core.hostOnline), Link(core.runnerOnline))
    self.isTurnRunning = isTurnRunning
  }
  /// Summary text, adding an ellipsis while in progress.
  public var statusLine: String { mark == .progress ? "\(summary)\u{2026}" : summary }
}
/// Actions for the sandbox status panel.
public struct SandboxStatusActions {
  /// Runs a sandbox operation by id, returning an error message or `nil` on success.
  public var perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)?
  /// Creates sandbox status actions.
  public init(perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)? = nil) {
    self.perform = perform
  }
}
