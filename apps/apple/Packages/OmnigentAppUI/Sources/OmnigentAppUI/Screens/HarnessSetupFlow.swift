import OmnigentCoreFFI
public import OmnigentStores
import OmnigentUIComponents
public import SwiftUI

/// What the setup sheet is for: one harness on one host.
struct HarnessSetupTarget: Identifiable, Hashable {
  let harness: String
  let hostID: String
  var id: String { "\(hostID)/\(harness)" }
}

/// The harness setup sheet over a ``HarnessSetupStore``: reads the catalog, then installs or
/// writes a credential and shows the refreshed readiness in place.
struct HarnessSetupContainer: View {
  let store: HarnessSetupStore
  let target: HarnessSetupTarget
  let close: @MainActor () -> Void
  @State private var signIn: HarnessFixStore?

  var body: some View {
    Group {
      if let signIn,
        let detail = store.detail(harness: target.harness, name: state.name, hostID: target.hostID)
      {
        HarnessAuthenticationFlow(
          setup: store, fix: signIn, detail: detail, hostID: target.hostID, close: close)
      } else {
        HarnessSetupSheet(state: state, actions: actions)
      }
    }
    .task { if store.catalog.value == nil { await store.load() } }
    .onDisappear { store.dismissMessages() }
  }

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
      actions.authenticate = { signIn = store.authenticationFlow() }
    }
    return actions
  }
}

/// Settings > Harnesses for one server: the host picker, each harness's readiness and Set Up.
/// Self-contained: give it the server's connection.
public struct HarnessesSettingsView: View {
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

  /// The section, as a grouped form.
  public var body: some View {
    if let account = SettingsSearchAccount(connection) {
      ConnectedHarnessesSettings(connection: connection, navigator: navigator).id(account)
    } else {
      Text("Connect to this server to manage its harnesses.").foregroundStyle(.secondary)
    }
  }
}

private struct ConnectedHarnessesSettings: View {
  let connection: ConnectionStore
  let navigator: SettingsNavigator?
  @State private var store: HarnessSetupStore?
  @State private var fix: HarnessFixStore?
  @State private var hostID: String?
  @State private var target: HarnessSetupTarget?
  @State private var detail: HarnessesSettingsRow?
  /// A harness a link asked for, opened once the catalog has it.
  @State private var requestedHarness: String?
  @State private var accountRefresh = 0

  private struct AccountProbe: Equatable {
    var host: String
    var refresh: Int
  }

  private var accountProbe: AccountProbe? {
    guard let store, let host = store.accountProbeHost(selectedHost(store)) else { return nil }
    return AccountProbe(host: host, refresh: accountRefresh)
  }

  var body: some View {
    Form {
      if let store, let host = selectedHost(store), let error = store.accountErrors[host] {
        Section {
          Label(
            "Couldn’t refresh harness accounts. \(error.message)",
            systemImage: "exclamationmark.triangle"
          )
          .accessibilityIdentifier("harness-account-refresh-error")
          Button("Retry") { accountRefresh += 1 }
        }
      }

      if let store, let fix, let detail, let host = selectedHost(store) {
        HarnessDetailContainer(
          setup: store, fix: fix, harness: detail.id, name: detail.name, hostID: host,
          back: { self.detail = nil }, setupTarget: $target)
      } else if let store {
        HarnessesSettingsSection(state: state(store), actions: actions(store))
      } else {
        Text("Connect to this server to manage its harnesses.").foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .task {
      guard let store = connection.harnessSetup() else { return }
      self.store = store
      fix = connection.harnessFix(setup: store)
      await store.load()
      openRequestedHarness()
    }
    .onChange(of: navigator?.harnessFocus, initial: true) { takeFocus() }
    // The shown host probes its accounts once each time Settings shows it, never polled.
    .task(id: accountProbe) {
      guard let store, let probe = accountProbe else { return }
      // Moving through the host picker shouldn't start probes for intermediate selections.
      do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      // The account read can serve another selection of the same host while it is in flight.
      await Task { await store.refreshAccounts(hostID: probe.host) }.value
    }
    .sheet(item: $target) { target in
      if let store {
        HarnessSetupContainer(store: store, target: target) { self.target = nil }
      }
    }
  }

  /// Shows the host and harness a link asked for, as the web's `?host=` and harness path.
  private func takeFocus() {
    guard let focus = navigator?.takeHarnessFocus() else { return }
    if let host = focus.hostID { hostID = host }
    detail = nil
    requestedHarness = focus.harness
    openRequestedHarness()
  }

  /// Opens the requested harness's details once the catalog lists it on the shown host; an
  /// unknown harness leaves the list, as the web's unknown slug does.
  private func openRequestedHarness() {
    guard let harness = requestedHarness, let store, store.catalog.value != nil,
      let host = selectedHost(store)
    else { return }
    requestedHarness = nil
    detail = HarnessSetupAdapter.rows(store.inventory(hostID: host)).first { $0.id == harness }
  }

  private func selectedHost(_ store: HarnessSetupStore) -> String? {
    let hosts = store.catalog.value?.hosts ?? []
    if let hostID, hosts.contains(where: { $0.hostId == hostID }) { return hostID }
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
      selectHost: { hostID = $0 },
      setUp: { row in
        guard let host = selectedHost(store) else { return }
        target = HarnessSetupTarget(harness: row.id, hostID: host)
      },
      refresh: {
        Task {
          await store.load()
          accountRefresh += 1
        }
      },
      open: { detail = $0 })
  }
}
