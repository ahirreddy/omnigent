import Foundation
public import Observation
public import OmnigentCoreFFI

/// Where an unfinished sandbox launch stands, for the lines that would otherwise call its
/// session disconnected (the core's `SandboxLaunch`).
public typealias SandboxLaunchNote = OmnigentCoreFFI.SandboxLaunch

nonisolated extension SandboxLaunch {
  /// Whether the launch moves, waits or stopped.
  public enum Standing: Hashable, Sendable {
    /// A stage is under way.
    case progress
    /// The launch waits on the user.
    case waiting
    /// The launch failed.
    case failed
  }

  /// The stage in words, for example "Cloning repository" or "Sandbox launch failed".
  public var label: String { sandboxLaunchLabel(stage: stage) }

  /// Whether it moves, waits or stopped.
  public var standing: Standing {
    switch stage {
    case .failed: .failed
    case .actionRequired: .waiting
    default: .progress
    }
  }

  /// What the user must do, or why it failed.
  public var note: String? {
    switch stage {
    case .failed: error
    case .actionRequired: details
    default: nil
    }
  }

  /// The label, followed by an ellipsis while it moves or by the note when there is one.
  public var line: String {
    if standing == .progress { return "\(label)\u{2026}" }
    guard let note, !note.isEmpty else { return label }
    return "\(label): \(note)"
  }
}

/// Whether the open session's agent can take a message now, from the runner and host signals
/// (the web's `useSessionLiveness`). Each case has one affordance: nothing, a passive
/// "Connecting…", a quiet asleep line, or a reconnect row with the reconnect sheet.
nonisolated public enum SessionLiveness: Hashable, Sendable {
  /// The session's managed sandbox is launching or waits on the user: there is nothing to
  /// reconnect yet, and the line says where the launch stands.
  case launching(SandboxLaunchNote)
  /// The runner is connected.
  case online
  /// A just-sent turn is waking the runner or a resumable host.
  case starting
  /// The runner is down but its host (or resumable managed host) wakes it on the next message.
  case asleep
  /// The session's host is offline and only its owner can bring it back.
  case hostOffline(isOwner: Bool)
  /// No host is bound and the runner is down: it is restarted from the machine that ran it.
  case stranded
  /// Liveness is not reported yet; treated as online.
  case unknown

  // swiftlint:disable discouraged_optional_boolean
  /// What liveness is derived from, backed by the core's ``SandboxSignals``.
  public struct Signals: Hashable, Sendable {
    /// Core runner, host and launch signals.
    public var sandbox: SandboxSignals
    /// A sub-agent session, which recovers through its parent.
    public var isSubagent = false

    /// The runner tunnel is registered; `nil` until reported.
    public var runnerOnline: Bool? {
      get { sandbox.runnerOnline }
      set { sandbox.runnerOnline = newValue }
    }
    /// The host tunnel is up; `nil` until reported.
    public var hostOnline: Bool? {
      get { sandbox.hostOnline }
      set { sandbox.hostOnline = newValue }
    }
    /// The bound host.
    public var hostID: String? {
      get { sandbox.hostId }
      set { sandbox.hostId = newValue }
    }
    /// The host is a managed host the server wakes on the next message.
    public var hostResumable: Bool {
      get { sandbox.hostResumable ?? false }
      set { sandbox.hostResumable = newValue }
    }
    /// A turn is running or waiting to start.
    public var isTurnActive: Bool {
      get { sandbox.turnActive }
      set { sandbox.turnActive = newValue }
    }
    /// The viewer owns the session.
    public var isOwner: Bool {
      get { sandbox.isOwner }
      set { sandbox.isOwner = newValue }
    }
    /// The sandbox launch that has not finished. Until it fails it speaks before the host and
    /// the runner; a failed one leaves the session as they report it.
    public var launch: SandboxLaunchNote? {
      get { sandbox.launch }
      set { sandbox.launch = newValue }
    }

    /// Creates signals from the core's ``SandboxSignals``.
    public init(sandbox: SandboxSignals, isSubagent: Bool = false) {
      self.sandbox = sandbox
      self.isSubagent = isSubagent
    }

    /// Creates the signals; the rest default to an idle, owned, top-level session.
    public init(runnerOnline: Bool?, hostOnline: Bool?, hostID: String?) {
      self.sandbox = SandboxSignals(
        launch: nil, profile: nil, hostSandbox: nil, hostId: hostID, hostOnline: hostOnline,
        runnerOnline: runnerOnline, hostResumable: false, turnActive: false, canEdit: true,
        isOwner: true)
    }
  }
  // swiftlint:enable discouraged_optional_boolean

  /// The session's liveness, the first matching rule of the web's truth table.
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

  /// The host is gone or the agent is stranded: the user has to act.
  public var isUnreachable: Bool {
    switch self {
    case .hostOffline, .stranded: true
    default: false
    }
  }
}

/// The liveness line under the composer and, for an unreachable session, what the reconnect
/// sheet shows (the web's `ReconnectSessionDialog`).
nonisolated public struct SessionLivenessNotice: Hashable, Sendable {
  /// The session's liveness.
  public var liveness: SessionLiveness
  /// The command the user runs on the machine, `nil` when they cannot reach it.
  public var command: String?
  /// The sandbox launch that failed: the title and the line name it instead of a disconnect.
  public var failedLaunch: SandboxLaunchNote?

  /// Creates the notice.
  public init(
    liveness: SessionLiveness, sessionID: String, serverURL: String, wrapper: String?,
    harness: String?
  ) {
    self.liveness = liveness
    switch liveness {
    case .hostOffline(let isOwner):
      command = isOwner ? Self.hostCommand(serverURL: serverURL) : nil
    case .stranded:
      command = Self.resumeCommand(
        sessionID: sessionID, serverURL: serverURL,
        agent: Self.nativeAgent(wrapper: wrapper, harness: harness))
    default:
      command = nil
    }
  }

  /// The launch, asleep or starting line, `nil` when the session is unreachable or online.
  public var line: String? {
    if let failedLaunch, !liveness.isUnreachable { return failedLaunch.line }
    return switch liveness {
    case .launching(let launch): launch.line
    case .starting: "Connecting\u{2026}"
    case .asleep: "Agent is asleep \u{2014} send a message to reconnect"
    default: nil
    }
  }

  /// "Host is offline" or "Agent disconnected", the web's titles, or the failed launch.
  public var title: String {
    if let failedLaunch { return failedLaunch.label }
    if case .hostOffline = liveness { return "Host is offline" }
    return "Agent disconnected"
  }

  /// What to do, in the user's terms, after why the launch failed when it did.
  public var message: String {
    guard let failedLaunch else { return advice }
    return "\(failedLaunch.line). \(advice)"
  }

  private var advice: String {
    switch liveness {
    case .hostOffline(isOwner: true):
      "This session\u{2019}s host is offline. Run the command below from the host machine to reconnect."
    case .hostOffline(isOwner: false):
      "This session\u{2019}s host is offline. Only its owner can reconnect it. Fork the session to continue in a copy you own."
    default:
      "Run the command below from the machine where you started this session to reconnect."
    }
  }

  /// The CLI verbs of the native terminal harnesses, which resume through their own verb.
  static let nativeAgents = [
    "claude", "codex", "opencode", "devin", "cursor", "pi", "kiro", "antigravity", "goose",
    "qwen", "kimi", "hermes",
  ]

  /// The native agent verb for a wrapper label (`codex-native-ui`, `claude-code-native-ui`)
  /// or, without one, a harness (`codex-native`, `native-pi`, `agy-native`).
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

  /// Single-quotes a shell argument unless it is plainly safe.
  static func quoted(_ argument: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@%+=,"))
    if !argument.isEmpty, argument.unicodeScalars.allSatisfy(safe.contains) { return argument }
    return "'\(argument.replacingOccurrences(of: "'", with: "'\\''"))'"
  }
}

/// What the reconnect sheet can do.
public struct SessionLivenessActions {
  /// Re-reads the session's liveness.
  public var checkAgain: (@MainActor () -> Void)?
  /// Opens the fork sheet, to continue in a copy.
  public var fork: (@MainActor () -> Void)?
  /// Moves the session to another online host (owners of a session whose host is offline).
  public var switchHost: HostMoveRoute?
  /// Starts a session bound to no host on one of the user's machines.
  public var resume: HostMoveRoute?
  /// Reconnects this Mac's own host, when the offline host is this Mac; returns a status line.
  public var reconnectThisMachine: (@MainActor () async -> String?)?
  /// Which sheet shows, kept by the conversation so a send can open Resume on a Machine;
  /// `nil` keeps it in the row.
  public var sheets: SessionLivenessSheets?

  /// Creates the actions.
  public init(checkAgain: (@MainActor () -> Void)? = nil, fork: (@MainActor () -> Void)? = nil) {
    self.checkAgain = checkAgain
    self.fork = fork
  }
}

/// A Switch Host or Resume on a Machine sheet the liveness row can open.
public struct HostMoveRoute {
  /// The sheet.
  public var kind: HostMoveKind
  /// What it reads and does.
  public var actions: HostMoveActions

  /// Creates a route.
  public init(kind: HostMoveKind, actions: HostMoveActions) {
    self.kind = kind
    self.actions = actions
  }
}

/// A sheet over the liveness row.
nonisolated public enum SessionLivenessSheet: String, Hashable, Sendable, Identifiable {
  /// How to reconnect.
  case reconnect
  /// Move to another host.
  case switchHost
  /// Start on one of the user's machines.
  case resume

  /// The case.
  public var id: String { rawValue }
}

/// The liveness row's open sheet.
@MainActor
@Observable
public final class SessionLivenessSheets {
  /// The sheet showing, if any.
  public var shown: SessionLivenessSheet? {
    didSet { if shown == nil { sendsDraftOnResume = false } }
  }
  /// A send opened Resume on a Machine: the draft goes once the session starts; closing the
  /// sheet keeps the draft unsent.
  @ObservationIgnored public var sendsDraftOnResume = false

  /// Creates the presenter with nothing showing.
  public init() {}
}

// MARK: - HostMove

/// A host the Switch Host and Resume on a Machine sheets list, or a new sandbox Switch Host can
/// move the session into.
nonisolated public struct HostMoveTarget: Hashable, Sendable, Identifiable {
  /// Host id; for a sandbox row, unique among the rows.
  public var id: String
  /// Display name: the host's, or "Modal Sandbox".
  public var name: String
  /// The host's tunnel is up; only online hosts take a runner. A sandbox row is always offered.
  public var isOnline: Bool
  /// The provider of a new sandbox; `nil` for a host.
  public var sandboxProvider: String?

  /// Creates a target.
  /// - Parameters:
  ///   - id: Host id.
  ///   - name: Display name.
  ///   - isOnline: Whether the host is online.
  ///   - sandboxProvider: The provider, for a new sandbox.
  public init(id: String, name: String, isOnline: Bool, sandboxProvider: String? = nil) {
    self.id = id
    self.name = name
    self.isOnline = isOnline
    self.sandboxProvider = sandboxProvider
  }

  /// A new sandbox of `provider`, as the web's `__sandbox__:<provider>` row.
  /// - Parameters:
  ///   - provider: The provider.
  ///   - name: "Modal Sandbox".
  /// - Returns: The row.
  public static func sandbox(_ provider: String, name: String) -> Self {
    Self(id: "__sandbox__:\(provider)", name: name, isOnline: true, sandboxProvider: provider)
  }
}

/// A new sandbox chosen in Switch Host: its provider and the repository it clones.
nonisolated public struct HostMoveSandbox: Hashable, Sendable {
  /// The provider.
  public var provider: String
  /// The repository URL; blank starts an empty sandbox.
  public var repository: String
  /// Its branch; blank for the default branch.
  public var branch: String

  /// Creates a choice.
  /// - Parameters:
  ///   - provider: The provider.
  ///   - repository: The repository URL.
  ///   - branch: The branch.
  public init(provider: String, repository: String, branch: String) {
    self.provider = provider
    self.repository = repository
    self.branch = branch
  }
}

/// Why a sandbox's repository and branch can't be sent, under the field it belongs to.
public typealias HostMoveRepoProblem = OmnigentCoreFFI.SandboxRepoProblem

nonisolated extension SandboxRepoProblem {
  /// It belongs under Branch, else under Repository.
  public var isBranch: Bool { field == .branch }

  /// Creates a problem.
  public init(isBranch: Bool, message: String) {
    self.init(field: isBranch ? .branch : .repository, message: message)
  }
}

/// Which sheet: moving a bound session to another host (the web's `SwitchHostDialog`), or
/// starting a session bound to no host (`ResumeWithDirectoryDialog`).
nonisolated public enum HostMoveKind: Hashable, Sendable {
  /// Switch Host, away from `currentHostID`.
  case switchHost(currentHostID: String?)
  /// Resume on a Machine, preferring the session's recorded host and directory.
  case resume(preferredHostID: String?, workspace: String?)
}

/// What the user chose in the sheet.
nonisolated public struct HostMoveChoice: Hashable, Sendable {
  /// The host.
  public var hostID: String
  /// The absolute directory.
  public var workspace: String
  /// A new worktree branch (Resume only); blank starts in the directory.
  public var branch = ""
  /// The new worktree's base branch; blank takes the current one.
  public var baseBranch = ""
  /// A new sandbox to move into instead of a host (Switch Host only).
  public var sandbox: HostMoveSandbox?

  /// Creates a choice.
  /// - Parameters:
  ///   - hostID: The host.
  ///   - workspace: The absolute directory.
  public init(hostID: String, workspace: String) {
    self.hostID = hostID
    self.workspace = workspace
  }
}

/// How a move went.
nonisolated public enum HostMoveOutcome: Hashable, Sendable {
  /// The runner is starting on the chosen host; the sheet closes.
  case moved
  /// Nothing moved; the message says why.
  case failed(String)
  /// The session left its old host but did not start on the new one, so it runs nowhere.
  case stranded(String)
  /// The session left its old host and the sandbox request failed, so whether it moved is not
  /// known.
  case unconfirmed(String)
}

/// What the sheets read and do. Each runs on the main actor.
public struct HostMoveActions {
  /// The server's hosts.
  public var loadHosts: @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>
  /// A host's home directory, the default when nothing better is known.
  public var home: @MainActor (_ hostID: String) async -> String?
  /// Reads a folder on a host for the folder browser (`nil` path: its home).
  public var browse:
    @MainActor (_ hostID: String, _ path: String?) async -> Result<
      FolderListing, FolderBrowseError
    >
  /// Moves or starts the session.
  public var submit: @MainActor (HostMoveChoice) async -> HostMoveOutcome
  /// Why a sandbox's repository and branch can't be sent; `nil` when they can.
  public var sandboxProblem:
    @MainActor (_ repository: String, _ branch: String) -> HostMoveRepoProblem?

  /// Creates actions.
  /// - Parameters:
  ///   - loadHosts: Read the hosts.
  ///   - home: Read a host's home.
  ///   - browse: Read a folder.
  ///   - submit: Move or start the session.
  ///   - sandboxProblem: Check a sandbox's repository and branch.
  public init(
    loadHosts: @escaping @MainActor () async -> Result<[HostMoveTarget], FolderBrowseError>,
    home: @escaping @MainActor (String) async -> String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    submit: @escaping @MainActor (HostMoveChoice) async -> HostMoveOutcome,
    sandboxProblem: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil }
  ) {
    self.loadHosts = loadHosts
    self.home = home
    self.browse = browse
    self.submit = submit
    self.sandboxProblem = sandboxProblem
  }
}

/// The sheets' rules, as the web's dialogs apply them.
nonisolated public enum HostMoveRules {
  /// The hosts the sheet offers: online ones, and for Switch Host not the session's own host,
  /// unless a half-finished switch left the session on none (`stranded`). Switch Host's new
  /// sandboxes come first, as on the web; Resume offers none.
  /// - Parameters:
  ///   - hosts: The server's hosts and Switch Host's sandbox rows.
  ///   - kind: The sheet.
  ///   - stranded: A switch released the old host and failed to start on the new one.
  /// - Returns: The targets: sandboxes, then hosts in the server's order.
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

  /// The host selected on open: for Resume the session's own host when it is online, else the
  /// first host; a sandbox only when no host is online, as the web never defaults to one.
  public static func defaultHost(_ targets: [HostMoveTarget], kind: HostMoveKind) -> String? {
    if case .resume(let preferred?, _) = kind, targets.contains(where: { $0.id == preferred }) {
      return preferred
    }
    return (targets.first { $0.sandboxProvider == nil } ?? targets.first)?.id
  }

  /// What the sheet says it does.
  /// - Parameters:
  ///   - kind: The sheet.
  ///   - offersSandbox: Switch Host lists a new sandbox.
  /// - Returns: The description.
  public static func description(_ kind: HostMoveKind, offersSandbox: Bool) -> String {
    guard case .switchHost = kind else {
      return "This session isn\u{2019}t running on any machine. Pick one of your machines and a "
        + "directory to continue the conversation against your files."
    }
    return offersSandbox
      ? "Move this session to another connected machine or a new sandbox."
      : "Move this session to another connected machine."
  }

  /// What the sheet says when nothing can take the session.
  /// - Parameter kind: The sheet.
  /// - Returns: The note.
  public static func noTargets(_ kind: HostMoveKind) -> String {
    guard case .switchHost = kind else {
      return "None of your machines are online. Start one with `omnigent host` from your "
        + "terminal, then reopen this sheet."
    }
    return "No other hosts are online. Connect one with `omnigent host` and try again."
  }

  /// A typed directory as an absolute path: `/…` without trailing slashes, `~` and `~/…`
  /// against the host's `home`; `nil` for anything else or before the home is known (the
  /// server never expands `~`).
  public static func resolvedWorkspace(_ typed: String, home: String?) -> String? {
    let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("/") { return stripped(trimmed) }
    guard let home, trimmed == "~" || trimmed.hasPrefix("~/") else { return nil }
    let rest = trimmed.dropFirst(trimmed == "~" ? 1 : 2)
    let base = stripped(home)
    if rest.isEmpty { return base }
    return stripped(base == "/" ? "/\(rest)" : "\(base)/\(rest)")
  }

  private static func stripped(_ path: String) -> String {
    var path = path
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }
}

// MARK: - ExecutionContext

// `isHostOnline` mirrors the core's tri-state liveness: `nil` is "not reported", never offline.
// swiftlint:disable discouraged_optional_boolean

/// Where a session runs, for the composer's execution-context row:
/// `Codex · Mac Studio · omnigent / auth-refresh`, with the server, host, sandbox and directory
/// on demand.
nonisolated public struct ExecutionContext: Hashable, Sendable {
  /// The agent (harness) name, for example "Codex".
  public var agent: String?
  /// The harness id, for its glyph.
  public var harness: String?
  /// The execution host's display name.
  public var host: String?
  /// Cloud sandbox or one of the user's machines.
  public var hostKind: ComposerHost.Kind
  /// The host is online; `nil` when not reported.
  public var isHostOnline: Bool?
  /// The server's display name (see ``serverDisplayName(name:baseURL:)``).
  public var server: String?
  /// The working directory.
  public var directory: String?
  /// The git branch.
  public var branch: String?
  /// The sandbox the agent runs in, for example "None (runs on the host)".
  public var sandbox: String?
  /// Why nothing can run there now, shown before the first send.
  public var unavailableReason: String?

  /// Creates a context.
  /// - Parameters:
  ///   - agent: Agent name.
  ///   - harness: Harness id.
  ///   - host: Host display name.
  ///   - hostKind: Cloud or machine.
  ///   - isHostOnline: Host online.
  ///   - server: Server display name.
  ///   - directory: Working directory.
  ///   - branch: Git branch.
  ///   - sandbox: Sandbox description.
  ///   - unavailableReason: Why it cannot run.
  public init(
    agent: String? = nil, harness: String? = nil, host: String? = nil,
    hostKind: ComposerHost.Kind = .machine, isHostOnline: Bool? = nil, server: String? = nil,
    directory: String? = nil, branch: String? = nil, sandbox: String? = nil,
    unavailableReason: String? = nil
  ) {
    self.agent = agent
    self.harness = harness
    self.host = host
    self.hostKind = hostKind
    self.isHostOnline = isHostOnline
    self.server = server
    self.directory = directory
    self.branch = branch
    self.sandbox = sandbox
    self.unavailableReason = unavailableReason
  }

  /// The directory's last path component.
  public var repository: String? {
    guard let directory = Self.nonEmpty(directory) else { return nil }
    let name = URL(filePath: directory).lastPathComponent
    return name.isEmpty || name == "/" ? directory : name
  }

  /// `repository / branch`, either alone, or `nil`.
  public var workspace: String? {
    switch (repository, Self.nonEmpty(branch)) {
    case (let repository?, let branch?): "\(repository) / \(branch)"
    case (let repository?, nil): repository
    case (nil, let branch?): branch
    case (nil, nil): nil
    }
  }

  /// `agent · host · repository / branch`, skipping what is unknown.
  /// - Returns: The line.
  public func summary() -> String {
    let parts = [Self.nonEmpty(agent), Self.nonEmpty(host), workspace].compactMap(\.self)
    return parts.isEmpty ? "Execution context" : parts.joined(separator: " \u{00B7} ")
  }

  /// The server's name to show: the manifest's `server_name`, else the URL's host, and on the
  /// Mac never a loopback address ("This Mac").
  /// - Parameters:
  ///   - name: The manifest's display name.
  ///   - baseURL: The server's API root.
  /// - Returns: The name.
  public static func serverDisplayName(name: String?, baseURL: String?) -> String {
    serverDisplayName(name: name, baseURL: baseURL, loopbackName: thisMachine)
  }

  /// ``serverDisplayName(name:baseURL:)`` with this device's name for a loopback server, or
  /// `nil` to show its address.
  static func serverDisplayName(name: String?, baseURL: String?, loopbackName: String?) -> String {
    if let name = nonEmpty(name), !isLoopback(name) { return name }
    guard let baseURL, let components = URLComponents(string: baseURL),
      let host = nonEmpty(components.host)
    else { return nonEmpty(name).map { loopbackName ?? $0 } ?? "Connected server" }
    if isLoopback(host), let loopbackName { return loopbackName }
    return components.port.map { "\(host):\($0)" } ?? host
  }

  /// A host's name to show; on the Mac a loopback address reads "This Mac".
  /// - Parameter name: The reported name.
  /// - Returns: The name, or `nil` when empty.
  public static func hostDisplayName(_ name: String?) -> String? {
    guard let name = nonEmpty(name) else { return nil }
    if isLoopback(name), let thisMachine { return thisMachine }
    return name
  }

  /// `localhost`, `127.0.0.0/8`, `::1` or `0.0.0.0`, bracketed or not.
  static func isLoopback(_ host: String) -> Bool {
    let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if bare == "localhost" || bare.hasSuffix(".localhost") || bare == "::1" || bare == "0.0.0.0" {
      return true
    }
    let octets = bare.split(separator: ".", omittingEmptySubsequences: false)
    return octets.count == 4 && octets.first == "127"
      && octets.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
  }

  /// What a loopback address means here: this Mac. On iPhone and iPad a loopback server is
  /// rarely the device itself (the simulator reaches the Mac's), so its address shows instead.
  private static var thisMachine: String? {
    #if os(macOS)
      "This Mac"
    #else
      nil
    #endif
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
    else { return nil }
    return value
  }
}

// swiftlint:enable discouraged_optional_boolean
