import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

// MARK: - Harness Setup Flow

extension HarnessSetupSheet: PageContent {}
extension HarnessesSettingsSection: PageContent {}

struct HarnessSetupTarget: Identifiable, Hashable {
  let harness: String
  let hostID: String
  var id: String { "\(hostID)/\(harness)" }
}

private func storeHarnessCredential(
  _ choice: HarnessCredentialChoice, in store: HarnessSetupStore,
  harness: String, label: String, hostID: String
) {
  guard
    let input = HarnessSetupAdapter.credential(
      choice, harness: harness, detected: store.detected[hostID]?.value ?? [])
  else { return }
  Task { await store.storeCredential(input, harness: harness, label: label, hostID: hostID) }
}

private func harnessAuthHeader(
  _ title: String, spacing: CGFloat, in context: NativeViewContext,
  close: @escaping @MainActor () -> Void
) -> NativeStack {
  let top = NativeStack(.horizontal, spacing: spacing)
  top.append(ContentAction("Close", in: context, action: close).named("harness-auth-close"))
  top.append(context.formHeading(title), share: 1)
  return top
}

struct HarnessSetupContainer: PageAdapter {
  let store: HarnessSetupStore
  let target: HarnessSetupTarget
  let close: @MainActor () -> Void
  var local = NativeValue<HarnessFixStore?>.local(nil)
  var identity: AnyHashable { target }

  func render(in page: PageAdapterContent<Self>) {
    page.load("catalog", key: identity) {
      if store.catalog.value == nil { await store.load() }
    }
    if let signIn = local.value,
      let detail = store.detail(harness: target.harness, name: state.name, hostID: target.hostID)
    {
      page.show(
        HarnessAuthenticationFlow(
          setup: store, fix: signIn, detail: detail, hostID: target.hostID, close: close))
    } else {
      page.show(HarnessSetupSheet(state: state, actions: actions))
    }
  }

  func stop() { store.dismissMessages() }

  private var plan: HarnessSetupPlan? {
    store.plan(harness: target.harness, hostID: target.hostID)
  }

  private var state: HarnessSetupSheetState {
    HarnessSetupAdapter.sheet(
      plan,
      progress: HarnessSetupAdapter.Progress(
        catalog: store.catalog, detected: store.detected[target.hostID]?.value ?? [],
        isInstalling: store.isInstalling(harness: target.harness, hostID: target.hostID),
        isSaving: store.isSavingCredential, notice: store.notice, error: store.error?.message))
  }

  private var actions: HarnessSetupActions {
    let label = plan?.label ?? target.harness
    var actions = HarnessSetupActions(
      install: {
        Task { await store.install(harness: target.harness, label: label, hostID: target.hostID) }
      },
      saveCredential: {
        storeHarnessCredential(
          $0, in: store, harness: target.harness, label: label, hostID: target.hostID)
      },
      credentialFormOpened: { Task { await store.loadDetected(hostID: target.hostID) } },
      close: close)
    if store.authenticationChoices(harness: target.harness, hostID: target.hostID) != nil {
      actions.authenticate = { local.value = store.authenticationFlow() }
    }
    return actions
  }
}

/// Settings > Harnesses for one server: the host picker, each harness's readiness and Set Up.
public struct HarnessesSettingsView: PageAdapter {
  private let connection: ConnectionStore
  private let navigator: SettingsNavigator?

  /// Creates the section.
  public init(connection: ConnectionStore, navigator: SettingsNavigator? = nil) {
    self.connection = connection
    self.navigator = navigator
  }

  /// Mounts the selected account’s harness inventory.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PageAdapterContent(self, in: context)
  }

  /// Refreshes the mounted harness inventory for the selected account.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PageAdapterContent<Self>)?.apply(self, in: context)
  }

  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  func render(in page: PageAdapterContent<Self>) {
    if let account = SettingsSearchAccount(connection) {
      page.show(
        ConnectedHarnessesSettings(connection: connection, navigator: navigator, account: account),
        id: account)
    } else {
      page.unavailable("Connect to this server to manage its harnesses.", symbol: "network")
    }
  }
}

private struct ConnectedHarnessesSettings: PageAdapter {
  let connection: ConnectionStore
  let navigator: SettingsNavigator?
  let account: SettingsSearchAccount
  @Observable final class Fields {
    var store: HarnessSetupStore?
    var fix: HarnessFixStore?
    var hostID: String?
    var target: HarnessSetupTarget?
    var detail: HarnessesSettingsRow?
    var requestedHarness: String?
    var accountRefresh = 0
  }

  var local = Fields()
  var identity: AnyHashable { account }

  private struct AccountProbe: Hashable {
    var host: String
    var refresh: Int
  }

  func render(in page: PageAdapterContent<Self>) {
    page.load("harnesses", key: account) {
      guard let store = connection.harnessSetup() else { return }
      local.store = store
      local.fix = connection.harnessFix(setup: store)
      await store.load()
      if !Task.isCancelled { openRequestedHarness() }
    }
    if navigator?.harnessFocus != nil { takeFocus() }
    guard let store = local.store else {
      page.unavailable("Connect to this server to manage its harnesses.", symbol: "network")
      return
    }
    let host = selectedHost(store)
    if let host = store.accountProbeHost(host) {
      let probe = AccountProbe(host: host, refresh: local.accountRefresh)
      page.load("accounts", key: probe) {
        // Host selection can pass through other hosts before settling on one.
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        await Task { await store.refreshAccounts(hostID: probe.host) }.value
      }
    }
    let error = host.flatMap { store.accountErrors[$0]?.message }
    let retry: @MainActor () -> Void = { local.accountRefresh += 1 }
    func showWithNotice<Content: PageContent>(_ content: Content) {
      page.show(AccountNotice(content: content, error: error, retry: retry))
    }
    if let fix = local.fix, let detail = local.detail, let host {
      showWithNotice(
        HarnessDetailContainer(
          setup: store, fix: fix, harness: detail.id, name: detail.name, hostID: host,
          back: { local.detail = nil }, setupTarget: NativeValue.constant(local).target))
    } else {
      showWithNotice(HarnessesSettingsSection(state: state(store), actions: actions(store)))
    }
    guard let target = local.target else {
      page.dismissSheet()
      return
    }
    page.present(
      HarnessSetupContainer(store: store, target: target, close: { local.target = nil }),
      id: target.id, title: "Set Up Harness", size: CGSize(width: 520, height: 510),
      onDismiss: { local.target = nil })
  }

  private func takeFocus() {
    guard let focus = navigator?.takeHarnessFocus() else { return }
    if let host = focus.hostID { local.hostID = host }
    local.detail = nil
    local.requestedHarness = focus.harness
    openRequestedHarness()
  }

  private func openRequestedHarness() {
    guard let harness = local.requestedHarness, let store = local.store, store.catalog.value != nil,
      let host = selectedHost(store)
    else { return }
    local.requestedHarness = nil
    local.detail = HarnessSetupAdapter.rows(store.inventory(hostID: host)).first {
      $0.id == harness
    }
  }

  private func selectedHost(_ store: HarnessSetupStore) -> String? {
    let hosts = store.catalog.value?.hosts ?? []
    if let hostID = local.hostID, hosts.contains(where: { $0.hostId == hostID }) { return hostID }
    return hosts.first?.hostId
  }

  private func state(_ store: HarnessSetupStore) -> HarnessesSettingsState {
    let host = selectedHost(store)
    return HarnessesSettingsState(
      hosts: (store.catalog.value?.hosts ?? []).map {
        HarnessesSettingsHost(id: $0.hostId, name: $0.name, isOnline: $0.status == "online")
      },
      selectedHostID: host,
      rows: host.map { HarnessSetupAdapter.rows(store.inventory(hostID: $0)) } ?? [],
      isLoading: store.catalog.isLoading, errorMessage: store.catalog.errorMessage)
  }

  private func actions(_ store: HarnessSetupStore) -> HarnessesSettingsActions {
    HarnessesSettingsActions(
      selectHost: { local.hostID = $0 },
      setUp: { row in
        if let host = selectedHost(store) {
          local.target = HarnessSetupTarget(harness: row.id, hostID: host)
        }
      },
      refresh: {
        Task {
          await store.load()
          local.accountRefresh += 1
        }
      },
      open: { local.detail = $0 })
  }
}

private struct AccountNotice<Content: PageContent>: PageContent {
  let content: Content
  let error: String?
  let retry: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = Panel(frame: .zero)
    let stack = NativeStack(views: [panel.notice])
    stack.append(panel.detail, share: 1)
    panel.content = stack
    update(panel, in: context)
    return panel
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? Panel else { return }
    if let error {
      let row = NativeStack(.horizontal, spacing: 10, insets: .init(12))
      row.append(
        contentCaption(
          "Couldn’t refresh harness accounts. \(error)", symbol: "exclamationmark.triangle",
          in: context
        ).named("harness-account-refresh-error"), share: 1)
      row.append(ContentAction("Retry", in: context, action: retry))
      panel.notice.content = row
    } else {
      panel.notice.content = nil
    }
    panel.detail.mount(content, in: context)
  }

  private final class Panel: NativeSlot {
    let detail = NativeSlot(frame: .zero)
    let notice = NativeSlot(frame: .zero)
  }
}

// MARK: - Harness Authentication Flow

extension HarnessFixSheet: PageContent {}

struct HarnessAuthenticationFlow: PageAdapter {
  let setup: HarnessSetupStore
  let fix: HarnessFixStore
  let detail: HarnessDetail
  let hostID: String
  let close: @MainActor () -> Void
  @Observable final class Fields {
    var manual = false
    var prefersManaged = true
  }
  var local = Fields()
  var identity: AnyHashable { "\(hostID)/\(detail.harness)" }

  private var choices: HarnessAuthenticationChoices? {
    setup.authenticationChoices(harness: detail.harness, hostID: hostID)
  }

  func render(in page: PageAdapterContent<Self>) {
    if choices != nil {
      page.load("credentials", key: hostID) { await setup.loadDetected(hostID: hostID) }
      if let state = HarnessFixAdapter.sheet(
        fix.phase, mode: .reconfigure, detail: detail, isChecking: fix.isChecking)
      {
        page.show(HarnessFixSheet(state: state, actions: actions))
        return
      }
    }
    let context = page.context
    let title = "Authenticate \(detail.name)"
    if let choices, local.manual || detectionSettled,
      local.manual || !(choices.managedGateway || choices.personal)
    {
      let form = HarnessCredentialForm(
        hostName: detail.hostName, loginCommand: nil,
        adoptableSource: adoptableHarnessCredential(harness: detail.harness, detected: detected)?
          .source,
        isSaving: setup.isSavingCredential, save: save)
      page.show(
        ManualSignIn(
          title: title, form: form, detectionError: detectionError, notice: setup.notice,
          error: setup.error?.message, close: close))
      return
    }
    let column = NativeStack(
      spacing: 14, insets: .init(16),
      views: [harnessAuthHeader(title, spacing: 8, in: context, close: close)])
    if let choices {
      if detectionSettled {
        if let detectionError { column.append(context.formDetail(detectionError)) }
        column.append(credentialChoices(choices, in: context))
        column.append(
          ContentAction("Continue", in: context) {
            local.prefersManaged = prefersManaged(choices)
            if local.prefersManaged { fix.beginManagedGateway() } else { personal() }
          }.named("harness-auth-continue"))
      } else {
        column.append(LoadingCaptionView(title: "Checking sign-in options…"))
      }
    } else {
      column.append(context.formDetail("Sign-in is unavailable on this host."))
    }
    page.show(NativeScrollPane(content: column))
  }

  func stop() { fix.cancel() }

  private var detectionError: String? {
    guard case .failed(let error) = setup.detected[hostID] else { return nil }
    return "Couldn’t check credentials on \(detail.hostName). \(error.message)"
  }

  private var detectionSettled: Bool { !(setup.detected[hostID]?.isPending ?? true) }

  private var actions: HarnessFixActions {
    HarnessFixActions(
      confirmSwitch: { _ in },
      checkAgain: { Task { await fix.checkAgain(detail: detail, hostID: hostID) } },
      retry: {
        if local.prefersManaged && choices?.managedGateway == true {
          fix.beginManagedGateway()
        } else if !local.prefersManaged && choices?.personal == true {
          personal()
        } else {
          fix.cancel()
        }
      },
      continueSetup: {
        fix.cancel()
        local.manual = true
      },
      close: close)
  }

  private func prefersManaged(_ choices: HarnessAuthenticationChoices) -> Bool {
    choices.managedGateway && (local.prefersManaged || !choices.personal)
  }

  private func credentialChoices(
    _ choices: HarnessAuthenticationChoices, in context: NativeViewContext
  ) -> NativeView {
    let managed = prefersManaged(choices)
    let section = context.formSection(
      "Choose a credential for \(detail.name) on \(detail.hostName)")
    if choices.managedGateway {
      section.append(
        credentialCard(
          "Managed gateway",
          description: "Use a Databricks-managed credential through Unity Gateway.",
          selected: managed, in: context
        ) { local.prefersManaged = true })
    }
    if choices.personal {
      section.append(
        credentialCard(
          "Personal subscription", description: "Sign in with your own subscription.",
          selected: !managed, in: context
        ) { local.prefersManaged = false })
    }
    section.append(
      ContentAction("Use an API key or gateway URL instead", in: context) {
        local.manual = true
      }.named("harness-auth-manual"))
    return section
  }

  private func credentialCard(
    _ title: String, description: String, selected: Bool, in context: NativeViewContext,
    select: @escaping @MainActor () -> Void
  ) -> NativeView {
    let button = ContentAction(
      title, symbol: selected ? "checkmark.circle.fill" : "circle", in: context, action: select)
    button.setAccessibilitySelectedValue(selected)
    return NativeStack(
      spacing: 4, alignment: .start, views: [button, context.formDetail(description)])
  }

  private var detected: [DetectedCredential] { setup.detected[hostID]?.value ?? [] }

  private func personal() {
    Task {
      if choices?.personal == true { await fix.begin(.reconfigure, detail: detail, hostID: hostID) }
    }
  }

  private func save(_ choice: HarnessCredentialChoice) {
    guard choices != nil else { return }
    local.manual = true
    storeHarnessCredential(
      choice, in: setup, harness: detail.harness, label: detail.name, hostID: hostID)
  }
}

private struct ManualSignIn: PageContent {
  let title: String
  let form: HarnessCredentialForm
  let detectionError: String?
  let notice: String?
  let error: String?
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = Panel(frame: .zero)
    let stack = NativeStack(
      spacing: 12, insets: .init(16),
      views: [
        harnessAuthHeader(title, spacing: 10, in: context, close: close), panel.detection,
        panel.form, panel.messages,
      ])
    panel.content = NativeScrollPane(content: stack)
    update(panel, in: context)
    return panel
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? Panel else { return }
    panel.form.mount(form, in: context)
    panel.detection.content = detectionError.map { context.formDetail($0) }
    panel.messages.content = NativeStack(
      spacing: 8, views: [notice, error].compactMap(\.self).map { context.formDetail($0) })
  }

  private final class Panel: NativeSlot {
    let detection = NativeSlot(frame: .zero)
    let form = NativeSlot(frame: .zero)
    let messages = NativeSlot(frame: .zero)
  }
}

// MARK: - Harness Detail Flow

extension HarnessDetailView: PageContent {}

struct HarnessFixTarget: Identifiable, Equatable {
  let harness: String
  let name: String
  let hostID: String
  let mode: HarnessFixMode
  var id: String { "\(hostID)/\(harness)/\(mode)" }
}

struct HarnessDetailContainer: PageAdapter {
  let setup: HarnessSetupStore
  let fix: HarnessFixStore
  let harness: String
  let name: String
  let hostID: String
  let back: @MainActor () -> Void
  @NativeValue var setupTarget: HarnessSetupTarget?
  @Observable final class Fields {
    var fixTarget: HarnessFixTarget?
    var nextSetup: HarnessSetupTarget?
    var notice: String?
    var openSkill: HarnessCatalogState.Skill?
  }
  var local = Fields()
  private var targetKey: String { "\(hostID)/\(harness)" }
  var identity: AnyHashable { targetKey }

  func render(in page: PageAdapterContent<Self>) {
    if let detail {
      page.show(HarnessDetailView(state: state(detail), actions: actions(detail)))
      page.load("startup", key: identity) {
        await fix.loadStartup(harness: harness, hostID: hostID, hostName: detail.hostName)
        guard !Task.isCancelled, HarnessCatalogAdapter.offersCatalog(detail) else { return }
        await setup.loadCatalog(harness: harness, hostID: hostID)
      }
    } else {
      let button = ContentAction(
        "Harnesses", symbol: "chevron.left", in: page.context, action: back)
      page.unavailable(
        "This host is no longer connected.", symbol: "network.slash", actions: [button])
    }
    guard let target = local.fixTarget else {
      page.dismissSheet()
      return
    }
    page.present(
      FixPresentation(parent: self, target: target), id: target.id, title: target.name,
      size: CGSize(width: 520, height: 430)
    ) {
      fix.cancel()
      local.fixTarget = nil
      if let pending = local.nextSetup {
        local.nextSetup = nil
        setupTarget = pending
      }
    }
  }

  private var detail: HarnessDetail? {
    setup.detail(harness: harness, name: name, hostID: hostID)
  }

  private func state(_ detail: HarnessDetail) -> HarnessDetailState {
    var state = HarnessFixAdapter.detail(
      detail, startup: fix.startup[targetKey],
      notice: setup.mcpSwitchError.map { "Couldn\u{2019}t change the MCP server: \($0.message)" }
        ?? local.notice)
    let prefix = HarnessSetupStore.mcpToolsKey(hostID, harness, "")
    state.catalog = HarnessCatalogAdapter.catalog(setup.catalogs[targetKey], detail: detail).map {
      HarnessCatalogAdapter.switching(
        HarnessCatalogAdapter.probing(
          $0, tools: setup.mcpTools, prefix: prefix, harness: harness, host: detail.hostName),
        setup.mcpSwitching, prefix: prefix)
    }
    if let openSkill = local.openSkill {
      let skillKey = HarnessSetupStore.skillKey(hostID, harness, openSkill.name)
      state.skillPage = HarnessCatalogAdapter.skillPage(
        openSkill, load: setup.skillContents[skillKey], host: detail.hostName)
    }
    return state
  }

  private func actions(_ detail: HarnessDetail) -> HarnessDetailActions {
    var actions = HarnessDetailActions(
      back: back,
      fixWarning: { open(detail.warning?.mode ?? detail.mode, detail: detail) },
      fixCredential: {
        if let action = detail.credentialAction {
          open(HarnessFixAdapter.mode(for: action, detail: detail), detail: detail)
        }
      })
    let (setup, harness, hostID) = (setup, harness, hostID)
    actions.openSkill = { skill in
      local.openSkill = skill
      Task {
        await setup.loadSkill(
          skill.name, sourceID: skill.sourceID, harness: harness, hostID: hostID)
      }
    }
    actions.closeSkill = { local.openSkill = nil }
    let servers = setup.catalogs[targetKey]?.value?.mcpServers ?? []
    actions.probeServer = { id in
      if let server = servers.first(where: { $0.id == id }) {
        Task { await setup.loadMcpTools(server, harness: harness, hostID: hostID) }
      }
    }
    actions.setServerEnabled = { id, enabled in
      if let server = servers.first(where: { $0.id == id }) {
        Task {
          await setup.setMcpServerEnabled(
            server, enabled: enabled, harness: harness, hostID: hostID)
        }
      }
    }
    return actions
  }

  private func open(_ mode: HarnessFixMode, detail: HarnessDetail) {
    local.notice = nil
    if mode == .reconfigure, setup.authenticationChoices(harness: harness, hostID: hostID) != nil {
      fix.cancel()
      local.fixTarget = HarnessFixTarget(harness: harness, name: name, hostID: hostID, mode: mode)
      return
    }
    let signsIn = detail.supportsDeviceLogin || detail.personalLoginCommand != nil
    if mode == .install || (mode == .reconfigure && !signsIn) {
      setupTarget = HarnessSetupTarget(harness: harness, hostID: hostID)
      return
    }
    local.fixTarget = HarnessFixTarget(harness: harness, name: name, hostID: hostID, mode: mode)
    Task { await fix.begin(mode, detail: detail, hostID: hostID) }
  }

  private struct FixPresentation: PageAdapter {
    let parent: HarnessDetailContainer
    let target: HarnessFixTarget
    var local: Void = ()
    var identity: AnyHashable { target.id }

    func render(in page: PageAdapterContent<Self>) {
      let (setup, fix) = (parent.setup, parent.fix)
      let current = setup.detail(harness: target.harness, name: target.name, hostID: target.hostID)
      if let current, target.mode == .reconfigure,
        setup.authenticationChoices(harness: target.harness, hostID: target.hostID) != nil
      {
        page.show(
          HarnessAuthenticationFlow(
            setup: setup, fix: fix, detail: current, hostID: target.hostID,
            close: parent.fixActions(target, detail: current).close))
      } else if let current,
        let state = HarnessFixAdapter.sheet(
          fix.phase, mode: target.mode, detail: current, isChecking: fix.isChecking)
      {
        page.show(
          HarnessFixSheet(state: state, actions: parent.fixActions(target, detail: current)))
      } else {
        page.show(LoadingCaptionView(title: "Loading…"))
      }
    }
  }

  private func fixActions(_ target: HarnessFixTarget, detail: HarnessDetail) -> HarnessFixActions {
    HarnessFixActions(
      confirmSwitch: { email in
        Task { await fix.confirmSwitch(detail: detail, hostID: target.hostID, email: email) }
      },
      checkAgain: { Task { await fix.checkAgain(detail: detail, hostID: target.hostID) } },
      retry: { Task { await fix.begin(target.mode, detail: detail, hostID: target.hostID) } },
      continueSetup: {
        local.fixTarget = nil
        local.nextSetup = HarnessSetupTarget(harness: target.harness, hostID: target.hostID)
      },
      close: {
        if case .done(let message) = fix.phase { local.notice = message }
        local.fixTarget = nil
      })
  }
}

// MARK: - Custom Agents Flow

extension CreateAgentSheet: PageContent {}
extension CustomAgentsSettingsSection: PageContent {}

struct CreateAgentContainer: PageAdapter {
  let store: CustomAgentsStore
  var title = "Create Custom Agent"
  var saveLabel = "Create"
  var notice: String?
  let allowsImport: Bool
  let created: @MainActor (ManagedAgent) -> Void
  var drafted: (@MainActor (AgentDraft) -> Void)?
  let cancel: @MainActor () -> Void

  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(store) }

  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    let importBundle: (@MainActor () -> Void)? =
      allowsImport
      ? { @MainActor in importAgentBundle(in: context, store: store, imported: created) } : nil
    page.show(
      CreateAgentSheet(
        harnesses: CustomAgentsAdapter.harnesses, title: title, saveLabel: saveLabel,
        notice: notice, isSaving: store.isSaving, errorMessage: store.error?.message,
        problem: CustomAgentsAdapter.problem,
        save: { form in
          let draft = CustomAgentsAdapter.draft(form)
          if let drafted {
            drafted(draft)
          } else {
            Task { if let agent = await store.create(draft) { created(agent) } }
          }
        },
        importBundle: importBundle,
        cancel: cancel))
  }

  func stop() { store.dismissMessages() }
}

#if os(macOS)
  func importAgentBundle(
    in context: NativeViewContext, store: CustomAgentsStore?,
    imported: @escaping @MainActor (ManagedAgent) -> Void
  ) {
    guard let window = unsafe context.presentationAnchor?.window else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.gzip]
    panel.beginSheetModal(for: window) { response in
      if response == .OK, let url = panel.url {
        Task { await installAgentBundle(url, store: store, imported: imported) }
      }
    }
  }
#else
  func importAgentBundle(
    in context: NativeViewContext, store: CustomAgentsStore?,
    imported: @escaping @MainActor (ManagedAgent) -> Void
  ) {
    guard let anchor = context.presentationAnchor else { return }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.gzip])
    let selection = AgentBundleSelection(frame: .zero)
    selection.isHidden = true
    selection.finish = { url in
      Task { await installAgentBundle(url, store: store, imported: imported) }
    }
    // The picker keeps its delegate only while its sheet exists.
    picker.view.addSubview(selection)
    picker.delegate = selection
    anchor.presentFromFront(picker)
  }

  private final class AgentBundleSelection: UIView, UIDocumentPickerDelegate {
    var finish: (@MainActor (URL) -> Void)?

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      if let url = urls.first { finish?(url) }
      finish = nil
    }
  }
#endif

private func installAgentBundle(
  _ url: URL, store: CustomAgentsStore?, imported: @MainActor (ManagedAgent) -> Void
) async {
  guard let store else { return }
  let accessing = url.startAccessingSecurityScopedResource()
  defer { if accessing { url.stopAccessingSecurityScopedResource() } }
  do {
    let data = try Data(contentsOf: url)
    if let agent = await store.importBundle(data, filename: url.lastPathComponent) {
      imported(agent)
    }
  } catch {
    store.recordImportFailure(
      "Could not read \(url.lastPathComponent): \(error.localizedDescription)")
  }
}

/// Settings > Custom agents for one server.
public struct CustomAgentsSettingsView: PageAdapter {
  private let connection: ConnectionStore
  private let isSupported: Bool
  private let canEdit: Bool
  @Observable final class Fields {
    var store: CustomAgentsStore?
    var editingID: String?
    var isCreating = false
  }
  var local = Fields()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  /// Creates the section.
  public init(connection: ConnectionStore, isSupported: Bool = true, canEdit: Bool = true) {
    self.connection = connection
    self.isSupported = isSupported
    self.canEdit = canEdit
  }

  /// Mounts the agent catalog, including the editor and import sheet.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PageAdapterContent(self, in: context)
  }

  /// Refreshes the mounted screen while retaining the current edit.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PageAdapterContent<Self>)?.apply(self, in: context)
  }

  func render(in page: PageAdapterContent<Self>) {
    guard isSupported else {
      page.dismissSheet()
      page.unavailable(
        "Custom agents settings is unavailable on this server. Update the server and reload "
          + "to enable it.", symbol: "person.crop.circle.badge.exclamationmark",
        identifier: "custom-agents-unsupported")
      return
    }
    page.load("catalog", key: identity) {
      guard let store = connection.customAgents() else { return }
      local.store = store
      local.editingID = nil
      await store.load()
    }
    guard let store = local.store else {
      page.unavailable("Connect to this server to manage its custom agents.", symbol: "network")
      return
    }
    page.show(CustomAgentsSettingsSection(state: state(store), actions: actions(store)))
    guard local.isCreating else {
      page.dismissSheet()
      return
    }
    let form = CreateAgentContainer(
      store: store, title: "Create Custom Agent", saveLabel: "Save Agent",
      notice: "Saving an agent with an existing name replaces its whole configuration. "
        + "Sessions using that agent get the update. Use a new name to keep both.",
      allowsImport: true,
      created: { agent in
        local.isCreating = false
        Task {
          await store.load()
          if canEdit { edit(agent.id, store: store) }
        }
      },
      cancel: { local.isCreating = false })
    page.present(
      form, id: identity, title: form.title, size: CGSize(width: 580, height: 620),
      onDismiss: { local.isCreating = false })
  }

  private func edit(_ agentID: String, store: CustomAgentsStore) {
    local.editingID = agentID
    Task { await store.loadConfig(agentID) }
  }

  private func state(_ store: CustomAgentsStore) -> CustomAgentsSettingsState {
    let errors = [
      store.serverAgents.errorMessage, store.myAgents.errorMessage,
      local.editingID != nil ? store.config.errorMessage : nil, store.error?.message,
    ].compactMap(\.self)
    return CustomAgentsSettingsState(
      serverAgents: CustomAgentsAdapter.rows(store.serverAgents.value ?? []),
      myAgents: CustomAgentsAdapter.rows(store.myAgents.value ?? []),
      isLoading: store.serverAgents.isLoading || store.myAgents.isLoading,
      editing: local.editingID == nil ? nil : store.config.value.map(CustomAgentsAdapter.form),
      isLoadingConfig: local.editingID != nil && store.config.isLoading,
      harnesses: CustomAgentsAdapter.harnesses, isSaving: store.isSaving,
      errorMessage: errors.isEmpty ? nil : errors.joined(separator: "\n"),
      inUseMessage: store.inUseMessage)
  }

  private func actions(_ store: CustomAgentsStore) -> CustomAgentsSettingsActions {
    let editAction: (@MainActor (CustomAgentRow) -> Void)? =
      canEdit ? { @MainActor row in edit(row.id, store: store) } : nil
    return CustomAgentsSettingsActions(
      create: {
        store.dismissMessages()
        local.isCreating = true
      },
      edit: editAction,
      save: { form in
        Task { if await store.save(CustomAgentsAdapter.edit(form)) { await store.load() } }
      },
      remove: { agentID, force in
        Task {
          if await store.remove(agentID, force: force) {
            local.editingID = nil
            await store.load()
          }
        }
      },
      closeEditor: {
        store.dismissMessages()
        local.editingID = nil
      })
  }
}
