import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Authentication options shared by first setup and a host’s harness details.
struct HarnessAuthenticationFlow: View {
  let setup: HarnessSetupStore
  let fix: HarnessFixStore
  let detail: HarnessDetail
  let hostID: String
  let close: @MainActor () -> Void
  @State private var manual = false
  @State private var prefersManaged = true

  private var choices: HarnessAuthenticationChoices? {
    setup.authenticationChoices(harness: detail.harness, hostID: hostID)
  }

  var body: some View {
    VStack(spacing: 0) {
      if choices != nil,
        let state = HarnessFixAdapter.sheet(
          fix.phase, mode: .reconfigure, detail: detail, isChecking: fix.isChecking)
      {
        HarnessFixSheet(state: state, actions: actions)
      } else {
        NavigationStack {
          Form {
            if let choices {
              if manual || detectionSettled {
                credentials(choices)
              } else {
                ProgressView("Checking sign-in options…")
              }
            } else {
              Text("Sign-in is unavailable on this host.")
            }
          }
          .formStyle(.grouped)
          .navigationTitle("Authenticate \(detail.name)")
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) }
            if !manual, let choices, choices.managedGateway || choices.personal, detectionSettled {
              ToolbarItem(placement: .confirmationAction) {
                Button("Continue") {
                  prefersManaged = choices.managedGateway && (prefersManaged || !choices.personal)
                  if prefersManaged { fix.beginManagedGateway() } else { personal() }
                }
                .accessibilityIdentifier("harness-auth-continue")
              }
            }
          }
        }
        #if os(macOS)
          .frame(width: 480, height: 370)
        #endif
      }
    }
    .task(id: hostID) { if choices != nil { await setup.loadDetected(hostID: hostID) } }
    .onDisappear { fix.cancel() }
  }

  private var detectionSettled: Bool {
    switch setup.detected[hostID] {
    case .loaded, .failed: true
    case nil, .idle, .loading: false
    }
  }

  private var actions: HarnessFixActions {
    HarnessFixActions(
      confirmSwitch: { _ in },
      checkAgain: { Task { await fix.checkAgain(detail: detail, hostID: hostID) } },
      retry: {
        if prefersManaged && choices?.managedGateway == true {
          fix.beginManagedGateway()
        } else if !prefersManaged && choices?.personal == true {
          personal()
        } else {
          fix.cancel()
        }
      },
      continueSetup: {
        fix.cancel()
        manual = true
      },
      close: close)
  }

  @ViewBuilder private func credentials(_ choices: HarnessAuthenticationChoices) -> some View {
    if case .failed(let error) = setup.detected[hostID] {
      Text("Couldn’t check credentials on \(detail.hostName). \(error.message)")
        .font(.caption).foregroundStyle(.secondary)
    }
    if manual || (!choices.managedGateway && !choices.personal) {
      HarnessCredentialForm(
        hostName: detail.hostName, loginCommand: nil,
        adoptableSource: adoptableHarnessCredential(harness: detail.harness, detected: detected)?
          .source,
        isSaving: setup.isSavingCredential, save: save)
      if let message = setup.notice { Text(message) }
      if let error = setup.error { Text(error.message) }
    } else {
      let managed = choices.managedGateway && (prefersManaged || !choices.personal)
      Section("Choose a credential for \(detail.name) on \(detail.hostName)") {
        if choices.managedGateway {
          credentialCard(
            "Managed gateway",
            description: "Use a Databricks-managed credential through Unity Gateway.",
            selected: managed
          ) { prefersManaged = true }
        }
        if choices.personal {
          credentialCard(
            "Personal subscription", description: "Sign in with your own subscription.",
            selected: !managed
          ) { prefersManaged = false }
        }
      }
      Button("Use an API key or gateway URL instead") { manual = true }
        .accessibilityIdentifier("harness-auth-manual")
    }
  }

  private func credentialCard(
    _ title: String, description: String, selected: Bool,
    select: @escaping @MainActor () -> Void
  ) -> some View {
    Button(action: select) {
      HStack {
        VStack(alignment: .leading) {
          Text(title)
          Text(description).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Color.accentColor : Color.secondary)
          .accessibilityHidden(true)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var detected: [DetectedCredential] { setup.detected[hostID]?.value ?? [] }

  private func personal() {
    Task {
      guard choices?.personal == true else { return }
      await fix.begin(.reconfigure, detail: detail, hostID: hostID)
    }
  }

  private func save(_ choice: HarnessCredentialChoice) {
    guard choices != nil,
      let input = HarnessSetupAdapter.credential(
        choice, harness: detail.harness, detected: detected)
    else { return }
    manual = true
    Task {
      await setup.storeCredential(
        input, harness: detail.harness, label: detail.name, hostID: hostID)
    }
  }
}
