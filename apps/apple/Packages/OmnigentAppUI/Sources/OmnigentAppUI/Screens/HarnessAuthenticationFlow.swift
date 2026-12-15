import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension HarnessFixSheet: PageContent {}

/// Authentication options shared by first setup and a host’s harness details.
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
    } else {
      let column = NativeStack(spacing: 14, insets: .init(16))
      let top = NativeStack(.horizontal, spacing: 8)
      top.append(ContentAction("Close", in: context, action: close).named("harness-auth-close"))
      top.append(context.formHeading(title), share: 1)
      column.append(top)
      if let choices {
        if detectionSettled {
          if let detectionError { column.append(context.formDetail(detectionError)) }
          column.append(credentialChoices(choices, in: context))
          column.append(
            ContentAction("Continue", in: context) {
              local.prefersManaged =
                choices.managedGateway && (local.prefersManaged || !choices.personal)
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
  }

  func stop() { fix.cancel() }

  private var detectionError: String? {
    guard case .failed(let error) = setup.detected[hostID] else { return nil }
    return "Couldn’t check credentials on \(detail.hostName). \(error.message)"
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

  private func credentialChoices(
    _ choices: HarnessAuthenticationChoices, in context: NativeViewContext
  ) -> NativeView {
    let managed = choices.managedGateway && (local.prefersManaged || !choices.personal)
    let section = context.formSection(
      "Choose a credential for \(detail.name) on \(detail.hostName)")
    if choices.managedGateway {
      section.append(
        credentialCard(
          "Managed gateway",
          description: "Use a Databricks-managed credential through Unity Gateway.",
          selected: managed, in: context, select: { local.prefersManaged = true }))
    }
    if choices.personal {
      section.append(
        credentialCard(
          "Personal subscription", description: "Sign in with your own subscription.",
          selected: !managed, in: context, select: { local.prefersManaged = false }))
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
    #if os(macOS)
      button.setAccessibilityValue(selected)
    #else
      if selected { button.accessibilityTraits.insert(.selected) }
    #endif
    return NativeStack(
      spacing: 4, alignment: .start, views: [button, context.formDetail(description)])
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
    local.manual = true
    Task {
      await setup.storeCredential(
        input, harness: detail.harness, label: detail.name, hostID: hostID)
    }
  }
}

/// The input fields stay mounted as validation, credential detection and save status change.
private struct ManualSignIn: PageContent {
  let title: String
  let form: HarnessCredentialForm
  let detectionError: String?
  let notice: String?
  let error: String?
  let close: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = Panel(frame: .zero)
    let stack = NativeStack(spacing: 12, insets: .init(16))
    let top = NativeStack(.horizontal, spacing: 10)
    top.append(ContentAction("Close", in: context, action: close).named("harness-auth-close"))
    top.append(context.formHeading(title), share: 1)
    stack.append(top)
    stack.append(panel.detection)
    stack.append(panel.form)
    stack.append(panel.messages)
    panel.content = NativeScrollPane(content: stack)
    update(panel, in: context)
    return panel
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? Panel else { return }
    if let field = panel.form.content {
      form.update(field, in: context)
    } else {
      panel.form.content = form.makeView(in: context)
    }
    panel.detection.content = detectionError.map { context.formDetail($0) }
    panel.messages.content = NativeStack(
      spacing: 8, views: [notice, error].compactMap { $0 }.map { context.formDetail($0) })
  }

  private final class Panel: NativeSlot {
    let detection = NativeSlot(frame: .zero)
    let form = NativeSlot(frame: .zero)
    let messages = NativeSlot(frame: .zero)
  }
}
