import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A mounted composer keeps the same form and draft as the surrounding window refreshes.
final class NewSessionLifecycle: NSObject {
  let form: NewSessionForm
  let draft = NativeValue.local("")
  let preferences = NativeValue.local(StoredComposerPreferences.stored())
  weak var page: PageAdapterContent<NewSessionContainer>?
  var previousDraft = ""
  var creation: CreationStore?
  var harnessSetup: HarnessSetupStore?
  var customAgents: CustomAgentsStore?
  var launch: LaunchCompletionsStore?
  var hostSheet: NativeSheet?

  private var preferenceReader: ComposerPreferencesReader?
  private lazy var alwaysUseWorktree = StoredPreference(
    GitPreferences.alwaysUseWorktreeKey, default: false, store: form.preferences)
  private var waitingForSignIn = false
  private var priorWorktreeDefault = false
  private var priorWorktrees: CreationLoad<[HostWorktree]>?
  private var priorCatalog: CreationLoad<OmnigentCoreFFI.CreationCatalog>?
  private var phase: OmnigentStores.CreationPhase = .editing

  init(form: NewSessionForm) {
    self.form = form
    super.init()
    #if os(macOS)
      let active = NSApplication.didBecomeActiveNotification
    #else
      let active = UIApplication.didBecomeActiveNotification
    #endif
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshServices), name: active, object: nil)
  }

  deinit { NotificationCenter.default.removeObserver(self) }

  func attach(
    _ page: PageAdapterContent<NewSessionContainer>, creation: CreationStore,
    connection: ConnectionStore
  ) {
    self.page = page
    self.creation = creation
    phase = creation.phase
    priorCatalog = creation.catalog
    customAgents = connection.customAgents()
    launch = connection.launchCompletions()
    form.sandboxes = connection.sandboxes()
    preferenceReader = ComposerPreferencesReader(
      preferences: preferences, defaults: page.context.settingsDefaults)
  }

  func detach() {
    waitingForSignIn = false
    hostSheet?.dismiss()
    hostSheet = nil
    creation?.composingProject = nil
    creation = nil
    preferenceReader = nil
    priorWorktrees = nil
    page = nil
  }

  func refresh(
    _ creation: CreationStore, connection: ConnectionStore,
    in page: PageAdapterContent<NewSessionContainer>
  ) {
    if priorCatalog != creation.catalog {
      priorCatalog = creation.catalog
      form.enforceNestedPolicy(creation)
    }
    let project = form.nested == nil ? form.project : nil
    if creation.composingProject != project { creation.composingProject = project }
    if let next = creation.pendingProject, form.nested == nil {
      creation.pendingProject = nil
      Task { await form.applyProject(next, creation) }
    }
    if priorWorktrees != creation.worktrees || priorWorktreeDefault != alwaysUseWorktree.value {
      priorWorktrees = creation.worktrees
      priorWorktreeDefault = alwaysUseWorktree.value
      form.seedWorktree(creation)
    }
    let list = connection.sessionList
    page.load("host", key: form.needsHost(creation)) { [form] in
      await form.waitForHost(creation)
    }
    page.load("folder", key: form.folderSeedTrigger(creation, list: list)) { [form] in
      await form.seedFolder(creation, list: list)
    }
    let request = form.skillsRequest(creation)
    page.load("skills", key: request) { [launch] in
      await launch?.loadSkills(request.target, unavailable: request.unavailable)
    }
    guard form.isSandbox, let sandboxes = form.sandboxes else { return }
    page.load("sandbox", key: form.sandbox.provider ?? "") { [form] in
      await form.sandbox.load(creation.catalog.value, sandboxes: sandboxes)
      await form.defaultSandboxProfile(creation.catalog.value)
    }
    page.load("profile", key: form.sandboxProfileCheck(creation)) { [form] in
      await form.sandbox.checkChosenProfile(creation.catalog.value, sandboxes: sandboxes)
    }
  }

  func handleCompletion(
    _ creation: CreationStore, list: SessionListStore,
    opened: @MainActor (String) -> Void, unfinished: (@MainActor (String) -> Void)?
  ) {
    guard phase != creation.phase else { return }
    phase = creation.phase
    if case .failed = phase {
      form.nestedCreateFailed(creation)
      if form.isSandbox { Task { await form.reloadSandboxChoices(creation) } }
    }
    guard case .created(let sessionID, let firstMessageError) = phase else { return }
    form.nestedCreated(sessionID, creation)
    form.fileInLabelProject(sessionID, list: list)
    guard firstMessageError == nil || unfinished != nil else { return }
    creation.reset()
    form.name = ""
    if firstMessageError == nil { opened(sessionID) } else { unfinished?(sessionID) }
  }

  /// Sign-in completes outside the app. Read the registry once on return.
  func signIn(_ url: URL) {
    waitingForSignIn = true
    page?.context.openURL(url)
  }

  @objc private func refreshServices() {
    guard waitingForSignIn else { return }
    waitingForSignIn = false
    Task { [creation] in await creation?.loadMcpServices() }
  }
}
