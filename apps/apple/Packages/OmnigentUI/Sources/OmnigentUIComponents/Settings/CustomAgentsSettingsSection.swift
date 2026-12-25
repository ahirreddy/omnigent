public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One agent in Settings > Custom agents.
nonisolated public struct CustomAgentRow: Identifiable, Hashable, Sendable {
  /// Agent id.
  public let id: String
  /// Display name.
  public let name: String
  /// Optional description.
  public let description: String?
  /// Harness label.
  public let harness: String
  /// Creation timestamp.
  public let created: Date?
  /// Last edited timestamp.
  public let edited: Date?
  /// Creates a row.
  public init(
    id: String, name: String, description: String?, harness: String, created: Date?, edited: Date?
  ) {
    (self.id, self.name, self.description) = (id, name, description)
    (self.harness, self.created, self.edited) = (harness, created, edited)
  }
}
/// An MCP server in an agent's configuration.
nonisolated public struct CustomAgentMCPServer: Identifiable, Hashable, Sendable {
  /// Tool name.
  public let id: String
  /// Transport and command/URL summary.
  public let summary: String
  /// Whether the server can be edited or removed here.
  public let isEditable: Bool
  /// Initial editor payload.
  public var edit: MCPServerEdit?
  /// Creates a server.
  public init(id: String, summary: String, isEditable: Bool, edit: MCPServerEdit? = nil) {
    (self.id, self.summary, self.isEditable, self.edit) = (id, summary, isEditable, edit)
  }
}
/// Editable configuration of one of the caller's agents.
nonisolated public struct CustomAgentConfigForm: Hashable, Sendable {
  /// Agent id.
  public var id: String
  /// Agent name (read-only).
  public var name: String
  /// Agent description.
  public var description: String
  /// System instructions.
  public var instructions: String
  /// Model identifier.
  public var model: String
  /// Harness id.
  public var harness: String
  /// Configured MCP servers.
  public var mcpServers: [CustomAgentMCPServer]
  /// MCP servers marked for removal.
  public var removedMCPServers: Set<String> = []
  /// Added or edited MCP servers keyed by name.
  public var mcpEdits: [String: MCPServerEdit] = [:]
  /// Creates the form.
  public init(
    id: String, name: String, description: String, instructions: String, model: String,
    harness: String, mcpServers: [CustomAgentMCPServer]
  ) {
    (self.id, self.name, self.description, self.instructions) = (
      id, name, description, instructions
    )
    (self.model, self.harness, self.mcpServers) = (model, harness, mcpServers)
  }
}
/// State for Settings > Custom agents.
public struct CustomAgentsSettingsState: Equatable, Sendable {
  /// Read-only server agents.
  public var serverAgents: [CustomAgentRow]
  /// Caller's personal agents.
  public var myAgents: [CustomAgentRow]
  /// Whether lists are still loading.
  public var isLoading: Bool
  /// Active agent editor form, if open.
  public var editing: CustomAgentConfigForm?
  /// Whether the editor configuration is loading.
  public var isLoadingConfig: Bool
  /// Available harnesses for agents.
  public var harnesses: [AgentHarnessOption]
  /// Whether a save or removal is in flight.
  public var isSaving: Bool
  /// Load or save error message.
  public var errorMessage: String?
  /// Server explanation when sessions still use an agent being removed.
  public var inUseMessage: String?
  /// Creates the state.
  public init(
    serverAgents: [CustomAgentRow] = [], myAgents: [CustomAgentRow] = [], isLoading: Bool = false,
    editing: CustomAgentConfigForm? = nil, isLoadingConfig: Bool = false,
    harnesses: [AgentHarnessOption] = [], isSaving: Bool = false, errorMessage: String? = nil,
    inUseMessage: String? = nil
  ) {
    (self.serverAgents, self.myAgents, self.isLoading) = (serverAgents, myAgents, isLoading)
    (self.editing, self.isLoadingConfig, self.harnesses) = (editing, isLoadingConfig, harnesses)
    (self.isSaving, self.errorMessage, self.inUseMessage) = (isSaving, errorMessage, inUseMessage)
  }
}
/// Actions for Settings > Custom agents.
public struct CustomAgentsSettingsActions {
  /// Opens the create sheet.
  public var create: @MainActor () -> Void
  /// Opens an agent for editing, or `nil` when unsupported.
  public var edit: (@MainActor (CustomAgentRow) -> Void)?
  /// Saves the editor form.
  public var save: @MainActor (CustomAgentConfigForm) -> Void
  /// Removes an agent; `force` removes one sessions still use.
  public var remove: @MainActor (String, Bool) -> Void
  /// Closes the editor.
  public var closeEditor: @MainActor () -> Void
  /// Creates the actions.
  public init(
    create: @escaping @MainActor () -> Void, edit: (@MainActor (CustomAgentRow) -> Void)?,
    save: @escaping @MainActor (CustomAgentConfigForm) -> Void,
    remove: @escaping @MainActor (String, Bool) -> Void,
    closeEditor: @escaping @MainActor () -> Void
  ) {
    (self.create, self.edit, self.save) = (create, edit, save)
    (self.remove, self.closeEditor) = (remove, closeEditor)
  }
}
/// Searchable built-in and personal agent lists, and the caller's agent editor.
public struct CustomAgentsSettingsSection: SettingsContent {
  private let state: CustomAgentsSettingsState
  private let actions: CustomAgentsSettingsActions
  /// Pairs the server's custom agents with the actions available to this user.
  public init(state: CustomAgentsSettingsState, actions: CustomAgentsSettingsActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the agent list and its editing controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let draft = AgentSettingsDraft(input: input, ctx: context)
      return ObservedContent(
        { draft.screen },
        {
          switch $0 {
          case .list: draft.list()
          case .loading: draft.editor(nil)
          case .editing(let form): draft.editor(.local(form))
          }
        })
    }
  }
  /// Applies server changes while keeping the current agent draft.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }
  private enum Screen: Equatable {
    case list, loading
    case editing(CustomAgentConfigForm)
  }
  private struct AgentSettingsDraft {
    let input: NativeValue<CustomAgentsSettingsSection>
    let ctx: NativeViewContext
    private let search = NativeValue.local("")
    private let pendingRemoval = NativeValue<String?>.local(nil)
    private var state: CustomAgentsSettingsState { input.value.state }
    private var actions: CustomAgentsSettingsActions { input.value.actions }
    var screen: Screen {
      state.editing.map(Screen.editing) ?? (state.isLoadingConfig ? .loading : .list)
    }
    func list() -> NativeView {
      let section = ctx.group([
        SearchField("Search agents", text: search, identifier: "custom-agent-search").makeView(
          in: ctx)
      ])
      return ctx.scrollPage([section, messages(), ObservedContent { agentLists() }])
    }
    private func agentLists() -> NativeView {
      let create = ctx.actionButton(
        "Create", symbol: "plus", id: "custom-agent-create", action: actions.create)
      var rows: [NativeView] = [ctx.bar([create], leading: ctx.formHeading("Yours"))]
      if state.isLoading && state.myAgents.isEmpty {
        rows.append(LoadingCaptionView(title: "Loading…"))
      }
      for agent in filter(state.myAgents) {
        let trailing: [NativeView] =
          actions.edit.map { edit in
            [ctx.actionButton("Edit…", id: "custom-agent-edit-\(agent.name)") { edit(agent) }]
          } ?? []
        rows.append(
          ContentMenuHost(settingsRow(label(agent), trailing: trailing, spacing: 10)) { _ in
            [.item("Delete…", symbol: "trash") { remove(agent.id, name: agent.name) }]
          })
      }
      if !state.isLoading && state.myAgents.isEmpty {
        rows.append(
          ctx.formDetail("No custom agents yet. Create one to keep it available for new sessions."))
      }
      var builtin = filter(state.serverAgents).map(label)
      if !state.isLoading && state.serverAgents.isEmpty {
        builtin.append(ctx.formDetail("No server agents."))
      }
      return vStack(16, [ctx.group(rows), ctx.group("Built-in & Server Agents", builtin)])
    }
    private func label(_ agent: CustomAgentRow) -> NativeView {
      let stack = vStack(2, [ctx.caption(agent.name)])
      if let description = agent.description, !description.isEmpty {
        stack.append(
          contentLabel(description, font: ctx.font(.caption1), color: .secondaryText, lines: 2))
      }
      var parts = [agent.harness]
      if let created = agent.created {
        parts.append("Created \(created.formatted(date: .abbreviated, time: .omitted))")
      }
      if let edited = agent.edited {
        parts.append("Edited \(edited.formatted(date: .abbreviated, time: .omitted))")
      }
      let summary = parts.joined(separator: " \u{00B7} ")
      stack.append(ctx.formDetail(summary))
      stack.configureAccessibility(
        id: "custom-agent-\(agent.name)",
        label: [agent.name, agent.description, summary].compactMap(\.self).joined(separator: ", "))
      return stack
    }
    private func filter(_ agents: [CustomAgentRow]) -> [CustomAgentRow] {
      let needle = search.value.trimmedSpaces.lowercased()
      return needle.isEmpty
        ? agents
        : agents.filter { "\($0.name) \($0.description ?? "")".lowercased().contains(needle) }
    }
    private func remove(_ id: String, name: String) {
      ctx.confirm(
        "Delete \(name)?", message: "New sessions can no longer use it.", accept: "Delete",
        destructive: true
      ) {
        pendingRemoval.value = id
        actions.remove(id, false)
      }
    }
    private func messages() -> NativeView {
      ObservedContent {
        var views: [NativeView] = []
        if let error = state.errorMessage {
          views.append(ctx.errorView(error).named("custom-agent-error"))
        }
        if let inUse = state.inUseMessage, let id = pendingRemoval.value {
          views.append(ctx.warningView(inUse, filled: true))
          views.append(ContentAction("Remove Anyway", in: ctx) { actions.remove(id, true) })
        }
        return vStack(8, views)
      }
    }
    func editor(_ form: NativeValue<CustomAgentConfigForm>?) -> NativeView {
      let back = ctx.backButton("Custom Agents", action: actions.closeEditor)
      guard let form else {
        return vStack(
          14, insets: ContentInsets(16), [back, messages(), LoadingCaptionView(title: "Loading…")])
      }
      let harness = ObservedContent(
        { state.harnesses },
        { options in
          var choices = options.map(\.id)
          if !choices.contains(form.value.harness) { choices.append(form.value.harness) }
          return ctx.choiceRow(
            "Harness", id: "custom-agent-harness", selection: form.harness, choices: choices
          ) {
            id in options.first { $0.id == id }?.label ?? id
          }
        })
      let instructions = ContentField(
        "Instructions", text: form.instructions, lines: 6...20, in: ctx)
      let delete = ContentAction("Delete Agent…", in: ctx) {
        remove(form.value.id, name: form.value.name)
      }
      let save = ctx.submitButton(
        "Save", id: "custom-agent-save",
        enabled: { !state.isSaving && form.value != state.editing },
        action: { actions.save(form.value) })
      return ctx.scrollPage(
        [
          back, messages(),
          ctx.group(
            form.value.name,
            [
              ctx.fieldRow("Description", text: form.description), harness,
              ctx.fieldRow("Model", text: form.model),
            ]),
          ctx.group("Instructions", [instructions]), agentMCPSection(form: form, in: ctx),
          ctx.bar([ctx.spinner(.readOnly { state.isSaving }), save], leading: delete),
        ], spacing: 14)
    }
  }
}
private struct MCPServerSnapshot: Equatable {
  let stored: [CustomAgentMCPServer]
  let removed: Set<String>
  let added: [MCPServerEdit]
  init(_ form: CustomAgentConfigForm) {
    (stored, removed) = (form.mcpServers, form.removedMCPServers)
    added = form.mcpEdits.values.filter(\.isNew).sorted { $0.name < $1.name }
  }
}
private func agentMCPSection(form: NativeValue<CustomAgentConfigForm>, in ctx: NativeViewContext)
  -> NativeView
{
  func open(_ server: MCPServerEdit) {
    let title = server.isNew ? "Add MCP Server" : "Edit \(server.name)"
    ctx.presentSheet(title, size: CGSize(width: 460, height: 460), showsDone: false) { sheet in
      let taken = Set(form.value.mcpServers.map(\.id)).union(form.value.mcpEdits.keys).subtracting([
        server.originalName
      ])
      return MCPServerEditorSheet(
        server: server, taken: taken,
        save: { edited in
          if !server.originalName.isEmpty, server.originalName != edited.name {
            form.value.mcpEdits[server.originalName] = nil
          }
          form.value.mcpEdits[edited.name] = edited
          sheet.dismiss()
        }, cancel: sheet.dismiss
      ).makeView(in: sheet)
    }
  }
  return ObservedContent(
    { MCPServerSnapshot(form.value) },
    { servers in
      let add = ctx.actionButton("Add", symbol: "plus", id: "custom-agent-add-mcp") {
        open(MCPServerEdit(isNew: true))
      }
      var rows = [ctx.bar([add], leading: ctx.formHeading("MCP Servers"))]
      if servers.stored.isEmpty, servers.added.isEmpty { rows.append(ctx.formDetail("None")) }
      for item in servers.stored {
        let removed = servers.removed.contains(item.id)
        let name = NativeLabel(item.id, font: ctx.font(.body))
        if removed {
          name.attributedText = NSAttributedString(
            string: item.id, attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
          name.describeContent("\(item.id), removed")
        }
        let label = vStack(2, [name, ctx.formDetail(item.summary)])
        guard item.isEditable else {
          rows.append(label)
          continue
        }
        var buttons: [NativeView] = []
        if !removed, let edit = item.edit {
          buttons.append(
            ContentAction("Edit…", in: ctx) { open(form.value.mcpEdits[item.id] ?? edit) })
        }
        buttons.append(
          ContentAction(removed ? "Keep" : "Remove", in: ctx) {
            form.value.removedMCPServers.toggle(item.id)
          })
        rows.append(ctx.bar(buttons, leading: label))
      }
      for edit in servers.added {
        rows.append(
          ctx.bar(
            [
              ContentAction("Edit…", in: ctx) { open(edit) },
              ContentAction("Remove", in: ctx) { form.value.mcpEdits[edit.name] = nil },
            ], leading: ctx.caption(edit.name, detail: "New")))
      }
      return ctx.group(rows)
    })
}
/// A stored header or environment variable in the MCP server editor.
nonisolated public struct MCPCredentialEdit: Identifiable, Hashable, Sendable {
  /// Pending action for a stored credential.
  public enum Action: Hashable, Sendable {
    case keep, replace, remove
  }
  /// Stable row identifier within the editor.
  public let id = UUID()
  /// Header or variable name.
  public var name: String
  /// Replacement value when ``action`` is ``Action/replace``.
  public var value: String
  /// Selected edit action.
  public var action: Action
  /// Whether the server already stores this credential.
  public var existing: Bool
  /// Creates a credential row.
  public init(name: String, value: String = "", action: Action = .keep, existing: Bool) {
    (self.name, self.value, self.action, self.existing) = (name, value, action, existing)
  }
}
/// An MCP server being added to or changed in an agent.
nonisolated public struct MCPServerEdit: Identifiable, Hashable, Sendable {
  /// Tool name.
  public var name: String
  /// Stored or last saved name; empty for a new server.
  public var originalName: String
  /// Whether this server is not yet on the server.
  public var isNew: Bool
  /// Transport kind (`http` or `stdio`).
  public var transport: String
  /// Optional description.
  public var description: String
  /// Endpoint URL for `http`.
  public var url: String
  /// Executable command for `stdio`.
  public var command: String
  /// Space-separated arguments for `stdio`.
  public var arguments: String
  /// Headers (`http`) or environment variables (`stdio`).
  public var credentials: [MCPCredentialEdit]
  /// Editor identity: stored name, or typed name for a new server.
  public var id: String { originalName.isEmpty ? "new:\(name)" : originalName }
  /// Creates an edit.
  public init(
    name: String = "", originalName: String = "", isNew: Bool, transport: String = "http",
    description: String = "", url: String = "", command: String = "", arguments: String = "",
    credentials: [MCPCredentialEdit] = []
  ) {
    (self.name, self.originalName, self.isNew) = (name, originalName, isNew)
    (self.transport, self.description, self.url) = (transport, description, url)
    (self.command, self.arguments, self.credentials) = (command, arguments, credentials)
  }
}
struct MCPServerEditorSheet: SettingsContent {
  let server: MCPServerEdit
  let taken: Set<String>
  let save: @MainActor (MCPServerEdit) -> Void
  let cancel: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let edit = NativeValue.local(server)
    let error = ObservedContent { Self.problem(in: edit.value, taken: taken).map(ctx.errorView) }
    let done = ctx.submitButton(
      "Done", id: "mcp-server-done", primary: true,
      enabled: { Self.problem(in: edit.value, taken: taken) == nil },
      action: { save(Self.finished(edit.value)) })
    return ctx.sheetLayout(
      heading: ctx.formHeading(server.isNew ? "Add MCP Server" : "Edit \(server.name)"),
      body: vStack(16, [serverSection(edit, in: ctx), credentials(edit, in: ctx), error]),
      footer: ctx.bar([ctx.cancelButton(action: cancel), done]))
  }
  private func serverSection(_ edit: NativeValue<MCPServerEdit>, in ctx: NativeViewContext)
    -> NativeView
  {
    let values = ctx.setting(\.isEnabled, ctx.isEnabled && server.isNew)
    return settingsForm(in: values) { col in
      let transport = col.choice(
        "Transport", identifier: "mcp-server-transport", selection: edit.transport,
        choices: ["http", "stdio"]
      ) { $0 == "http" ? "HTTP" : "Command" }
      let address = ObservedContent(
        { edit.value.transport },
        {
          $0 == "http"
            ? ctx.fieldRow("URL", placeholder: "https://example.com/mcp", text: edit.url)
            : vStack(
              10,
              [
                ctx.fieldRow("Command", placeholder: "npx", text: edit.command),
                ctx.fieldRow("Arguments", placeholder: "-y @scope/server", text: edit.arguments),
              ])
        })
      return [
        ctx.group([
          values.fieldRow("Name", placeholder: "docs", text: edit.name), transport, address,
          ctx.fieldRow("Description", text: edit.description),
        ])
      ]
    }
  }
  private func credentials(_ edit: NativeValue<MCPServerEdit>, in ctx: NativeViewContext)
    -> NativeView
  {
    let title = ObservedContent(
      { edit.value.transport }, { ctx.formHeading($0 == "http" ? "Headers" : "Environment") })
    let add = ctx.actionButton("Add", symbol: "plus", id: "mcp-credential-add") {
      edit.value.credentials.append(MCPCredentialEdit(name: "", action: .replace, existing: false))
    }
    let fields = ObservedContent(
      { edit.value.credentials.map(\.id) },
      { ids in
        guard !ids.isEmpty else { return nil }
        return ctx.group(
          ids.map { id in
            let credential = NativeValue<MCPCredentialEdit>(
              {
                edit.value.credentials.first { $0.id == id }
                  ?? MCPCredentialEdit(name: "", existing: false)
              },
              { next in
                if let idx = edit.value.credentials.firstIndex(where: { $0.id == id }) {
                  edit.value.credentials[idx] = next
                }
              })
            return credentialRow(credential, in: ctx) {
              edit.value.credentials.removeAll { $0.id == id }
            }
          })
      })
    return vStack(
      8,
      [
        ctx.bar([add], leading: title), fields,
        ctx.formDetail("Stored values are never shown. Keep them, replace them or remove them."),
      ])
  }
  private func credentialRow(
    _ credential: NativeValue<MCPCredentialEdit>, in ctx: NativeViewContext,
    remove: @escaping @MainActor () -> Void
  ) -> NativeView {
    let existing = credential.value.existing
    let name = ContentField("Name", text: credential.name, in: ctx)
    name.setEditable(ctx.isEnabled && !existing)
    let value = ObservedContent(
      { credential.value.action },
      {
        $0 == .replace || !existing
          ? ContentField("Value", text: credential.field(\.value), secure: true, in: ctx)
          : ctx.formDetail($0 == .remove ? "Removed" : "Stored")
      })
    let menu = NativeMenuButton()
    menu.show("Change", symbol: platformValue(mac: "", ios: "chevron.down"))
    menu.isEnabled = ctx.isEnabled
    menu.items = {
      (existing ? [NativeMenuItem(title: "Keep") { credential.value.action = .keep }] : []) + [
        NativeMenuItem(title: "Replace") { credential.value.action = .replace },
        NativeMenuItem(title: "Remove") {
          if existing { credential.value.action = .remove } else { remove() }
        },
      ]
    }
    let row = NativeStack(.horizontal, spacing: 8)
    row.append(name, share: 1)
    row.append(value, share: 1)
    row.append(menu)
    return row
  }
  static func finished(_ edit: MCPServerEdit) -> MCPServerEdit {
    var saved = edit
    (saved.name, saved.url, saved.command) = (
      saved.name.trimmedSpaces, saved.url.trimmedSpaces, saved.command.trimmedSpaces
    )
    if saved.isNew { saved.originalName = saved.name }
    return saved
  }
  static func problem(in edit: MCPServerEdit, taken: Set<String>) -> String? {
    let name = edit.name.trimmedSpaces
    if name.isEmpty { return "Name the server." }
    if taken.contains(name) { return "Another MCP server has this name." }
    if edit.transport == "http" {
      let url = URLComponents(string: edit.url.trimmedSpaces)
      guard let scheme = url?.scheme?.lowercased(), ["http", "https"].contains(scheme),
        url?.host?.isEmpty == false
      else { return "Use an HTTP or HTTPS URL." }
    } else if edit.command.trimmedSpaces.isEmpty {
      return "Enter the command."
    }
    if edit.credentials.contains(where: { $0.name.trimmedSpaces.isEmpty }) {
      return "Name each \(edit.transport == "http" ? "header" : "variable")."
    }
    return nil
  }
}
/// A host the Harnesses section can show.
public struct HarnessesSettingsHost: Identifiable, Equatable, Sendable {
  /// Host id.
  public let id: String
  /// Display name.
  public let name: String
  /// Whether the host is online.
  public let isOnline: Bool
  /// Creates a host.
  public init(id: String, name: String, isOnline: Bool) {
    (self.id, self.name, self.isOnline) = (id, name, isOnline)
  }
}
/// One harness on the selected host.
public struct HarnessesSettingsRow: Identifiable, Equatable, Sendable {
  /// Harness id.
  public let id: String
  /// Display name.
  public let name: String
  /// One-line summary.
  public let description: String
  /// Status line, or `nil` when unreported.
  public let status: String?
  /// Whether the harness is ready.
  public let isReady: Bool
  /// Whether to offer the Set Up action.
  public let needsSetup: Bool
  /// Creates a row.
  public init(
    id: String, name: String, description: String, status: String?, isReady: Bool, needsSetup: Bool
  ) {
    (self.id, self.name, self.description) = (id, name, description)
    (self.status, self.isReady, self.needsSetup) = (status, isReady, needsSetup)
  }
}
/// The Harnesses section of the server settings.
public struct HarnessesSettingsState: Equatable, Sendable {
  /// Hosts, online first.
  public var hosts: [HarnessesSettingsHost]
  /// Selected host id.
  public var selectedHostID: String?
  /// Harnesses on the selected host.
  public var rows: [HarnessesSettingsRow]
  /// Whether hosts or harnesses are loading.
  public var isLoading: Bool
  /// Load failure message, if any.
  public var errorMessage: String?
  /// Creates the state.
  public init(
    hosts: [HarnessesSettingsHost] = [], selectedHostID: String? = nil,
    rows: [HarnessesSettingsRow] = [], isLoading: Bool = false, errorMessage: String? = nil
  ) {
    (self.hosts, self.selectedHostID, self.rows) = (hosts, selectedHostID, rows)
    (self.isLoading, self.errorMessage) = (isLoading, errorMessage)
  }
}
/// What the Harnesses section can do.
public struct HarnessesSettingsActions {
  /// Selects another host.
  public var selectHost: @MainActor (String) -> Void
  /// Opens the setup sheet for a harness on the selected host.
  public var setUp: @MainActor (HarnessesSettingsRow) -> Void
  /// Refreshes host readiness.
  public var refresh: @MainActor () -> Void
  /// Opens a harness's details; `nil` hides Details buttons.
  public var open: (@MainActor (HarnessesSettingsRow) -> Void)?
  /// Creates the actions.
  public init(
    selectHost: @escaping @MainActor (String) -> Void,
    setUp: @escaping @MainActor (HarnessesSettingsRow) -> Void,
    refresh: @escaping @MainActor () -> Void,
    open: (@MainActor (HarnessesSettingsRow) -> Void)? = nil
  ) { (self.selectHost, self.setUp, self.refresh, self.open) = (selectHost, setUp, refresh, open) }
}
/// Searchable list of coding harnesses and their readiness on the selected host.
public struct HarnessesSettingsSection: SettingsContent {
  private let state: HarnessesSettingsState
  private let actions: HarnessesSettingsActions
  /// Creates the harnesses settings section.
  public init(state: HarnessesSettingsState, actions: HarnessesSettingsActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Creates the searchable list of harnesses.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let (query, configured) = (NativeValue.local(""), NativeValue.local(false))
      let hosts = ObservedContent(
        { input.value.state.hosts },
        { hosts in
          context.choiceRow(
            "Host", id: "harness-settings-host",
            selection: NativeValue(
              { input.value.state.selectedHostID ?? "" }, { input.value.actions.selectHost($0) }),
            choices: hosts.isEmpty ? [""] : hosts.map(\.id)
          ) { id in
            guard let host = hosts.first(where: { $0.id == id }) else { return "No hosts" }
            return host.isOnline ? host.name : "\(host.name) (offline)"
          }
        })
      let noHosts = ObservedContent {
        let src = input.value.state
        return src.hosts.isEmpty && !src.isLoading
          ? context.formDetail("Connect a host to see and set up its harnesses.") : nil
      }
      let refresh = context.actionButton(
        "Refresh", symbol: "arrow.clockwise", iconOnly: true,
        help: "Check the host's harnesses again"
      ) { input.value.actions.refresh() }
      let form = settingsForm(in: context) { col in
        [
          context.group([
            hosts,
            col.choice(
              "Show", identifier: "harness-settings-filter", selection: configured, segmented: true,
              choices: [false, true]
            ) { $0 ? "Configured" : "All" },
            context.fieldRow(
              "Search", placeholder: "Search harnesses", text: query, id: "harness-settings-search"),
          ]), noHosts, context.bar([refresh], leading: context.formHeading("Harnesses")),
          ObservedContent {
            input.value.rows(query.value, configuredOnly: configured.value, in: context)
          },
        ]
      }
      return context.scrollPage([form])
    }
  }
  /// Refreshes available harnesses without replacing the search field.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }
  private func rows(_ query: String, configuredOnly: Bool, in ctx: NativeViewContext) -> NativeView
  {
    var views: [NativeView] = []
    if state.isLoading && state.rows.isEmpty { views.append(LoadingCaptionView(title: "Loading…")) }
    if let error = state.errorMessage { views.append(ctx.errorView(error)) }
    let needle = query.trimmedSpaces.lowercased()
    let visible = state.rows.filter {
      (!configuredOnly || $0.isReady)
        && (needle.isEmpty || $0.name.lowercased().contains(needle)
          || $0.description.lowercased().contains(needle))
    }
    views += visible.map { harness($0, in: ctx) }
    if visible.isEmpty && !state.rows.isEmpty {
      views.append(ctx.formDetail(Self.emptyMessage(query: query)))
    }
    return ctx.group(views)
  }
  private func harness(_ row: HarnessesSettingsRow, in ctx: NativeViewContext) -> NativeView {
    let title = vStack(
      2,
      [
        ctx.caption(row.name),
        contentLabel(row.description, font: ctx.font(.caption1), color: .secondaryText, lines: 2),
      ])
    if let status = row.status {
      title.append(
        contentCaption(
          status, symbol: row.isReady ? "checkmark.circle" : "exclamationmark.triangle", in: ctx,
          color: row.isReady ? .systemGreen : .systemOrange))
    }
    var trailing: [NativeView] = []
    if row.needsSetup {
      trailing.append(
        ctx.actionButton("Set Up…", id: "harness-settings-setup-\(row.id)") { actions.setUp(row) })
    }
    if let open = actions.open, row.status != nil {
      trailing.append(
        ctx.actionButton(
          "Details", symbol: "chevron.forward", iconOnly: true,
          id: "harness-settings-open-\(row.id)",
          help: "Show \(row.name)’s account and startup settings"
        ) { open(row) })
    }
    return settingsRow(
      leading: HarnessGlyph(harness: row.id, size: 22).makeView(in: ctx), title, trailing: trailing,
      spacing: Theme.Spacing.medium
    ).named("harness-settings-row-\(row.id)")
  }
  static func emptyMessage(query: String) -> String {
    let typed = query.trimmedSpaces
    return typed.isEmpty
      ? "No configured harnesses." : "No harnesses match \u{201C}\(typed)\u{201D}."
  }
}
/// A harness's MCP servers, skills, and plugins on a host.
public struct HarnessCatalogState: Equatable, Sendable {
  /// Catalog tabs in display order.
  public enum Tab: String, CaseIterable, Identifiable, Sendable {
    case mcpServers, skills, plugins, settings
    /// Stable tab identity.
    public var id: Self { self }
    /// Display label before any count.
    public var title: String {
      switch self {
      case .mcpServers: "MCP servers"
      case .skills: "Skills"
      case .plugins: "Plugins"
      case .settings: "Settings"
      }
    }
  }
  /// An MCP server backed directly by ``InventoryMcpServer``.
  public typealias Server = InventoryMcpServer
  /// A skill backed directly by ``InventorySkill``.
  public typealias Skill = InventorySkill
  /// A plugin backed directly by ``InventoryPlugin``.
  public typealias Plugin = InventoryPlugin
  /// MCP servers.
  public var servers: [InventoryMcpServer] = []
  /// Standalone skills.
  public var skills: [InventorySkill] = []
  /// Installed plugins.
  public var plugins: [InventoryPlugin] = []
  /// Whether skill rows open a detail page.
  public var skillsOpen = false
  /// Whether MCP server rows expand to probe tools.
  public var probesServers = false
  /// Tool probe state by MCP server id.
  public var serverProbes: [String: HarnessMcpProbe] = [:]
  /// Connection badge by MCP server id.
  public var serverStatuses: [String: HarnessMcpStatus] = [:]
  /// Pending or overridden Omnigent switches by MCP server id.
  public var serverSwitches: [String: HarnessMcpSwitch] = [:]
  /// Replacement notice for the servers list.
  public var serversNotice: String?
  /// Replacement notice for the skills list.
  public var skillsNotice: String?
  /// Replacement notice for the plugins list.
  public var pluginsNotice: String?
  /// Whether the catalog lists are still loading.
  public var isLoading = false
  /// Initial tab shown when opening the detail page.
  public var firstTab: Tab = .mcpServers
  /// Creates the state.
  public init() {}
  /// Returns `title · count` once loaded, or the bare title while loading.
  public func label(_ tab: Tab) -> String {
    let count: Int? =
      switch tab {
      case .mcpServers: servers.count
      case .skills: skills.count
      case .plugins: plugins.count
      case .settings: nil
      }
    guard let count, !isLoading else { return tab.title }
    return "\(tab.title) \u{00B7} \(count)"
  }
  /// Returns the Omnigent on/off switch for `server`, incorporating any pending write.
  public func omnigentSwitch(for server: InventoryMcpServer) -> HarnessMcpSwitch? {
    if let pending = serverSwitches[server.id] { return pending }
    guard server.switchHarness != nil else { return nil }
    return HarnessMcpSwitch(isOn: !server.isOff, isLocked: server.switchLocked)
  }
}
nonisolated extension InventorySkill {
  /// Stable row identity.
  public var id: String { name }
  /// Plugin skill identifier.
  public var sourceID: String? { sourceId }
  /// Convenience initializer matching the legacy view-state shape.
  public init(name: String, title: String, description: String = "", sourceID: String? = nil) {
    self.init(name: name, title: title, description: description, sourceId: sourceID)
  }
}
/// A skill's page: its description and `SKILL.md`, rendered as Markdown.
public struct HarnessSkillPageState: Equatable, Sendable {
  /// Requested skill name.
  public var name: String
  /// Title for the back button.
  public var backTitle: String
  /// Short description.
  public var description: String
  /// Markdown contents.
  public var content: String
  /// Whether contents hit the host size limit.
  public var truncated: Bool
  /// Loading or error notice replacing contents when non-nil.
  public var notice: String?
  /// Creates a page.
  public init(
    name: String, backTitle: String, description: String = "", content: String = "",
    truncated: Bool = false, notice: String? = nil
  ) {
    (self.name, self.backTitle, self.description) = (name, backTitle, description)
    (self.content, self.truncated, self.notice) = (content, truncated, notice)
  }
}
/// An MCP server's switch for Omnigent sessions.
public struct HarnessMcpSwitch: Equatable, Sendable {
  /// On for Omnigent sessions.
  public var isOn: Bool
  /// Locked by an organization policy.
  public var isLocked: Bool
  /// Whether a toggle change is in flight.
  public var isSaving: Bool
  /// Creates a switch.
  public init(isOn: Bool, isLocked: Bool = false, isSaving: Bool = false) {
    (self.isOn, self.isLocked, self.isSaving) = (isOn, isLocked, isSaving)
  }
}
/// Probe state for an expanded MCP server row.
public enum HarnessMcpProbe: Equatable, Sendable {
  case loading
  case notice(String)
  case tools([HarnessMcpTool], truncated: Bool)
}
/// One tool an MCP server offers.
public struct HarnessMcpTool: Equatable, Sendable, Hashable {
  /// Tool name.
  public var name: String
  /// Optional tool description.
  public var description: String?
  /// Creates a tool.
  public init(name: String, description: String? = nil) {
    (self.name, self.description) = (name, description)
  }
}
/// Connection badge on a probed MCP server row.
public struct HarnessMcpStatus: Equatable, Sendable {
  /// Badge severity tone.
  public enum Tone: Equatable, Sendable {
    case connected, attention, failed
  }
  /// Status label.
  public var label: String
  /// Badge color tone.
  public var tone: Tone
  /// Optional formatted tool count.
  public var toolCount: String?
  /// Creates a status.
  public init(label: String, tone: Tone, toolCount: String? = nil) {
    (self.label, self.tone, self.toolCount) = (label, tone, toolCount)
  }
}
func harnessCatalogList(
  _ catalog: HarnessCatalogState, tab: HarnessCatalogState.Tab,
  openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?,
  openPlugin: @escaping @MainActor (HarnessCatalogState.Plugin) -> Void,
  probeServer: (@MainActor (String) -> Void)? = nil,
  setServerEnabled: (@MainActor (String, Bool) -> Void)? = nil,
  expanded: NativeValue<Set<String>> = .local([]), in ctx: NativeViewContext
) -> NativeView {
  let rows: [NativeView] =
    switch tab {
    case .mcpServers:
      catalog.serversNotice.map { [ctx.formDetail($0)] }
        ?? catalog.servers.map {
          harnessCatalogServerRow(
            $0, in: catalog, probeServer: probeServer, setServerEnabled: setServerEnabled,
            expanded: expanded, ctx: ctx)
        }
    case .skills:
      catalog.skillsNotice.map { [ctx.formDetail($0)] }
        ?? catalog.skills.map {
          harnessSkillRow($0, opens: catalog.skillsOpen, open: openSkill, in: ctx)
        }
    case .plugins:
      catalog.pluginsNotice.map { [ctx.formDetail($0)] }
        ?? catalog.plugins.map { plugin in
          let detail = [plugin.detail, plugin.description].compactMap(\.self).joined(
            separator: " · ")
          return ctx.listLink(
            plugin.name, symbol: "powerplug", detail: detail, id: "harness-plugin-\(plugin.name)"
          ) { openPlugin(plugin) }
        }
    case .settings: []
    }
  return ctx.group(rows).named("harness-catalog-\(tab.rawValue)")
}
private func harnessCatalogServerRow(
  _ server: HarnessCatalogState.Server, in catalog: HarnessCatalogState,
  probeServer: (@MainActor (String) -> Void)?,
  setServerEnabled: (@MainActor (String, Bool) -> Void)?,
  expanded: NativeValue<Set<String>>, ctx: NativeViewContext
) -> NativeView {
  let body: NativeView
  if catalog.probesServers, !server.isOff, let probeServer {
    let open = NativeValue(
      { expanded.value.contains(server.id) },
      { if $0 { expanded.value.insert(server.id) } else { expanded.value.remove(server.id) } })
    body = harnessProbedServerRow(
      server, probe: catalog.serverProbes[server.id], status: catalog.serverStatuses[server.id],
      onProbe: probeServer, expanded: open, in: ctx)
  } else {
    body = harnessServerRow(server, in: ctx)
  }
  var trailing: [NativeView] = []
  if let current = catalog.omnigentSwitch(for: server) {
    let control = NativeToggle(
      isOn: current.isOn, label: "Enable \(server.title)", id: "harness-mcp-switch-\(server.id)")
    control.explain(current.isLocked ? "Managed by your organization" : "Omnigent sessions only")
    control.isEnabled =
      ctx.isEnabled && !current.isLocked && !current.isSaving && setServerEnabled != nil
    control.onChange = { [weak control] isOn in
      if control?.isEnabled == true { setServerEnabled?(server.id, isOn) }
    }
    control.setSmallControlSize()
    trailing.append(control)
  }
  return settingsRow(body, trailing: trailing, alignment: .start)
}
private func harnessServerRow(_ server: HarnessCatalogState.Server, in ctx: NativeViewContext)
  -> NativeView
{
  let detail = [server.detail, server.isOff ? "Off" : nil].compactMap(\.self).joined(
    separator: " · ")
  let line = settingsRow(
    leading: contentIcon("server.rack"), ctx.caption(server.title, detail: detail.nilIfEmpty)
  ).named("harness-mcp-\(server.id)")
  line.fade(server.isOff ? 0.5 : 1)
  return line
}
private func harnessSkillRow(
  _ skill: HarnessCatalogState.Skill, opens: Bool,
  open: (@MainActor (HarnessCatalogState.Skill) -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let id = "harness-skill-\(skill.name)"
  if opens, let open {
    return ctx.listLink(skill.title, symbol: "sparkle", detail: skill.description, id: id) {
      open(skill)
    }
  }
  return settingsRow(
    leading: contentIcon("sparkle"), ctx.caption(skill.title, detail: skill.description.nilIfEmpty)
  ).named(id)
}
func harnessPluginPage(
  _ plugin: HarnessCatalogState.Plugin, skillsOpen: Bool, back: @escaping @MainActor () -> Void,
  openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?,
  showsServers: NativeValue<Bool>, in ctx: NativeViewContext
) -> NativeView {
  settingsForm(in: ctx) { col in
    let info = vStack(6, [ctx.formHeading(plugin.name), ctx.formDetail(plugin.detail)])
    if let description = plugin.description { info.append(ctx.caption(description)) }
    let tabs = col.choice(
      "Plugin view", identifier: "harness-plugin-tabs", selection: showsServers, segmented: true,
      choices: [false, true]
    ) { $0 ? "MCPs · \(plugin.mcpServers.count)" : "Skills · \(plugin.skills.count)" }
    let body = ObservedContent(
      { showsServers.value },
      { servers in
        var rows: [NativeView] = []
        if servers {
          if let notice = plugin.mcpNotice { rows.append(ctx.formDetail(notice)) }
          if plugin.mcpServers.isEmpty { rows.append(ctx.formDetail("No MCPs found.")) }
          rows += plugin.mcpServers.map { harnessServerRow($0, in: ctx) }
        } else if let notice = plugin.skillsNotice {
          rows = [ctx.formDetail(notice)]
        } else if plugin.skills.isEmpty {
          rows = [ctx.formDetail("No skills found.")]
        } else {
          rows = plugin.skills.map {
            harnessSkillRow($0, opens: skillsOpen, open: openSkill, in: ctx)
          }
        }
        return ctx.group(rows).named("harness-plugin-page")
      })
    return [
      ctx.backButton("Plugins", id: "harness-plugin-back", action: back), ctx.group([info, tabs]),
      body,
    ]
  }
}
func harnessSkillPage(
  _ page: HarnessSkillPageState, back: @escaping @MainActor () -> Void, in ctx: NativeViewContext
) -> NativeView {
  var headerRows = [ctx.formHeading(page.name)]
  if let notice = page.notice {
    headerRows.append(ctx.formDetail(notice))
  } else if !page.description.isEmpty {
    headerRows.append(ctx.caption(page.description))
  }
  var views: [NativeView] = [
    ctx.backButton(page.backTitle, id: "harness-skill-back", action: back), ctx.group(headerRows),
  ]
  if page.notice == nil {
    let note = page.truncated ? [ctx.formDetail("Contents truncated (256 KiB limit).")] : []
    views.append(
      ctx.group("Contents", note + [MarkdownView(page.content).makeView(in: ctx)]).named(
        "harness-skill-page"))
  }
  return vStack(14, views)
}
private func harnessProbedServerRow(
  _ server: HarnessCatalogState.Server, probe: HarnessMcpProbe?, status: HarnessMcpStatus?,
  onProbe: @escaping @MainActor (String) -> Void, expanded: NativeValue<Bool>,
  in ctx: NativeViewContext
) -> NativeView {
  let title = server.title + (status?.toolCount.map { " · \($0)" } ?? "")
  var trailing: [NativeView] = []
  if let status {
    let color: NativeColor =
      switch status.tone {
      case .connected: .systemGreen
      case .attention: .systemOrange
      case .failed: .systemRed
      }
    trailing.append(
      hStack(4, [contentIcon("circle.fill", size: 8, color: color), ctx.formDetail(status.label)])
        .named("harness-mcp-status"))
  }
  trailing.append(
    ObservedContent(
      { expanded.value }, { contentIcon($0 ? "chevron.down" : "chevron.forward", size: 12) }))
  let line = settingsRow(
    leading: contentIcon("server.rack"), ctx.caption(title, detail: server.detail),
    trailing: trailing)
  let toggle = PressableContent(line, label: title, in: ctx) {
    expanded.value.toggle()
    if expanded.value { onProbe(server.id) }
  }
  toggle.button.identify("harness-mcp-\(server.id)")
  let body = ObservedContent(
    { expanded.value },
    { [weak button = toggle.button] visible in
      button?.configureAccessibility(value: visible ? "Expanded" : "Collapsed")
      guard visible else { return nil }
      switch probe {
      case nil, .loading: return LoadingCaptionView(title: "Loading tools…")
      case .notice(let text): return ctx.formDetail(text)
      case .tools(let tools, let truncated):
        let list = NativeStack(spacing: 6, insets: ContentInsets(leading: 18))
        if tools.isEmpty { list.append(ctx.formDetail("No tools reported.")) }
        if truncated { list.append(ctx.formDetail("Showing the first 500 tools.")) }
        let font = NativeFont.monospaced(size: ctx.font(.caption1).pointSize)
        for tool in tools {
          list.append(
            tool.description.map { desc in
              contentDisclosure(tool.name, expanded: .local(false), in: ctx) {
                contentLabel(
                  desc, font: ctx.font(.caption1), color: .secondaryText, selectable: true)
              }
            } ?? contentLabel(tool.name, font: font))
        }
        return list
      }
    })
  return vStack(6, [toggle, body])
}
