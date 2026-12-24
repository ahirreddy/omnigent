import Foundation
public import Observation
public import OmnigentCoreFFI

/// Progress of an unfinished sandbox launch.
public typealias SandboxLaunchNote = OmnigentCoreFFI.SandboxLaunch
/// Sandbox repository/branch validation problem.
public typealias HostMoveRepoProblem = OmnigentCoreFFI.SandboxRepoProblem
nonisolated extension SandboxLaunch {
  /// Whether the launch is progressing, waiting on the user, or failed.
  public enum Standing: Hashable, Sendable {
    case progress
    case waiting
    case failed
  }
  /// Human-readable stage label.
  public var label: String { sandboxLaunchLabel(stage: stage) }
  /// Launch standing derived from ``stage``.
  public var standing: Standing {
    switch stage {
    case .failed: .failed
    case .actionRequired: .waiting
    default: .progress
    }
  }
  /// Action details or failure reason.
  public var note: String? {
    switch stage {
    case .failed: error
    case .actionRequired: details
    default: nil
    }
  }
  /// Stage label with ellipsis while progressing, or note when waiting/failed.
  public var line: String {
    if standing == .progress { return "\(label)\u{2026}" }
    guard let note, !note.isEmpty else { return label }
    return "\(label): \(note)"
  }
}
/// Session liveness derived from runner, host, and sandbox signals.
nonisolated public enum SessionLiveness: Hashable, Sendable {
  case launching(SandboxLaunchNote)
  case online
  case starting
  case asleep
  case hostOffline(isOwner: Bool)
  case stranded
  case unknown
  /// Signals feeding liveness derivation, backed by ``SandboxSignals``.
  @dynamicMemberLookup
  public struct Signals: Hashable, Sendable, CoreRecordWrapping {
    /// Core runner, host, and launch signals.
    public var sandbox: SandboxSignals
    /// Whether this is a sub-agent session.
    public var isSubagent = false
    /// Core key path for dynamic member lookup.
    public static var coreKeyPath: WritableKeyPath<Self, SandboxSignals> { \.sandbox }
    /// Bound host id.
    public var hostID: String? { sandbox.hostId }
    /// Whether the host is a resumable managed host.
    public var hostResumable: Bool {
      get { sandbox.hostResumable ?? false }
      set { sandbox.hostResumable = newValue }
    }
    var isTurnActive: Bool {
      get { sandbox.turnActive }
      set { sandbox.turnActive = newValue }
    }
    /// Creates signals from ``SandboxSignals``.
    public init(sandbox: SandboxSignals, isSubagent: Bool = false) {
      (self.sandbox, self.isSubagent) = (sandbox, isSubagent)
    }
  }
  /// Derives liveness using the first matching rule of the truth table.
  public static func derive(_ signals: Signals) -> Self {
    if let launch = signals.launch, launch.stage != .ready, launch.standing != .failed {
      return .launching(launch)
    }
    if signals.runnerOnline == true { return .online }
    let hasHost = !(signals.hostID ?? "").isEmpty
    if hasHost, signals.hostOnline == false {
      if signals.hostResumable { return signals.isTurnActive ? .starting : .asleep }
      return .hostOffline(isOwner: signals.isOwner)
    }
    guard signals.runnerOnline == false else { return .unknown }
    if signals.hostOnline == true || signals.isSubagent {
      return signals.isTurnActive ? .starting : .asleep
    }
    return hasHost ? .unknown : .stranded
  }
  var isUnreachable: Bool {
    switch self {
    case .hostOffline, .stranded: true
    default: false
    }
  }
}
/// Composer liveness line and reconnect sheet copy.
nonisolated public struct SessionLivenessNotice: Hashable, Sendable {
  /// Session liveness state.
  public var liveness: SessionLiveness
  /// CLI command to reconnect from the host machine, if applicable.
  public var command: String?
  /// Failed sandbox launch overriding the disconnect title and message.
  public var failedLaunch: SandboxLaunchNote?
  /// Creates a liveness notice.
  public init(
    liveness: SessionLiveness, sessionID: String, serverURL: String, wrapper: String?,
    harness: String?
  ) {
    self.liveness = liveness
    command =
      switch liveness {
      case .hostOffline(let isOwner): isOwner ? Self.hostCommand(serverURL: serverURL) : nil
      case .stranded:
        Self.resumeCommand(
          sessionID: sessionID, serverURL: serverURL,
          agent: Self.nativeAgent(wrapper: wrapper, harness: harness))
      default: nil
      }
  }
  /// Passive status line under the composer, or `nil` when online or unreachable.
  public var line: String? {
    if let failedLaunch, !liveness.isUnreachable { return failedLaunch.line }
    return switch liveness {
    case .launching(let launch): launch.line
    case .starting: "Connecting\u{2026}"
    case .asleep: "Agent is asleep \u{2014} send a message to reconnect"
    default: nil
    }
  }
  /// Reconnect sheet title.
  public var title: String {
    if let failedLaunch { return failedLaunch.label }
    if case .hostOffline = liveness { return "Host is offline" }
    return "Agent disconnected"
  }
  /// User-facing recovery advice, prefixed by any failed sandbox launch.
  public var message: String {
    let advice =
      switch liveness {
      case .hostOffline(isOwner: true):
        "This session\u{2019}s host is offline. Run the command below from the host machine to reconnect."
      case .hostOffline(isOwner: false):
        "This session\u{2019}s host is offline. Only its owner can reconnect it. Fork the session to continue in a copy you own."
      default:
        "Run the command below from the machine where you started this session to reconnect."
      }
    return failedLaunch.map { "\($0.line). \(advice)" } ?? advice
  }
  static let nativeAgents = [
    "claude", "codex", "opencode", "devin", "cursor", "pi", "kiro", "antigravity", "goose",
    "qwen", "kimi", "hermes",
  ]
  static func nativeAgent(wrapper: String?, harness: String?) -> String? {
    if let wrapper {
      if wrapper == "claude-code-native-ui" { return "claude" }
      if let agent = nativeAgents.first(where: { "\($0)-native-ui" == wrapper }) { return agent }
    }
    guard let harness else { return nil }
    if harness == "agy-native" || harness == "native-agy" { return "antigravity" }
    return nativeAgents.first { harness == "\($0)-native" || harness == "native-\($0)" }
  }
  static func hostCommand(serverURL: String) -> String {
    "omnigent host \\\n  --server \(quoted(serverURL))"
  }
  static func resumeCommand(sessionID: String, serverURL: String, agent: String?) -> String {
    let verb = agent.map { "omnigent \($0)" } ?? "omnigent run path/to/agent.yaml"
    return "\(verb) \\\n  --resume \(quoted(sessionID)) \\\n  --server \(quoted(serverURL))"
  }
  static func quoted(_ argument: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@%+=,"))
    if !argument.isEmpty, argument.unicodeScalars.allSatisfy(safe.contains) { return argument }
    return "'\(argument.replacingOccurrences(of: "'", with: "'\\''"))'"
  }
}
/// Actions offered by the reconnect sheet and liveness row.
public struct SessionLivenessActions {
  /// Re-check session liveness.
  public var checkAgain: (@MainActor () -> Void)?
  /// Open the fork sheet.
  public var fork: (@MainActor () -> Void)?
  /// Switch Host sheet route.
  public var switchHost: HostMoveRoute?
  /// Resume on a Machine sheet route.
  public var resume: HostMoveRoute?
  /// Reconnect this Mac's host, returning an optional status message.
  public var reconnectThisMachine: (@MainActor () async -> String?)?
  /// Shared sheet presenter owned by the conversation.
  public var sheets: SessionLivenessSheets?
  /// Creates liveness actions.
  public init(checkAgain: (@MainActor () -> Void)? = nil, fork: (@MainActor () -> Void)? = nil) {
    (self.checkAgain, self.fork) = (checkAgain, fork)
  }
}
/// Route opening a Switch Host or Resume on a Machine sheet.
public struct HostMoveRoute {
  /// Sheet mode.
  public var kind: HostMoveKind
  /// Sheet data and submit actions.
  public var actions: HostMoveActions
  /// Creates a host-move route.
  public init(kind: HostMoveKind, actions: HostMoveActions) {
    (self.kind, self.actions) = (kind, actions)
  }
}
/// Active sheet presented from the liveness row.
nonisolated public enum SessionLivenessSheet: String, Hashable, Sendable, Identifiable {
  case reconnect
  case switchHost
  case resume
  /// Stable identifier.
  public var id: String { rawValue }
}
/// Observable presenter tracking which liveness sheet is open.
@MainActor
@Observable
public final class SessionLivenessSheets {
  /// Currently shown sheet, if any.
  public var shown: SessionLivenessSheet? {
    didSet { if shown == nil { sendsDraftOnResume = false } }
  }
  /// Whether sending should proceed once Resume on a Machine succeeds.
  @ObservationIgnored public var sendsDraftOnResume = false
  /// Creates a presenter with no sheet open.
  public init() {}
}

// MARK: - HostMove
/// Host or new-sandbox destination offered in Switch Host and Resume sheets.
nonisolated public struct HostMoveTarget: Hashable, Sendable, Identifiable {
  /// Host id or synthetic sandbox row id.
  public var id: String
  /// Display name.
  public var name: String
  /// Whether the target is online and available.
  public var isOnline: Bool
  /// Sandbox provider id; `nil` for a host machine.
  public var sandboxProvider: String?
  /// Creates a host move target.
  public init(id: String, name: String, isOnline: Bool, sandboxProvider: String? = nil) {
    (self.id, self.name, self.isOnline) = (id, name, isOnline)
    self.sandboxProvider = sandboxProvider
  }
  /// Creates a new-sandbox destination row.
  public static func sandbox(_ provider: String, name: String) -> Self {
    Self(id: "__sandbox__:\(provider)", name: name, isOnline: true, sandboxProvider: provider)
  }
}
/// New sandbox parameters selected in Switch Host.
nonisolated public struct HostMoveSandbox: Hashable, Sendable {
  /// Sandbox provider id.
  public var provider: String
  /// Repository URL to clone, or blank.
  public var repository: String
  /// Branch name, or blank for default.
  public var branch: String
  /// Creates a sandbox selection.
  public init(provider: String, repository: String, branch: String) {
    (self.provider, self.repository, self.branch) = (provider, repository, branch)
  }
}
nonisolated extension SandboxRepoProblem {
  /// Whether the problem applies to the Branch field rather than Repository.
  public var isBranch: Bool { field == .branch }
  /// Creates a problem targeting either Branch or Repository.
  public init(isBranch: Bool, message: String) {
    self.init(field: isBranch ? .branch : .repository, message: message)
  }
}
/// Mode for the host-move sheet.
nonisolated public enum HostMoveKind: Hashable, Sendable {
  case switchHost(currentHostID: String?)
  case resume(preferredHostID: String?, workspace: String?)
}
/// User selection submitted from the host-move sheet.
nonisolated public struct HostMoveChoice: Hashable, Sendable {
  /// Chosen host id.
  public var hostID: String
  /// Absolute workspace directory path.
  public var workspace: String
  /// Optional new worktree branch name (Resume only).
  public var branch = ""
  /// Optional base branch for the new worktree.
  public var baseBranch = ""
  /// New sandbox choice replacing host selection (Switch Host only).
  public var sandbox: HostMoveSandbox?
  /// Creates a host move choice.
  public init(hostID: String, workspace: String) {
    (self.hostID, self.workspace) = (hostID, workspace)
  }
}
/// Outcome of a Switch Host or Resume request.
nonisolated public enum HostMoveOutcome: Hashable, Sendable {
  case moved
  case failed(String)
  case stranded(String)
  case unconfirmed(String)
}
/// Main-actor callbacks powering Switch Host and Resume sheets.
public struct HostMoveActions {
  /// Load available host targets.
  public var loadHosts: @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>
  /// Fetch a host's home directory.
  public var home: @MainActor (_ hostID: String) async -> String?
  /// Browse a directory on a host (`nil` for home).
  public var browse:
    @MainActor (_ hostID: String, _ path: String?) async -> Result<FolderListing, FolderBrowseError>
  /// Submit the move or resume choice.
  public var submit: @MainActor (HostMoveChoice) async -> HostMoveOutcome
  /// Validate sandbox repository and branch fields.
  public var sandboxProblem:
    @MainActor (_ repository: String, _ branch: String) -> HostMoveRepoProblem?
  /// Creates host move actions.
  public init(
    loadHosts: @escaping @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>,
    home: @escaping @MainActor (String) async -> String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    submit: @escaping @MainActor (HostMoveChoice) async -> HostMoveOutcome,
    sandboxProblem: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil }
  ) {
    (self.loadHosts, self.home, self.browse, self.submit) = (loadHosts, home, browse, submit)
    self.sandboxProblem = sandboxProblem
  }
}
/// Filtering, defaulting, copy, and path-resolution rules for Switch Host and Resume sheets.
nonisolated public enum HostMoveRules {
  /// Filters eligible online targets, placing new sandboxes first for Switch Host.
  public static func targets(_ hosts: [HostMoveTarget], kind: HostMoveKind, stranded: Bool)
    -> [HostMoveTarget]
  {
    let offered = hosts.filter { host in
      guard host.isOnline else { return false }
      guard case .switchHost(let current) = kind else { return host.sandboxProvider == nil }
      return stranded || host.id != current
    }
    return offered.filter { $0.sandboxProvider != nil }
      + offered.filter { $0.sandboxProvider == nil }
  }
  static func defaultHost(_ targets: [HostMoveTarget], kind: HostMoveKind) -> String? {
    if case .resume(let preferred?, _) = kind, targets.contains(where: { $0.id == preferred }) {
      return preferred
    }
    return (targets.first { $0.sandboxProvider == nil } ?? targets.first)?.id
  }
  /// Sheet subtitle describing the operation.
  public static func description(_ kind: HostMoveKind, offersSandbox: Bool) -> String {
    guard case .switchHost = kind else {
      return "This session isn\u{2019}t running on any machine. Pick one of your machines and a "
        + "directory to continue the conversation against your files."
    }
    return offersSandbox
      ? "Move this session to another connected machine or a new sandbox."
      : "Move this session to another connected machine."
  }
  static func noTargets(_ kind: HostMoveKind) -> String {
    guard case .switchHost = kind else {
      return "None of your machines are online. Start one with `omnigent host` from your "
        + "terminal, then reopen this sheet."
    }
    return "No other hosts are online. Connect one with `omnigent host` and try again."
  }
  /// Resolves an absolute or `~`-prefixed path against `home`, stripping trailing slashes.
  public static func resolvedWorkspace(_ typed: String, home: String?) -> String? {
    guard let trimmed = typed.trimmedNonEmpty else { return nil }
    if trimmed.hasPrefix("/") { return stripped(trimmed) }
    guard let home, trimmed == "~" || trimmed.hasPrefix("~/") else { return nil }
    let rest = trimmed.dropFirst(trimmed == "~" ? 1 : 2)
    let base = stripped(home)
    return rest.isEmpty ? base : stripped(base == "/" ? "/\(rest)" : "\(base)/\(rest)")
  }
  private static func stripped(_ path: String) -> String {
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }
}

// MARK: - ExecutionContext
// swiftlint:disable discouraged_optional_boolean
/// Execution context displayed in the composer footer row.
nonisolated public struct ExecutionContext: Hashable, Sendable {
  /// Agent display name.
  public var agent: String?
  /// Harness identifier for glyph rendering.
  public var harness: String?
  /// Execution host display name.
  public var host: String?
  /// Cloud sandbox or local/remote machine.
  public var hostKind: ComposerHost.Kind
  /// Tri-state host reachability (`nil` means unreported).
  public var isHostOnline: Bool?
  /// Server display name.
  public var server: String?
  /// Working directory path.
  public var directory: String?
  /// Git branch name.
  public var branch: String?
  /// Sandbox description line.
  public var sandbox: String?
  /// Reason execution is currently unavailable.
  public var unavailableReason: String?
  /// Creates an execution context.
  public init(
    agent: String? = nil, harness: String? = nil, host: String? = nil,
    hostKind: ComposerHost.Kind = .machine, isHostOnline: Bool? = nil, server: String? = nil,
    directory: String? = nil, branch: String? = nil, sandbox: String? = nil,
    unavailableReason: String? = nil
  ) {
    (self.agent, self.harness, self.host, self.hostKind) = (agent, harness, host, hostKind)
    (self.isHostOnline, self.server, self.directory) = (isHostOnline, server, directory)
    (self.branch, self.sandbox, self.unavailableReason) = (branch, sandbox, unavailableReason)
  }
  /// Last path component of ``directory``.
  public var repository: String? {
    guard let directory = directory?.trimmedNonEmpty else { return nil }
    let name = URL(filePath: directory).lastPathComponent
    return name.isEmpty || name == "/" ? directory : name
  }
  /// Formatted `repository / branch` label, or either component alone.
  public var workspace: String? {
    let parts = [repository, branch?.trimmedNonEmpty].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: " / ")
  }
  /// Joined `agent · host · workspace` summary line.
  public func summary() -> String {
    let parts = [agent?.trimmedNonEmpty, host?.trimmedNonEmpty, workspace].compactMap(\.self)
    return parts.isEmpty ? "Execution context" : parts.joined(separator: " \u{00B7} ")
  }
  /// Server display name, showing "This Mac" for loopback addresses on macOS.
  public static func serverDisplayName(name: String?, baseURL: String?) -> String {
    serverDisplayName(name: name, baseURL: baseURL, loopbackName: thisMachine)
  }
  static func serverDisplayName(name: String?, baseURL: String?, loopbackName: String?) -> String {
    if let name = name?.trimmedNonEmpty, !isLoopback(name) { return name }
    guard let baseURL, let components = URLComponents(string: baseURL),
      let host = components.host?.trimmedNonEmpty
    else { return name?.trimmedNonEmpty.map { loopbackName ?? $0 } ?? "Connected server" }
    if isLoopback(host), let loopbackName { return loopbackName }
    return components.port.map { "\(host):\($0)" } ?? host
  }
  /// Host display name, showing "This Mac" for loopback addresses on macOS.
  public static func hostDisplayName(_ name: String?) -> String? {
    guard let name = name?.trimmedNonEmpty else { return nil }
    return isLoopback(name) ? (thisMachine ?? name) : name
  }
  static func isLoopback(_ host: String) -> Bool {
    let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if bare == "localhost" || bare.hasSuffix(".localhost") || bare == "::1" || bare == "0.0.0.0" {
      return true
    }
    let octets = bare.split(separator: ".", omittingEmptySubsequences: false)
    return octets.count == 4 && octets.first == "127"
      && octets.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
  }
  private static var thisMachine: String? {
    #if os(macOS)
      "This Mac"
    #else
      nil
    #endif
  }
}
// swiftlint:enable discouraged_optional_boolean
