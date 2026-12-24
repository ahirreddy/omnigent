public import Observation
public import OmnigentCoreFFI

/// One project's Project settings sheet.
@Observable
public final class ProjectSettingsStore {
  /// The project; a label-only one gains an id when saved.
  public private(set) var project: ProjectSummary
  /// The stored defaults.
  public private(set) var settings: CreationLoad<ProjectSettings> = .idle
  /// Hosts and agents.
  public private(set) var catalog: CreationLoad<CreationCatalog> = .idle
  /// The chosen agent's models on the chosen (or first online) host.
  public private(set) var models: CreationLoad<[ModelChoice]> = .idle
  /// Saving now.
  public private(set) var isSaving = false
  /// Why the last save failed.
  public private(set) var saveError: CoreError?

  private let core: ClientCore
  private var modelsGeneration = 0

  init(core: ClientCore, project: ProjectSummary) {
    self.core = core
    self.project = project
  }

  /// Loads the stored defaults and the catalog.
  public func load() async {
    settings = .loading
    catalog = .loading
    settings = await .fetch { try await core.projectSettings(project: project) }
    catalog = await .fetch { try await core.creationCatalog() }
  }

  /// Loads `agentID`'s models on `hostID`; a newer request supersedes an older one.
  public func loadModels(agentID: String?, hostID: String?) async {
    guard let agentID, let hostID else {
      modelsGeneration += 1
      models = .idle
      return
    }
    await loadSlot(on: self, \.models, generation: \.modelsGeneration) {
      try await core.creationModels(agentId: agentID, hostId: hostID)
    }
  }

  /// Saves `settings`, keeping any other stored keys.
  public func save(_ settings: ProjectSettings, alwaysUseWorktree: Bool) async -> Bool {
    guard case .loaded = self.settings else { return false }
    let saved = await performSaving(
      on: self, busy: \.isSaving, error: \.saveError, rejectIfBusy: true
    ) {
      try await core.saveProjectSettings(
        project: project, settings: settings, alwaysUseWorktree: alwaysUseWorktree)
    }
    guard let saved else { return false }
    project = saved
    return true
  }
}

extension ConnectionStore {
  /// A store for `project`'s Project settings sheet.
  public func projectSettings(_ project: ProjectSummary) -> ProjectSettingsStore? {
    core.map { ProjectSettingsStore(core: $0, project: project) }
  }
}

// MARK: - ProjectBoardPreviews

/// The opening sentences of each board card's last reply (the core's `boardReplyPreview`).
@Observable
public final class ProjectBoardPreviews {
  /// Each session's preview; `nil` when its newest items hold no reply.
  public private(set) var previews: [String: String] = [:]
  /// Why a session's last read failed, until it reads again.
  public private(set) var errors: [String: CoreError] = [:]
  @ObservationIgnored private var stamps: [String: Int64] = [:]
  @ObservationIgnored private let core: ClientCore?

  /// Creates the store.
  public init(core: ClientCore?) { self.core = core }

  /// Reads `sessionID`'s preview unless it is working or was read for this `updatedAt` already.
  public func load(_ sessionID: String, updatedAt: Int64, isWorking: Bool) async {
    guard !isWorking, stamps[sessionID] != updatedAt, let core else { return }
    stamps[sessionID] = updatedAt
    do {
      let preview = try await core.boardReplyPreview(sessionId: sessionID)
      if previews[sessionID] != preview { previews[sessionID] = preview }
      if errors[sessionID] != nil { errors[sessionID] = nil }
    } catch {
      errors[sessionID] = coreError(error)
      // Read again on the next look.
      stamps[sessionID] = nil
    }
  }
}
