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

extension CreateAgentSheet: PageContent {}
extension CustomAgentsSettingsSection: PageContent {}

/// The create-agent sheet over a ``CustomAgentsStore``: saves the form as the caller's agent,
/// or installs a picked `.tar.gz` bundle, then hands the new agent back.
struct CreateAgentContainer: PageAdapter {
  let store: CustomAgentsStore
  var title = "Create Custom Agent"
  var saveLabel = "Create"
  var notice: String?
  let allowsImport: Bool
  let created: @MainActor (ManagedAgent) -> Void
  /// When set, Create hands the form back unsaved (it uploads with the new session, as on the
  /// web) instead of installing it.
  var drafted: (@MainActor (AgentDraft) -> Void)?
  let cancel: @MainActor () -> Void

  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(store) }

  func render(in page: PageAdapterContent<Self>) {
    let context = page.context
    page.show(
      CreateAgentSheet(
        harnesses: CustomAgentsAdapter.harnesses, title: title, saveLabel: saveLabel,
        notice: notice, isSaving: store.isSaving, errorMessage: store.error?.message,
        problem: CustomAgentsAdapter.problem,
        save: { form in
          if let drafted {
            drafted(CustomAgentsAdapter.draft(form))
            return
          }
          Task {
            if let agent = await store.create(CustomAgentsAdapter.draft(form)) { created(agent) }
          }
        },
        importBundle: importBundle(in: context),
        cancel: cancel))
  }

  func stop() { store.dismissMessages() }

  private func importBundle(in context: NativeViewContext) -> (@MainActor () -> Void)? {
    guard allowsImport else { return nil }
    return { importAgentBundle(in: context, store: store, imported: created) }
  }
}

/// Installs one gzip bundle picked from the current sheet or workspace.
func importAgentBundle(
  in context: NativeViewContext, store: CustomAgentsStore?,
  imported: @escaping @MainActor (ManagedAgent) -> Void
) {
  let finish = bundleImportFinished(store: store, imported: imported)
  #if os(macOS)
    guard let window = unsafe context.presentationAnchor?.window else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.gzip]
    panel.beginSheetModal(for: window) { response in
      if response == .OK, let url = panel.url { finish(.success(url)) }
    }
  #else
    guard let anchor = context.presentationAnchor else { return }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.gzip])
    let selection = AgentBundleSelection(frame: .zero)
    selection.isHidden = true
    selection.finish = finish
    // The picker keeps its delegate only while its sheet exists.
    picker.view.addSubview(selection)
    picker.delegate = selection
    anchor.presentFromFront(picker)
  #endif
}

#if os(iOS)
  private final class AgentBundleSelection: UIView, UIDocumentPickerDelegate {
    var finish: (@MainActor (Result<URL, any Error>) -> Void)?

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      if let url = urls.first { finish?(.success(url)) }
      finish = nil
    }
  }
#endif

/// What the file importer does with its answer.
func bundleImportFinished(
  store: CustomAgentsStore?, imported: @escaping @MainActor (ManagedAgent) -> Void
) -> @MainActor (Result<URL, any Error>) -> Void {
  { result in Task { await bundlePicked(result, store: store, imported: imported) } }
}

/// Installs the bundle picked in the file importer, or records why the importer failed.
func bundlePicked(
  _ result: Result<URL, any Error>, store: CustomAgentsStore?,
  imported: @MainActor (ManagedAgent) -> Void
) async {
  guard let store else { return }
  switch result {
  case .success(let url):
    if let agent = await CustomAgentsBundle.install(url, store: store) { imported(agent) }
  case .failure(let error):
    store.recordImportFailure(error.localizedDescription)
  }
}

/// Reads a picked bundle and installs it.
enum CustomAgentsBundle {
  static func install(_ url: URL, store: CustomAgentsStore) async -> ManagedAgent? {
    let accessing = url.startAccessingSecurityScopedResource()
    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch {
      store.recordImportFailure(
        "Could not read \(url.lastPathComponent): \(error.localizedDescription)")
      return nil
    }
    return await store.importBundle(data, filename: url.lastPathComponent)
  }
}

/// Settings > Custom agents for one server: the server's agents, yours with Create, and an
/// editor with Delete. Self-contained: give it the server's connection.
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
  /// - Parameters:
  ///   - connection: The server whose agents show.
  ///   - isSupported: The server lists and reads agents (`agent_detail`).
  ///   - canEdit: The server also changes an agent's configuration (`agent_config_edit`).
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
    var errors: [String] = []
    for load in [store.serverAgents, store.myAgents] {
      if case .failed(let error) = load { errors.append(error.message) }
    }
    if local.editingID != nil, case .failed(let error) = store.config {
      errors.append(error.message)
    }
    if let error = store.error { errors.append(error.message) }
    let editing = local.editingID == nil ? nil : store.config.value.map(CustomAgentsAdapter.form)
    return CustomAgentsSettingsState(
      serverAgents: CustomAgentsAdapter.rows(store.serverAgents.value ?? []),
      myAgents: CustomAgentsAdapter.rows(store.myAgents.value ?? []),
      isLoading: store.serverAgents == .loading || store.myAgents == .loading,
      editing: editing, isLoadingConfig: local.editingID != nil && store.config == .loading,
      harnesses: CustomAgentsAdapter.harnesses, isSaving: store.isSaving,
      errorMessage: errors.isEmpty ? nil : errors.joined(separator: "\n"),
      inUseMessage: store.inUseMessage)
  }

  private func actions(_ store: CustomAgentsStore) -> CustomAgentsSettingsActions {
    var openEditor: (@MainActor (CustomAgentRow) -> Void)?
    if canEdit { openEditor = { row in edit(row.id, store: store) } }
    return CustomAgentsSettingsActions(
      create: {
        store.dismissMessages()
        local.isCreating = true
      },
      edit: openEditor,
      save: { form in
        Task {
          if await store.save(CustomAgentsAdapter.edit(form)) { await store.load() }
        }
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
