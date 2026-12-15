import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension HarnessSetupSheet: PageContent {}
extension HarnessesSettingsSection: PageContent {}

/// What the setup sheet is for: one harness on one host.
struct HarnessSetupTarget: Identifiable, Hashable {
  let harness: String
  let hostID: String
  var id: String { "\(hostID)/\(harness)" }
}

/// The harness setup sheet over a ``HarnessSetupStore``: reads the catalog, then installs or
/// writes a credential and shows the refreshed readiness in place.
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
      saveCredential: { choice in
        guard
          let input = HarnessSetupAdapter.credential(
            choice, harness: target.harness,
            detected: store.detected[target.hostID]?.value ?? [])
        else { return }
        Task {
          await store.storeCredential(
            input, harness: target.harness, label: label, hostID: target.hostID)
        }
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
/// Self-contained: give it the server's connection.
public struct HarnessesSettingsView: PageAdapter {
  private let connection: ConnectionStore
  private let navigator: SettingsNavigator?
  /// Creates the section.
  /// - Parameters:
  ///   - connection: The server whose hosts show.
  ///   - navigator: Where links ask for a host and harness (the `/mcp` panel's Go to Settings).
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
        ConnectedHarnessesSettings(
          connection: connection, navigator: navigator, account: account), id: account)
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
      guard !Task.isCancelled else { return }
      openRequestedHarness()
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
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        await Task { await store.refreshAccounts(hostID: probe.host) }.value
      }
    }
    let error = host.flatMap { store.accountErrors[$0]?.message }
    let retry: @MainActor () -> Void = { local.accountRefresh += 1 }
    if let fix = local.fix, let detail = local.detail, let host {
      let content = HarnessDetailContainer(
        setup: store, fix: fix, harness: detail.id, name: detail.name, hostID: host,
        back: { local.detail = nil }, setupTarget: NativeValue.constant(local).target)
      page.show(AccountNotice(content: content, error: error, retry: retry))
    } else {
      let content = HarnessesSettingsSection(state: state(store), actions: actions(store))
      page.show(AccountNotice(content: content, error: error, retry: retry))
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

  /// Shows the host and harness a link asked for, as the web's `?host=` and harness path.
  private func takeFocus() {
    guard let focus = navigator?.takeHarnessFocus() else { return }
    if let host = focus.hostID { local.hostID = host }
    local.detail = nil
    local.requestedHarness = focus.harness
    openRequestedHarness()
  }

  /// Opens the requested harness's details once the catalog lists it on the shown host; an
  /// unknown harness leaves the list, as the web's unknown slug does.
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
      isLoading: store.catalog == .loading,
      errorMessage: {
        if case .failed(let error) = store.catalog { return error.message }
        return nil
      }())
  }

  private func actions(_ store: HarnessSetupStore) -> HarnessesSettingsActions {
    HarnessesSettingsActions(
      selectHost: { local.hostID = $0 },
      setUp: { row in
        guard let host = selectedHost(store) else { return }
        local.target = HarnessSetupTarget(harness: row.id, hostID: host)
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

/// Account refreshes leave the detail or inventory mounted, including its search and selection.
private struct AccountNotice<Content: PageContent>: PageContent {
  let content: Content
  let error: String?
  let retry: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = Panel(frame: .zero)
    let stack = NativeStack()
    stack.append(panel.notice)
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
    if let detail = panel.detail.content {
      content.update(detail, in: context)
    } else {
      panel.detail.content = content.makeView(in: context)
    }
  }

  private final class Panel: NativeSlot {
    let detail = NativeSlot(frame: .zero)
    let notice = NativeSlot(frame: .zero)
  }
}
