import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Identifies the session and host the user selected before a runtime sheet opens.
public struct SandboxRuntimeTarget: Sendable {
  /// Session selected when the sheet opened.
  public let sessionID: String
  /// Signed-in account that owns the session.
  public let accountID: String
  /// Expected host, verified again on confirmation.
  public let hostID: String
}

extension NativeViewContext {
  /// A locally installed provider and its runtime sheet.
  public typealias ManageSandbox = (
    provider: String, present: @MainActor @Sendable (SandboxRuntimeTarget) async -> String?
  )

  /// Available on Macs with local process support and a sandbox CLI.
  public var manageSandbox: ManageSandbox? {
    get { self[SandboxKey.self] }
    set { self[SandboxKey.self] = newValue }
  }

  private enum SandboxKey: NativeContextKey {
    static let defaultValue: ManageSandbox? = nil
  }
}

/// The open session's managed sandbox for the titlebar's status control, and its launch for the
/// lines that would otherwise call a launching session disconnected. The rules are the core's
/// (`sandboxState`); this maps what the conversation reports into them and back out.
enum SandboxAdapter {
  /// The sandbox of the session `store` shows, `nil` for a session without one, for a child
  /// session (it runs under its parent's) and until the header loads.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - environment: Where a session on a host runs, as the host list says.
  /// - Returns: The state.
  static func state(
    _ store: ConversationStore, environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxStatusState? {
    guard let header = store.header, let settings = header.settings, settings.parentId == nil,
      settings.sideChatSourceId == nil
    else { return nil }
    let isRunning = header.status == .running
    let signals = SandboxSignals(
      launch: header.sandboxLaunch, profile: settings.sandboxProfile,
      hostSandbox: hostSandbox(settings.hostId.flatMap(environment)), hostId: settings.hostId,
      hostOnline: settings.hostOnline, runnerOnline: settings.runnerOnline,
      hostResumable: settings.hostResumable, turnActive: isRunning,
      canEdit: !header.readOnly && !header.archived,
      // Owners hold level 4 or above; an unshared session reports no level.
      isOwner: header.permissionLevel.map { $0 >= 4 } ?? true)
    guard let sandbox = sandboxState(signals: signals) else { return nil }
    var state = SandboxStatusState(
      mark: mark(sandbox.phase), title: sandbox.title, summary: sandbox.summary,
      operations: sandbox.operations.map(operation))
    state.profile = sandbox.profile
    state.hint = sandbox.hint
    state.details = sandbox.details
    state.error = sandbox.error
    state.host = link(sandbox.hostOnline)
    state.runner = link(sandbox.runnerOnline)
    state.isTurnRunning = isRunning
    return state
  }

  /// The listed session's sandbox phase. A child inherits its top-level session's sandbox.
  static func phase(
    _ session: OmnigentCoreFFI.SessionSummary, environments: [String: SessionEnvironment],
    lookup: (String) -> OmnigentCoreFFI.SessionSummary?
  ) -> SandboxPhase? {
    guard let top = familyTop(session, lookup: lookup), let configuration = top.configuration
    else { return nil }
    let signals = SandboxSignals(
      launch: configuration.sandboxLaunch, profile: nil,
      hostSandbox: hostSandbox(configuration.hostId.flatMap { environments[$0] }),
      hostId: configuration.hostId, hostOnline: configuration.hostOnline,
      runnerOnline: configuration.runnerOnline, hostResumable: configuration.hostResumable,
      // Only the phase is read, and permissions do not change it.
      turnActive: top.status != .idle, canEdit: false, isOwner: false)
    return sandboxState(signals: signals)?.phase
  }

  /// The session at the top of `session`'s parent chain; `nil` when a parent is not listed.
  static func familyTop(
    _ session: OmnigentCoreFFI.SessionSummary,
    lookup: (String) -> OmnigentCoreFFI.SessionSummary?
  ) -> OmnigentCoreFFI.SessionSummary? {
    var current = session
    // A bound on the chain, so a parent loop cannot hang the sidebar.
    for _ in 0..<16 {
      guard let parentID = current.configuration?.parentId, !parentID.isEmpty else {
        return current
      }
      guard let parent = lookup(parentID) else { return nil }
      current = parent
    }
    return nil
  }

  /// Whether a sandbox in `phase` is launching, waking or up (its agent asleep included).
  static func isAlive(_ phase: SandboxPhase) -> Bool {
    switch phase {
    case .launching, .actionRequired, .waking, .running, .agentAsleep: true
    case .failed, .asleep, .offline, .unknown: false
    }
  }

  /// The mark a phase shows on the control's icon.
  static func mark(_ phase: SandboxPhase) -> SandboxStatusState.Mark {
    switch phase {
    case .launching, .waking: .progress
    case .actionRequired: .attention
    case .failed: .failed
    case .running: .running
    case .agentAsleep, .asleep, .offline, .unknown: .resting
    }
  }

  // swiftlint:disable:next discouraged_optional_boolean
  static func link(_ isOnline: Bool?) -> SandboxStatusState.Link {
    switch isOnline {
    case true?: .online
    case false?: .offline
    case nil: .unreported
    }
  }

  static func operation(_ state: SandboxOperationState) -> SandboxStatusState.Operation {
    SandboxStatusState.Operation(
      id: operationID(state.operation), title: state.title, help: state.help,
      unavailableReason: state.unavailableReason, isDestructive: state.isDestructive)
  }

  static func operationID(_ operation: SandboxOperation) -> String {
    switch operation {
    case .wake: "wake"
    case .stop: "stop"
    }
  }

  static let runtime = SandboxStatusState.Operation(
    id: "sandbox-runtime", title: "Sandbox runtime…",
    help: "Check Long Running availability or keep this Sandbox awake for 24 hours.")

  /// Older sessions can have a managed host without a saved profile.
  static func runtimeTarget(
    _ store: ConversationStore, accountID: String?, expectedProvider: String,
    environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxRuntimeTarget? {
    guard let accountID, let header = store.header, header.permissionLevel == 4,
      !header.readOnly, !header.archived, let settings = header.settings,
      settings.parentId == nil, settings.sideChatSourceId == nil,
      let hostID = settings.hostId, !hostID.isEmpty
    else { return nil }
    let provider = settings.sandboxProfile?.provider ?? header.sandboxLaunch?.provider
    guard
      provider == expectedProvider
        || (provider == nil
          && hostSandbox(environment(hostID))?.lowercased() == "\(expectedProvider) sandbox")
    else { return nil }
    return SandboxRuntimeTarget(sessionID: store.sessionID, accountID: accountID, hostID: hostID)
  }

  /// The panel's buttons over `store`: one request each, and why the server refused.
  static func actions(
    _ store: ConversationStore, manage: (@MainActor () async -> String?)? = nil
  ) -> SandboxStatusActions {
    SandboxStatusActions { id in
      if id == runtime.id, let manage { return await manage() }
      guard id == operationID(.stop) || id == operationID(.wake) else {
        return "This action is no longer available."
      }
      do throws(CoreError) {
        let operation = id == operationID(.stop) ? SandboxOperation.stop : .wake
        let outcome = try await store.performSandboxOperation(operation)
        // Nothing was woken, which the user who pressed Wake should hear.
        return outcome == .alreadyRunning ? "The agent is already connected." : nil
      } catch {
        return error.message
      }
    }
  }

  /// A host's sandbox name in the host list, `nil` for a machine and for an unlisted host.
  static func hostSandbox(_ environment: SessionEnvironment?) -> String? {
    if case .sandbox(let label) = environment { return label }
    return nil
  }

  /// Where an unfinished launch stands, `nil` without one and once it is ready.
  static func launchNote(_ launch: SandboxLaunch?) -> SandboxLaunchNote? {
    guard let launch, launch.stage != .ready else { return nil }
    let label = sandboxLaunchLabel(stage: launch.stage)
    switch launch.stage {
    case .failed: return SandboxLaunchNote(label: label, standing: .failed, note: launch.error)
    case .actionRequired:
      return SandboxLaunchNote(label: label, standing: .waiting, note: launch.details)
    default: return SandboxLaunchNote(label: label)
    }
  }
}

extension ConversationContainer {
  var manageRuntime: (@MainActor () async -> String?)? {
    guard let manage = context.manageSandbox,
      let target = SandboxAdapter.runtimeTarget(
        conversation, accountID: server?.accountId, expectedProvider: manage.provider,
        environment: hostEnvironment)
    else { return nil }
    return { await manage.present(target) }
  }

  /// What the sandbox panel's buttons do for this conversation.
  var sandboxActions: SandboxStatusActions {
    SandboxAdapter.actions(conversation, manage: manageRuntime)
  }
}
