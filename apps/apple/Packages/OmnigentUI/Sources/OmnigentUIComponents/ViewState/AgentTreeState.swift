import CoreGraphics
public import Foundation
public import OmnigentCoreFFI

typealias AgentTreeActivity = OmnigentCoreFFI.AgentActivity
typealias AgentTreeRole = OmnigentCoreFFI.AgentRole
nonisolated extension AgentActivity: @retroactive CaseIterable {
  /// All activity cases in display order.
  public static let allCases: [Self] = [
    .launching, .working, .needsYou, .done, .failed, .disconnected, .idle, .other,
  ]
  var rawValue: String {
    pick("launching", "working", "needs_you", "done", "failed", "disconnected", "idle", "other")
  }
  var title: String { rawValue.replacingOccurrences(of: "_", with: " ").sentenceCased }
  var isTallied: Bool { self != .done && self != .idle && self != .other }
  init?(rawValue: String) {
    guard let match = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
    self = match
  }
}
nonisolated extension AgentRole: @retroactive CaseIterable {
  /// All agent role cases.
  public static let allCases: [Self] = [
    .explore, .research, .plan, .review, .test, .docs, .code, .generic,
  ]
  var systemImage: String {
    pick(
      "magnifyingglass", "book", "safari", "doc.text.magnifyingglass", "flask", "doc.text",
      "chevron.left.forwardslash.chevron.right", "cpu")
  }
}
/// One agent node in the spawn tree, wrapping ``AgentNode`` with an optional cost tag.
@dynamicMemberLookup
nonisolated public struct AgentTreeNode: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  var core: AgentNode
  var costLabel: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, AgentNode> { \.core }
  /// Session id.
  public var id: String { core.sessionId }
  var parentID: String? { core.parentId }
  var depth: Int { Int(core.depth) }
  var childCount: Int { Int(core.childCount) }
  /// Creates a node from ``AgentNode``.
  public init(_ core: AgentNode, costLabel: String? = nil) {
    (self.core, self.costLabel) = (core, costLabel)
  }
  var knownHarness: HarnessAppearance? {
    core.harness.map(HarnessAppearance.init(harness:)).flatMap {
      $0.identifier == "fallback" ? nil : $0
    }
  }
  var accessibilityLabel: String {
    [core.name, knownHarness.flatMap { $0.label == core.name ? nil : $0.label }, core.statusLabel]
      .joinedNonNil(", ")
  }
  var statusHelp: String { "\(core.statusLabel)\(core.statusDetail.map { ": \($0)" } ?? "")" }
}
/// Agents tab spawn tree state.
nonisolated public struct AgentTreeState: Hashable, Sendable {
  var nodes: [AgentTreeNode]
  var currentID: String
  var isLoading: Bool
  var errorMessage: String?
  /// Creates agent tree state.
  public init(
    nodes: [AgentTreeNode], currentID: String, isLoading: Bool = false, errorMessage: String? = nil
  ) {
    (self.nodes, self.currentID, self.isLoading) = (nodes, currentID, isLoading)
    self.errorMessage = errorMessage
  }
  func visible(collapsed: Set<String>) -> [AgentTreeNode] {
    var hidden = Set<String>()
    return nodes.filter { node in
      let hide = node.parentID.map { hidden.contains($0) || collapsed.contains($0) } == true
      if hide { hidden.insert(node.id) }
      return !hide
    }
  }
}
/// Actions for the Agents tab.
public struct AgentTreeActions {
  var open: (@MainActor (String) -> Void)?
  var refresh: (@MainActor () -> Void)?
  /// Creates agent tree actions.
  public init(open: (@MainActor (String) -> Void)? = nil, refresh: (@MainActor () -> Void)? = nil) {
    (self.open, self.refresh) = (open, refresh)
  }
}
nonisolated enum AgentTreeLayout {
  static let nodeSize = CGSize(width: 180, height: 64)
  static func layout(_ nodes: [AgentTreeNode]) -> (centers: [String: CGPoint], size: CGSize) {
    guard let root = nodes.first else { return ([:], .zero) }
    let (gapX, gapY): (CGFloat, CGFloat) = (32, 36)
    var (childrenOf, seen): ([String: [String]], Set<String>) = ([:], [root.id])
    for node in nodes.dropFirst() {
      if let parent = node.parentID, seen.contains(parent), seen.insert(node.id).inserted {
        childrenOf[parent, default: []].append(node.id)
      }
    }
    func span(_ items: [String], _ measure: (String) -> CGFloat) -> CGFloat {
      items.reduce(0) { $0 + measure($1) } + CGFloat(max(items.count - 1, 0)) * gapX
    }
    var widths: [String: CGFloat] = [:]
    func width(_ id: String) -> CGFloat {
      widths[id] = max(nodeSize.width, span(childrenOf[id] ?? [], width))
      return widths[id] ?? nodeSize.width
    }
    let totalWidth = width(root.id)
    var (centers, bottom): ([String: CGPoint], CGFloat) = ([:], 0)
    func place(_ id: String, center centerX: CGFloat, top: CGFloat) {
      centers[id] = CGPoint(x: centerX, y: top + nodeSize.height / 2)
      bottom = max(bottom, top + nodeSize.height)
      let children = childrenOf[id] ?? []
      var left = centerX - span(children) { widths[$0] ?? 0 } / 2
      for child in children {
        let childWidth = widths[child] ?? nodeSize.width
        place(child, center: left + childWidth / 2, top: top + nodeSize.height + gapY)
        left += childWidth + gapX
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
    let (layout, box, pad) = (AgentTreeLayout.layout(nodes), AgentTreeLayout.nodeSize, CGFloat(24))
    size = CGSize(width: layout.size.width + 2 * pad, height: layout.size.height + 2 * pad)
    let rects = layout.centers.mapValues {
      CGRect(
        origin: CGPoint(x: $0.x + pad - box.width / 2, y: $0.y + pad - box.height / 2), size: box)
    }
    frames = rects
    edges = nodes.enumerated().compactMap { index, node in
      guard let parent = node.parentID, let from = rects[parent], let to = rects[node.id]
      else { return nil }
      let start = CGPoint(x: from.midX, y: from.maxY)
      let (end, path) = (CGPoint(x: to.midX, y: to.minY), CGMutablePath())
      let midY = (start.y + end.y) / 2
      path.move(to: start)
      path.addCurve(
        to: end, control1: CGPoint(x: start.x, y: midY), control2: CGPoint(x: end.x, y: midY))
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
    static let (minimum, maximum): (CGFloat, CGFloat) = (0.4, 2)
    static func larger(_ scale: CGFloat) -> CGFloat { min(scale * 1.25, maximum) }
    static func smaller(_ scale: CGFloat) -> CGFloat { max(scale / 1.25, minimum) }
  }
}
/// One sub-agent derived from a parent's `child-<id>` section.
nonisolated public struct SubagentChild: Hashable, Sendable, Identifiable {
  /// Child session id.
  public var id: String
  var sectionID: String
  var title: String
  var agent: String?
  var goal: String?
  var activity: String?
  var error: String?
  var status: AgentActivity
  var statusLabel: String
  var startedAt: Date?
  init(
    id: String, sectionID: String? = nil, title: String, agent: String? = nil, goal: String? = nil,
    activity: String? = nil, error: String? = nil, status: AgentActivity,
    statusLabel: String? = nil, startedAt: Date? = nil
  ) {
    (self.id, self.sectionID, self.startedAt) = (id, sectionID ?? "child-\(id)", startedAt)
    (self.title, self.agent, self.goal, self.activity) = (title, agent, goal, activity)
    (self.error, self.status, self.statusLabel) = (error, status, statusLabel ?? status.title)
  }
  var name: String { goal ?? title }
  var composerSubtitle: String? { agent == name ? nil : agent }
  var composerShowsProgress: Bool { status == .launching || status == .working }
  var composerAccessibilityLabel: String { "\(name), \(statusLabel)" }
  var composerAccessibilityID: String { "composer-subagent-\(id)" }
  var composerStatusTint: ThemeColor {
    [.needsYou: .attention, .failed: .failure][status] ?? .secondary
  }
}
/// Parent session's sub-agents derived from `child-<id>` sections.
nonisolated public struct SubagentGroup: Hashable, Sendable {
  var children: [SubagentChild]
  /// Children tallied in the composer's sub-agent indicator.
  public var tally: [SubagentChild] { children.filter(\.status.isTallied) }
  static func context(for card: DecisionCard, in state: ConversationViewState) -> String? {
    guard card.isMirrored else { return nil }
    let name =
      card.requesterName
      ?? state.sections.first { $0.id.hasPrefix("child-") && $0.sessionId == card.targetSessionId }?
      .title
    return ["Subagent", name].joinedNonNil()
  }
}
nonisolated extension SubagentGroup {
  /// Extracts children from `state`'s `child-<id>` sections; `nil` when empty.
  public init?(state: ConversationViewState) {
    let children: [SubagentChild] = state.sections.compactMap { section in
      guard section.id.hasPrefix("child-"), let id = section.sessionId else { return nil }
      let detail = { (key: String) in section.details.first { $0.id == key }?.text.nilIfEmpty }
      let waiting = state.decisions.contains {
        $0.isMirrored && $0.targetSessionId == id && !state.phase(of: $0).isAnswered
      }
      let activity =
        waiting ? .needsYou : (detail("state").flatMap(AgentActivity.init(rawValue:)) ?? .idle)
      return SubagentChild(
        id: id, sectionID: section.id, title: section.title, agent: detail("agent"),
        goal: detail("goal"), activity: detail("activity"), error: detail("error"),
        status: activity,
        statusLabel: waiting || section.summary.isEmpty ? activity.title : section.summary,
        startedAt: detail("started").flatMap(TimeInterval.init).map(
          Date.init(timeIntervalSince1970:)))
    }
    guard !children.isEmpty else { return nil }
    self.init(children: children)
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
  var settings: Settings
  var isSavingSwitch: Bool
  var switchError: String?
  var prompt: Prompt?
  var isSavingPrompt: Bool
  var promptError: String?
  var isRunning: Bool
  var runSummary: String?
  var runError: String?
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
    var title: String { self == .read ? "Read" : "Edit" }
  }
  /// Stable grant identifier.
  public var id: String
  /// User email or group name.
  public var principal: String
  var role: Role
  /// Creates a share grant.
  public init(id: String, principal: String, role: Role) {
    (self.id, self.principal, self.role) = (id, principal, role)
  }
}
/// Share sheet view state.
nonisolated public struct ShareViewState: Hashable, Sendable {
  var generalAccessOptions: [String]
  var generalAccess: String
  /// Whether view-access users can browse workspace files.
  public var workspaceFiles: Bool
  var grants: [ShareGrant]
  var link: URL?
  /// Mobile QR code session URL.
  public var mobileLink: URL?
  var isSaving: Bool
  var errorMessage: String?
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
  var setGeneralAccess: (@MainActor (String) -> Void)?
  /// Toggle workspace file browsing.
  public var setWorkspaceFiles: (@MainActor (Bool) -> Void)?
  var addGrant: (@MainActor (String, ShareGrant.Role) -> Void)?
  var setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)?
  var removeGrant: (@MainActor (ShareGrant) -> Void)?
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
    case session, anotherDirectory
    case fromMessage(rowID: String)
  }
  /// Stable dialog identifier.
  public var id: String
  var kind: Kind
  var agents: [CreationAgent]
  var agentID: String
  var directory: String
  var recentDirectories: [String]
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
  /// Whether the fork request is currently running.
  public var isForking: Bool
  /// Fork failure message, if any.
  public var errorMessage: String?
  var startUnavailableReason: String?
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
    if choices.isSandbox {
      guard kind != .anotherDirectory, options.offersSandbox
      else { return "Choose an available host." }
      if options.isCheckingBranches { return "Checking current branches…" }
      return options.sandboxProblem
        ?? (options.modelSelection.map { $0 != choices.selection } == true
          || options.isLoadingModels
          ? "Loading models…" : options.modelProblem)
    }
    guard let id = choices.hostID else {
      return startUnavailableReason ?? "Choose a host to continue on."
    }
    guard let host = options.hosts.first(where: { $0.id == id }) else {
      return (options.hosts.isEmpty ? startUnavailableReason : nil) ?? "Choose an available host."
    }
    if let reason = host.unavailableReason { return reason }
    guard let path = choices.directory.trimmedNonEmpty else { return "Choose a working directory." }
    return HostMoveRules.resolvedWorkspace(path, home: "/") == nil || path.contains("\0")
      ? "Enter an absolute directory or a path under ~/." : nil
  }
  /// Dialog heading for the current fork kind.
  public var title: String {
    kind == .session
      ? "Clone session"
      : kind == .anotherDirectory ? "Continue in another directory" : "Fork from this response"
  }
  var verb: String { kind == .session ? "Clone" : kind == .anotherDirectory ? "Continue" : "Fork" }
  var initialChoices: ForkChoices {
    var choices = ForkChoices(agentID: agentID, directory: directory, start: needsDestination)
    guard needsDestination else { return choices }
    choices.hostID = options.sourceHostID
    let available = options.hosts.first { $0.unavailableReason == nil }
    let same = options.sandboxes.first {
      $0.provider != nil && $0.provider == options.sourceSandboxProvider
    }
    if options.offersSandbox, kind != .anotherDirectory, same != nil || available == nil {
      choices.selectHost(nil, sandbox: true, provider: (same ?? options.sandboxes.first)?.provider)
    } else if let host = available ?? options.hosts.first {
      choices.selectHost(host.id)
    }
    return choices
  }
}
/// Actions for the fork dialog.
public struct ForkActions {
  /// Notify when the sheet disappears to release active requests.
  public var disappeared: (@MainActor () -> Void)?
  /// Submit the user's fork choices.
  public var forkWith: @MainActor (ForkChoices) -> Void
  /// Notify when destination or agent selection changes to reload models.
  public var selectionChanged: (@MainActor (ForkSelection) -> Void)?
  /// Notify when a sandbox provider is chosen to load profiles and repositories.
  public var sandboxSelected: (@MainActor (String?) -> Void)?
  /// Sandbox repository picker actions.
  public var repositories: SandboxRepositoriesActions?
  /// Sandbox profile picker actions.
  public var profiles: SandboxProfilesActions?
  /// Browse a directory on a host (`nil` path for home).
  public var browse:
    (@MainActor (String?, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Dismiss the fork sheet without forking.
  public var cancel: @MainActor () -> Void
  /// Creates fork actions.
  public init(
    forkWith: @escaping @MainActor (ForkChoices) -> Void,
    selectionChanged: (@MainActor (ForkSelection) -> Void)? = nil,
    cancel: @escaping @MainActor () -> Void
  ) { (self.forkWith, self.selectionChanged, self.cancel) = (forkWith, selectionChanged, cancel) }
}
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
  var hosts: [ForkHost]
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
  var models: [ModelOption]
  var approvalModes: [String: [ApprovalModeOption]]
  /// Harness display names keyed by agent id.
  public var harnessNames: [String: String] = [:]
  /// Creates fork options.
  public init(
    hosts: [ForkHost] = [], offersSandbox: Bool = false, sandboxes: [ForkSandboxOption] = [],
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
  /// Model-catalog key derived from the current destination and agent selection.
  public var selection: ForkSelection {
    ForkSelection(
      agentID: agentID, hostID: isSandbox ? nil : hostID, isSandbox: isSandbox,
      provider: isSandbox ? sandboxProvider : nil)
  }
  mutating func selectHost(_ id: String?, sandbox: Bool = false, provider: String? = nil) {
    guard hostID != id || isSandbox != sandbox || sandboxProvider != provider else { return }
    (isSandbox, sandboxProvider, hostID, model) = (sandbox, provider, id, nil)
    (effort, directory, branch) = (nil, "", "")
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
typealias GithubRepoOption = OmnigentCoreFFI.GithubRepo
/// A server-defined sandbox profile.
public typealias SandboxProfileOption = OmnigentCoreFFI.SandboxProfile
nonisolated extension SandboxRepo: @retroactive Identifiable {
  /// The repository URL.
  public var id: String { url }
  init(url: String) { self.init(url: url, branch: "") }
}
nonisolated extension GithubRepo: @retroactive Identifiable {
  /// The full `owner/name` identifier.
  public var id: String { fullName }
  var cloneURL: String { cloneUrl }
  init(fullName: String, cloneURL: String, defaultBranch: String?, isPrivate: Bool) {
    self.init(
      fullName: fullName, cloneUrl: cloneURL, defaultBranch: defaultBranch, isPrivate: isPrivate)
  }
}
/// The sandbox repository picker state.
nonisolated public struct SandboxRepositoriesState: Hashable, Sendable {
  var repos: [SandboxRepoChoice]
  /// Maximum number of repositories allowed.
  public var maxRepos: Int
  var githubRepos: [GithubRepo]
  var githubTruncated: Bool
  /// Why GitHub repositories could not be read.
  public var githubError: String?
  var branches: [String: [String]]
  /// Notes about a repository's branch, by URL.
  public var notes: [String: String]
  var problem: String?
  /// Creates repository picker state.
  public init(
    repos: [SandboxRepoChoice] = [], maxRepos: Int = 1, githubRepos: [GithubRepo] = [],
    githubTruncated: Bool = false, githubError: String? = nil, branches: [String: [String]] = [:],
    notes: [String: String] = [:], problem: String? = nil
  ) {
    (self.repos, self.maxRepos, self.githubRepos) = (repos, maxRepos, githubRepos)
    (self.githubTruncated, self.githubError) = (githubTruncated, githubError)
    (self.branches, self.notes, self.problem) = (branches, notes, problem)
  }
  func label(name: (String) -> String) -> String {
    repos.isEmpty
      ? "No repository" : repos.count == 1 ? name(repos[0].url) : "\(repos.count) repositories"
  }
}
/// The repository picker's actions.
public struct SandboxRepositoriesActions {
  var setRepos: @MainActor ([SandboxRepoChoice]) -> Void
  var urlProblem: @MainActor (String, [SandboxRepoChoice]) -> String?
  var branchProblem: @MainActor (String, String) -> String?
  var repoName: @MainActor (String) -> String
  var isSameRepo: @MainActor (String, String) -> Bool
  var loadBranches: (@MainActor (String) -> Void)?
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
  init(id: String, name: String, description: String = "", revision: String) {
    self.init(id: id, name: name, description: description, provider: "", revision: revision)
  }
}
/// The sandbox profile picker state.
nonisolated public struct SandboxProfilesState: Hashable, Sendable {
  public var profiles: [SandboxProfileOption]
  var selected: SandboxProfileOption?
  var isLoading: Bool
  var error: String?
  var hasMore: Bool
  var isStale: Bool
  /// Creates profile picker state.
  public init(
    profiles: [SandboxProfileOption] = [], selected: SandboxProfileOption? = nil,
    isLoading: Bool = false, error: String? = nil, hasMore: Bool = false, isStale: Bool = false
  ) {
    (self.profiles, self.selected, self.isLoading) = (profiles, selected, isLoading)
    (self.error, self.hasMore, self.isStale) = (error, hasMore, isStale)
  }
  var label: String {
    if let selected { return isStale ? "\(selected.name) (changed)" : selected.name }
    if isLoading { return "Loading profiles\u{2026}" }
    return error != nil
      ? "Profiles unavailable" : profiles.isEmpty ? "No profiles available" : "Choose profile"
  }
}
/// The profile picker's actions.
public struct SandboxProfilesActions {
  var select: @MainActor (SandboxProfileOption) -> Void
  var search: (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)?
  var retry: (@MainActor () -> Void)?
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
  enum Mark: String, Hashable, Sendable, CaseIterable {
    case progress, running, resting, attention, failed
    init(_ phase: SandboxPhase) {
      self =
        [
          .launching: .progress, .waking: .progress, .actionRequired: .attention, .failed: .failed,
          .running: .running,
        ][phase] ?? .resting
    }
    var label: String { pick("In progress", "Running", "At rest", "Needs you", "Failed") }
  }
  enum Link: String, Hashable, Sendable, CaseIterable {
    case online, offline, unreported
    // swiftlint:disable discouraged_optional_boolean
    init(_ online: Bool?) { self = online.map { $0 ? .online : .offline } ?? .unreported }
    // swiftlint:enable discouraged_optional_boolean
    var label: String { pick("Online", "Offline", "Not reported") }
  }
  /// One operation offered for the sandbox.
  public struct Operation: Hashable, Sendable, Identifiable {
    /// Operation identifier passed to ``SandboxStatusActions/perform``.
    public var id: String
    var title: String
    var help: String
    var unavailableReason: String?
    var isDestructive: Bool
    /// Creates an operation.
    public init(
      id: String, title: String, help: String = "", unavailableReason: String? = nil,
      isDestructive: Bool = false
    ) {
      (self.id, self.title, self.help) = (id, title, help)
      (self.unavailableReason, self.isDestructive) = (unavailableReason, isDestructive)
    }
    init(_ core: SandboxOperationState) {
      self.init(
        id: core.operation.identifier, title: core.title, help: core.help,
        unavailableReason: core.unavailableReason, isDestructive: core.isDestructive)
    }
  }
  var mark: Mark
  var title: String
  var profile: String?
  var summary: String
  var hint: String?
  var details: String?
  var error: String?
  var host = Link.unreported
  var runner = Link.unreported
  var isTurnRunning = false
  /// Supported sandbox operations.
  public var operations: [Operation]
  init(mark: Mark, title: String, summary: String, operations: [Operation] = []) {
    (self.mark, self.title, self.summary, self.operations) = (mark, title, summary, operations)
  }
  /// Creates state directly from the core's ``OmnigentCoreFFI/SandboxState``.
  public init(_ core: OmnigentCoreFFI.SandboxState, isTurnRunning: Bool = false) {
    self.init(
      mark: Mark(core.phase), title: core.title, summary: core.summary,
      operations: core.operations.map(Operation.init))
    (profile, hint, details) = (core.profile, core.hint, core.details)
    (error, host, runner) = (core.error, Link(core.hostOnline), Link(core.runnerOnline))
    self.isTurnRunning = isTurnRunning
  }
  var statusLine: String { mark == .progress ? "\(summary)\u{2026}" : summary }
}
/// Actions for the sandbox status panel.
public struct SandboxStatusActions {
  var perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)?
  /// Creates sandbox status actions.
  public init(perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)? = nil) {
    self.perform = perform
  }
}
