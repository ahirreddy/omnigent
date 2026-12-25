public import Foundation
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
    (self.serverAgents, self.myAgents, self.isLoading, self.editing, self.isLoadingConfig) = (
      serverAgents, myAgents, isLoading, editing, isLoadingConfig
    )
    (self.harnesses, self.isSaving, self.errorMessage, self.inUseMessage) = (
      harnesses, isSaving, errorMessage, inUseMessage
    )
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
    (self.create, self.edit, self.save, self.remove, self.closeEditor) = (
      create, edit, save, remove, closeEditor
    )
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
    case list
    case loading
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
        SearchField("Search agents", text: search, identifier: "custom-agent-search")
          .makeView(in: ctx)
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
            [
              .action(
                .init(title: "Delete…", symbol: "trash") { remove(agent.id, name: agent.name) })
            ]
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
        label: [agent.name, agent.description, summary].compactMap { $0 }.joined(separator: ", "))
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
          ) { id in options.first { $0.id == id }?.label ?? id }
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

private func agentMCPSection(
  form: NativeValue<CustomAgentConfigForm>, in ctx: NativeViewContext
) -> NativeView {
  func open(_ server: MCPServerEdit) {
    let title = server.isNew ? "Add MCP Server" : "Edit \(server.name)"
    ctx.presentSheet(title, size: CGSize(width: 460, height: 460), showsDone: false) { sheet in
      let taken = Set(form.value.mcpServers.map(\.id))
        .union(form.value.mcpEdits.keys).subtracting([server.originalName])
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
    case keep
    case replace
    case remove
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
    (self.name, self.originalName, self.isNew, self.transport, self.description) = (
      name, originalName, isNew, transport, description
    )
    (self.url, self.command, self.arguments, self.credentials) = (
      url, command, arguments, credentials
    )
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
