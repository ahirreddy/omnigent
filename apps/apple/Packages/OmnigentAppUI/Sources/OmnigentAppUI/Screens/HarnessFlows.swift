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
extension HarnessSetupSheet: PageContent {}
extension HarnessFixSheet: PageContent {}
extension CreateAgentSheet: PageContent {}
struct HarnessSetupTarget: Identifiable, Hashable {
  let harness, hostID: String
  var id: String { "\(hostID)/\(harness)" }
}
private func storeHarnessCredential(
  _ choice: HarnessCredentialChoice, in store: HarnessSetupStore, harness: String, label: String,
  hostID: String
) {
  guard
    let input = HarnessSetupAdapter.credential(
      choice, harness: harness, detected: store.detected[hostID]?.value ?? [])
  else { return }
  Task { await store.storeCredential(input, harness: harness, label: label, hostID: hostID) }
}
struct HarnessSetupContainer: PageAdapter {
  let store: HarnessSetupStore
  let target: HarnessSetupTarget
  let close: VoidAction
  var local = NativeValue<HarnessFixStore?>.local(nil)
  var identity: AnyHashable { target }
  func render(in page: PageAdapterContent<Self>) {
    page.load("catalog", key: identity) { if store.catalog.value == nil { await store.load() } }
    let plan = store.plan(harness: target.harness, hostID: target.hostID)
    let state = HarnessSetupAdapter.sheet(
      plan,
      progress: HarnessSetupAdapter.Progress(
        catalog: store.catalog, detected: store.detected[target.hostID]?.value ?? [],
        isInstalling: store.isInstalling(harness: target.harness, hostID: target.hostID),
        isSaving: store.isSavingCredential, notice: store.notice, error: store.error?.message))
    if let signIn = local.value,
      let detail = store.detail(harness: target.harness, name: state.name, hostID: target.hostID)
    {
      page.show(
        HarnessAuthenticationFlow(
          setup: store, fix: signIn, detail: detail, hostID: target.hostID, close: close))
    } else {
      let label = plan?.label ?? target.harness
      var actions = HarnessSetupActions(
        install: asyncAction {
          await store.install(harness: target.harness, label: label, hostID: target.hostID)
        },
        saveCredential: {
          storeHarnessCredential(
            $0, in: store, harness: target.harness, label: label, hostID: target.hostID)
        }, credentialFormOpened: asyncAction { await store.loadDetected(hostID: target.hostID) },
        close: close)
      if store.authenticationChoices(harness: target.harness, hostID: target.hostID) != nil {
        actions.authenticate = { local.value = store.authenticationFlow() }
      }
      page.show(HarnessSetupSheet(state: state, actions: actions))
    }
  }
  func stop() { store.dismissMessages() }
}
private struct HarnessAuthenticationFlow: PageAdapter {
  let setup: HarnessSetupStore
  let fix: HarnessFixStore
  let detail: HarnessDetail
  let hostID: String
  let close: VoidAction
  @Observable final class Fields {
    var manual = false
    var prefersManaged = true
    @ObservationIgnored let detectionSlot = Slot()
    @ObservationIgnored let formSlot = Slot()
    @ObservationIgnored let messagesSlot = Slot()
    @ObservationIgnored var manualPane: NativeScrollPane?
  }
  var local = Fields()
  var identity: AnyHashable { "\(hostID)/\(detail.harness)" }
  private var choices: HarnessAuthenticationChoices? {
    setup.authenticationChoices(harness: detail.harness, hostID: hostID)
  }
  func render(in page: PageAdapterContent<Self>) {
    let personal: VoidAction = {
      Task {
        if choices?.personal == true {
          await fix.begin(detail: detail, hostID: hostID)
        }
      }
    }
    if choices != nil {
      page.load("credentials", key: hostID) { await setup.loadDetected(hostID: hostID) }
      if let state = HarnessFixAdapter.sheet(
        fix.phase, detail: detail, isChecking: fix.isChecking)
      {
        page.show(
          HarnessFixSheet(
            state: state,
            actions: HarnessFixActions(
              checkAgain: asyncAction { await fix.checkAgain(detail: detail, hostID: hostID) },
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
              }, close: close)))
        return
      }
    }
    let (context, title) = (page.context, "Authenticate \(detail.name)")
    let detectionError: String? =
      if case .failed(let error) = setup.detected[hostID] {
        "Couldn’t check credentials on \(detail.hostName). \(error.message)"
      } else { nil }
    let detectionSettled = !(setup.detected[hostID]?.isPending ?? true)
    if let choices,
      local.manual || (detectionSettled && !(choices.managedGateway || choices.personal))
    {
      page.show(manualPane(title: title, detectionError: detectionError, in: context))
      return
    }
    let column = NativeStack(
      spacing: 14, insets: .init(16), views: [header(title, spacing: 8, in: context)])
    if let choices {
      if detectionSettled {
        if let detectionError { column.append(context.formDetail(detectionError)) }
        let managed = choices.managedGateway && (local.prefersManaged || !choices.personal)
        let section = context.formSection(
          "Choose a credential for \(detail.name) on \(detail.hostName)")
        func card(_ title: String, _ desc: String, selected: Bool, _ select: @escaping VoidAction)
          -> NativeView
        {
          let button = ContentAction(
            title, symbol: selected ? "checkmark.circle.fill" : "circle", in: context,
            action: select)
          button.setAccessibilitySelectedValue(selected)
          return NativeStack(
            spacing: 4, alignment: .start, views: [button, context.formDetail(desc)])
        }
        if choices.managedGateway {
          section.append(
            card(
              "Managed gateway", "Use a Databricks-managed credential through Unity Gateway.",
              selected: managed
            ) { local.prefersManaged = true })
        }
        if choices.personal {
          section.append(
            card("Personal subscription", "Sign in with your own subscription.", selected: !managed)
            { local.prefersManaged = false })
        }
        section.append(
          ContentAction("Use an API key or gateway URL instead", in: context) {
            local.manual = true
          }.named("harness-auth-manual"))
        column.append(section)
        column.append(
          ContentAction("Continue", in: context) {
            local.prefersManaged = managed
            if managed { fix.beginManagedGateway() } else { personal() }
          }.named("harness-auth-continue"))
      } else {
        column.append(LoadingCaptionView(title: "Checking sign-in options…"))
      }
    } else {
      column.append(context.formDetail("Sign-in is unavailable on this host."))
    }
    page.show(NativeScrollPane(content: column))
  }
  private func header(_ title: String, spacing: CGFloat, in context: ViewContext) -> NativeStack {
    NativeStack.filling(
      .horizontal, spacing: spacing,
      head: [ContentAction("Close", in: context, action: close).named("harness-auth-close")],
      fill: context.formHeading(title))
  }
  private func manualPane(title: String, detectionError: String?, in context: ViewContext)
    -> NativeScrollPane
  {
    let form = HarnessCredentialForm(
      hostName: detail.hostName, loginCommand: nil,
      adoptableSource: adoptableHarnessCredential(
        harness: detail.harness, detected: setup.detected[hostID]?.value ?? [])?.source,
      isSaving: setup.isSavingCredential
    ) { choice in
      local.manual = true
      storeHarnessCredential(
        choice, in: setup, harness: detail.harness, label: detail.name, hostID: hostID)
    }
    let pane =
      local.manualPane
      ?? NativeScrollPane(
        content: NativeStack(
          spacing: 12, insets: .init(16),
          views: [
            header(title, spacing: 10, in: context), local.detectionSlot, local.formSlot,
            local.messagesSlot,
          ]))
    local.manualPane = pane
    local.formSlot.mount(form, in: context)
    local.detectionSlot.content = detectionError.map { context.formDetail($0) }
    local.messagesSlot.content = NativeStack(
      spacing: 8,
      views: [setup.notice, setup.error?.message].compactMap(\.self).map { context.formDetail($0) })
    return pane
  }
  func stop() { fix.cancel() }
}
struct CreateAgentContainer: PageAdapter {
  let store: CustomAgentsStore
  var title = "Create Custom Agent"
  var saveLabel = "Create"
  var notice: String?
  let allowsImport: Bool
  let created: @MainActor (ManagedAgent) -> Void
  let drafted: @MainActor (AgentDraft) -> Void
  let cancel: VoidAction
  var identity: AnyHashable { ObjectIdentifier(store) }
  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    let importBundle: VoidAction? =
      if allowsImport { { importAgentBundle(in: context, store: store, imported: created) } } else {
        nil
      }
    page.show(
      CreateAgentSheet(
        harnesses: CustomAgentsAdapter.harnesses, title: title, saveLabel: saveLabel,
        notice: notice, isSaving: store.isSaving, errorMessage: store.error?.message,
        problem: CustomAgentsAdapter.problem,
        save: { drafted(CustomAgentsAdapter.draft($0)) }, importBundle: importBundle,
        cancel: cancel))
  }
  func stop() { store.dismissMessages() }
}
func importAgentBundle(
  in context: ViewContext, store: CustomAgentsStore?,
  imported: @escaping @MainActor (ManagedAgent) -> Void
) {
  let install: @MainActor (URL) async -> Void = { url in
    guard let store else { return }
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    do {
      if let agent = await store.importBundle(
        try Data(contentsOf: url), filename: url.lastPathComponent)
      {
        imported(agent)
      }
    } catch {
      store.recordImportFailure(
        "Could not read \(url.lastPathComponent): \(error.localizedDescription)")
    }
  }
  #if os(macOS)
    guard let window = unsafe context.presentationAnchor?.window else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.gzip]
    panel.beginSheetModal(for: window) { response in
      if response == .OK, let url = panel.url { Task { await install(url) } }
    }
  #else
    guard let anchor = context.presentationAnchor else { return }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.gzip])
    let selection = AgentBundleSelection(finish: asyncAction(install))
    selection.attach(to: picker)
    anchor.presentFromFront(picker)
  #endif
}
#if !os(macOS)
  private final class AgentBundleSelection: NSObject, UIDocumentPickerDelegate {
    private static let pending =
      NSMapTable<UIDocumentPickerViewController, AgentBundleSelection>.weakToStrongObjects()
    private var finish: (@MainActor (URL) -> Void)?

    init(finish: @escaping @MainActor (URL) -> Void) {
      self.finish = finish
      super.init()
    }

    func attach(to controller: UIDocumentPickerViewController) {
      controller.delegate = self
      Self.pending.setObject(self, forKey: controller)
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      if let url = urls.first { finish?(url) }
      release(controller)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      release(controller)
    }

    private func release(_ controller: UIDocumentPickerViewController) {
      finish = nil
      Self.pending.removeObject(forKey: controller)
    }
  }
#endif
