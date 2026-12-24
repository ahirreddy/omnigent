import Foundation
public import Observation
public import OmnigentCoreFFI

/// Omni Advisor on one server, as the web's `useProactiveAgentSettings` and its admin controls.
@Observable
public final class AdvisorStore {
  /// The caller's settings; a failed refresh keeps the ones read before.
  public private(set) var settings: CreationLoad<AdvisorSettingsRecord> = .idle
  /// A switch change is in flight.
  public private(set) var isSavingSwitch = false
  /// The last switch change the server refused.
  public private(set) var switchError: CoreError?
  /// The prompt every user's runs follow (admins).
  public private(set) var prompt: CreationLoad<AdvisorPromptRecord> = .idle
  /// A prompt save is in flight.
  public private(set) var isSavingPrompt = false
  /// The last prompt save the server refused.
  public private(set) var promptError: CoreError?
  /// Run now is in flight.
  public private(set) var isRunning = false
  /// What the last Run now did.
  public private(set) var runs: AdvisorRunsRecord?
  /// Why the last Run now failed.
  public private(set) var runError: CoreError?

  private let core: ClientCore
  @ObservationIgnored var refreshItems: @MainActor () async -> Void = {}
  private var settingsReads = 0

  init(core: ClientCore) { self.core = core }

  /// The advisor's items show in the Inbox: the settings say it runs for the caller.
  public var isOn: Bool { settings.value?.enabled == true }

  func reset() {
    settingsReads += 1
    settings = .idle
    isSavingSwitch = false
    switchError = nil
    prompt = .idle
    isSavingPrompt = false
    promptError = nil
    isRunning = false
    runs = nil
    runError = nil
  }

  /// Reads the caller's settings.
  public func loadSettings() async {
    await loadSlot(
      on: self, \.settings, options: [.keepExisting, .keepOnError], generation: \.settingsReads
    ) { try await core.advisorSettings() }
  }

  /// Turns the advisor on or off for the caller or, for an admin, the workspace.
  @discardableResult
  public func setEnabled(_ scope: AdvisorScopeRecord, _ enabled: Bool) async -> Bool {
    let saved = await performSaving(on: self, busy: \.isSavingSwitch, error: \.switchError) {
      try await core.setAdvisorEnabled(scope: scope, enabled: enabled)
    }
    guard let saved else { return false }
    settingsReads += 1
    settings = .loaded(saved)
    await refreshItems()
    return true
  }

  /// Reads the advisor's prompt (admins).
  public func loadPrompt() async {
    await loadSlot(on: self, \.prompt, options: .keepExisting) { try await core.advisorPrompt() }
  }

  /// Saves the prompt for every user; `nil` restores the built-in one.
  public func savePrompt(_ text: String?) async -> AdvisorPromptRecord? {
    let saved = await performSaving(on: self, busy: \.isSavingPrompt, error: \.promptError) {
      try await core.saveAdvisorPrompt(prompt: text)
    }
    if let saved { prompt = .loaded(saved) }
    return saved
  }

  /// Starts runs now for the users typed in `text` (commas or spaces; `*` is everyone).
  public func run(_ text: String) async {
    let users = advisorRunUsers(text: text)
    guard !users.isEmpty else { return }
    runs = nil
    runs = await performSaving(on: self, busy: \.isRunning, error: \.runError) {
      try await core.runAdvisor(users: users)
    }
  }
}
