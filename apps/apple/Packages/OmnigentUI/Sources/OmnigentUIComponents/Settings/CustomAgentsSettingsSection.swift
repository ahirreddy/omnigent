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
  /// Name.
  public let name: String
  /// Description.
  public let description: String?
  /// Harness label.
  public let harness: String
  /// Created.
  public let created: Date?
  /// Last edited.
  public let edited: Date?

  /// Creates a row.
  public init(
    id: String, name: String, description: String?, harness: String, created: Date?,
    edited: Date?
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.harness = harness
    self.created = created
    self.edited = edited
  }
}

/// An MCP server in an agent's configuration.
nonisolated public struct CustomAgentMCPServer: Identifiable, Hashable, Sendable {
  /// Tool name.
  public let id: String
  /// `stdio · npx -y …` or `http · https://…`.
  public let summary: String
  /// Can be changed or removed here.
  public let isEditable: Bool
  /// What the editor starts from.
  public var edit: MCPServerEdit?

  /// Creates a server.
  public init(id: String, summary: String, isEditable: Bool, edit: MCPServerEdit? = nil) {
    self.id = id
    self.summary = summary
    self.isEditable = isEditable
    self.edit = edit
  }
}

/// The editable configuration of one of the caller's agents.
nonisolated public struct CustomAgentConfigForm: Hashable, Sendable {
  /// Agent id.
  public var id: String
  /// Name (not editable).
  public var name: String
  /// Description.
  public var description: String
  /// Instructions.
  public var instructions: String
  /// Model.
  public var model: String
  /// Harness id.
  public var harness: String
  /// MCP servers.
  public var mcpServers: [CustomAgentMCPServer]
  /// Servers marked for removal.
  public var removedMCPServers: Set<String> = []
  /// Added servers and changes to editable ones, by name.
  public var mcpEdits: [String: MCPServerEdit] = [:]

  /// Creates the form.
  public init(
    id: String, name: String, description: String, instructions: String, model: String,
    harness: String, mcpServers: [CustomAgentMCPServer]
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.instructions = instructions
    self.model = model
    self.harness = harness
    self.mcpServers = mcpServers
  }
}

/// Settings > Custom agents.
public struct CustomAgentsSettingsState: Equatable, Sendable {
  /// The server's agents (read-only here).
  public var serverAgents: [CustomAgentRow]
  /// The caller's own agents.
  public var myAgents: [CustomAgentRow]
  /// Still loading.
  public var isLoading: Bool
  /// The agent being edited: loading (`nil` form) or loaded.
  public var editing: CustomAgentConfigForm?
  /// The editor is loading its configuration.
  public var isLoadingConfig: Bool
  /// Harnesses an agent can run on.
  public var harnesses: [AgentHarnessOption]
  /// A save or removal is in flight.
  public var isSaving: Bool
  /// Why loading or the last change failed.
  public var errorMessage: String?
  /// Sessions still use the agent being removed: the server's explanation.
  public var inUseMessage: String?

  /// Creates the state.
  public init(
    serverAgents: [CustomAgentRow] = [], myAgents: [CustomAgentRow] = [],
    isLoading: Bool = false, editing: CustomAgentConfigForm? = nil,
    isLoadingConfig: Bool = false, harnesses: [AgentHarnessOption] = [],
    isSaving: Bool = false, errorMessage: String? = nil, inUseMessage: String? = nil
  ) {
    self.serverAgents = serverAgents
    self.myAgents = myAgents
    self.isLoading = isLoading
    self.editing = editing
    self.isLoadingConfig = isLoadingConfig
    self.harnesses = harnesses
    self.isSaving = isSaving
    self.errorMessage = errorMessage
    self.inUseMessage = inUseMessage
  }
}

/// What Settings > Custom agents can do.
public struct CustomAgentsSettingsActions {
  /// Opens the create sheet.
  public var create: @MainActor () -> Void
  /// Opens one of the caller's agents for editing; `nil` where the server cannot read an
  /// agent's configuration (`agent_detail`).
  public var edit: (@MainActor (CustomAgentRow) -> Void)?
  /// Saves the editor.
  public var save: @MainActor (CustomAgentConfigForm) -> Void
  /// Removes an agent; `force` removes one sessions still use.
  public var remove: @MainActor (String, Bool) -> Void
  /// Closes the editor.
  public var closeEditor: @MainActor () -> Void

  /// Creates the actions.
  public init(
    create: @escaping @MainActor () -> Void,
    edit: (@MainActor (CustomAgentRow) -> Void)?,
    save: @escaping @MainActor (CustomAgentConfigForm) -> Void,
    remove: @escaping @MainActor (String, Bool) -> Void,
    closeEditor: @escaping @MainActor () -> Void
  ) {
    self.create = create
    self.edit = edit
    self.save = save
    self.remove = remove
    self.closeEditor = closeEditor
  }
}

/// Searchable built-in and personal agent lists, and the caller's agent editor.
public struct CustomAgentsSettingsSection: SettingsContent {
  private let state: CustomAgentsSettingsState
  private let actions: CustomAgentsSettingsActions

  /// Pairs the server's custom agents with the actions available to this user.
  public init(state: CustomAgentsSettingsState, actions: CustomAgentsSettingsActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the agent list and its editing controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let draft = AgentSettingsDraft(input: input, context: context)
      return ObservedContent(
        reading: { draft.screen },
        render: { screen in
          switch screen {
          case .list: draft.list()
          case .loading: draft.editor(nil)
          case .editing(let form): draft.editor(.local(form))
          }
        })
    }
  }

  /// Applies server changes while keeping the current agent draft.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private enum Screen: Equatable {
    case list
    case loading
    case editing(CustomAgentConfigForm)
  }

  private struct AgentSettingsDraft {
    let input: NativeValue<CustomAgentsSettingsSection>
    let context: NativeViewContext
    private let search = NativeValue.local("")
    private let pendingRemoval = NativeValue<String?>.local(nil)

    init(input: NativeValue<CustomAgentsSettingsSection>, context: NativeViewContext) {
      self.input = input
      self.context = context
    }

    private var state: CustomAgentsSettingsState { input.value.state }
    private var actions: CustomAgentsSettingsActions { input.value.actions }
    var screen: Screen {
      if let editing = state.editing { return .editing(editing) }
      return state.isLoadingConfig ? .loading : .list
    }

    func list() -> NativeView {
      let field = SearchField("Search agents", text: search, identifier: "custom-agent-search")
      let section = settingsGroup(in: context, rows: [field.makeView(in: context)])
      let rows = ObservedContent { agentLists() }
      let column = NativeStack(
        spacing: 16, insets: ContentInsets(16), views: [section, messages(), rows])
      return NativeScrollPane(content: column)
    }

    private func agentLists() -> NativeView {
      let create = ContentAction("Create", symbol: "plus", in: context) { actions.create() }
      create.identify("custom-agent-create")
      var rows: [NativeView] = [
        context.settingsActions([create], leading: context.formHeading("Yours"))
      ]
      if state.isLoading && state.myAgents.isEmpty {
        rows.append(LoadingCaptionView(title: "Loading…"))
      }
      for agent in filter(state.myAgents) {
        let row = NativeStack(.horizontal, spacing: 10)
        row.append(label(agent), share: 1)
        if let edit = actions.edit {
          let button = ContentAction("Edit…", in: context) { edit(agent) }
          button.identify("custom-agent-edit-\(agent.name)")
          row.append(button)
        }
        rows.append(
          ContentMenuHost(row) { _ in
            [
              .action(
                .init(title: "Delete…", symbol: "trash") { remove(agent.id, name: agent.name) })
            ]
          })
      }
      if !state.isLoading && state.myAgents.isEmpty {
        rows.append(
          context.formDetail(
            "No custom agents yet. Create one to keep it available for new sessions."))
      }
      var builtin = filter(state.serverAgents).map(label)
      if !state.isLoading && state.serverAgents.isEmpty {
        builtin.append(context.formDetail("No server agents."))
      }
      return NativeStack(
        spacing: 16,
        views: [
          settingsGroup(in: context, rows: rows),
          settingsGroup("Built-in & Server Agents", in: context, rows: builtin),
        ])
    }

    private func label(_ agent: CustomAgentRow) -> NativeView {
      let stack = NativeStack(spacing: 2)
      stack.append(context.settingsCaption(agent.name))
      if let description = agent.description, !description.isEmpty {
        stack.append(
          contentLabel(description, font: context.font(.caption1), color: .secondaryText, lines: 2))
      }
      stack.append(context.formDetail(detail(agent)))
      stack.identify("custom-agent-\(agent.name)")
      stack.describeContent(
        [agent.name, agent.description, detail(agent)].compactMap { $0 }.joined(separator: ", "))
      return stack
    }

    private func detail(_ agent: CustomAgentRow) -> String {
      var parts = [agent.harness]
      if let created = agent.created {
        parts.append("Created \(created.formatted(date: .abbreviated, time: .omitted))")
      }
      if let edited = agent.edited {
        parts.append("Edited \(edited.formatted(date: .abbreviated, time: .omitted))")
      }
      return parts.joined(separator: " \u{00B7} ")
    }

    private func filter(_ agents: [CustomAgentRow]) -> [CustomAgentRow] {
      let needle = search.value.trimmingCharacters(in: .whitespaces).lowercased()
      guard !needle.isEmpty else { return agents }
      return agents.filter {
        "\($0.name) \($0.description ?? "")".lowercased().contains(needle)
      }
    }

    private func remove(_ id: String, name: String) {
      context.confirm(
        "Delete \(name)?", message: "New sessions can no longer use it.",
        accept: "Delete", destructive: true
      ) {
        pendingRemoval.value = id
        actions.remove(id, false)
      }
    }

    private func messages() -> NativeView {
      ObservedContent {
        let stack = NativeStack(spacing: 8)
        if let error = state.errorMessage {
          let label = context.settingsError(error)
          label.identify("custom-agent-error")
          stack.append(label)
        }
        if let inUse = state.inUseMessage, let id = pendingRemoval.value {
          stack.append(
            contentCaption(
              inUse, symbol: "exclamationmark.triangle.fill", in: context,
              color: .systemOrange))
          stack.append(ContentAction("Remove Anyway", in: context) { actions.remove(id, true) })
        }
        return stack
      }
    }

    func editor(_ form: NativeValue<CustomAgentConfigForm>?) -> NativeView {
      let column = NativeStack(spacing: 14, insets: ContentInsets(16))
      let back = ContentAction("Custom Agents", symbol: "chevron.backward", in: context) {
        actions.closeEditor()
      }
      column.append(back)
      column.append(messages())
      guard let form else {
        column.append(LoadingCaptionView(title: "Loading…"))
        return column
      }
      let harness = ObservedContent(
        reading: { state.harnesses },
        render: { options in
          let controls = SettingsColumn(in: context)
          var choices = options.map(\.id)
          if !choices.contains(form.value.harness) { choices.append(form.value.harness) }
          let picker = controls.choice(
            "Harness", identifier: "custom-agent-harness",
            selection: form.harness, choices: choices
          ) { id in options.first { $0.id == id }?.label ?? id }
          controls.stack.append(picker)
          controls.apply(context)
          return controls
        })
      column.append(
        settingsGroup(
          form.value.name, in: context,
          rows: [
            context.settingsField("Description", text: form.description), harness,
            context.settingsField("Model", text: form.model),
          ]))
      let instructions = ContentField(
        "Instructions", text: form.instructions, lines: 6...20, in: context)
      column.append(settingsGroup("Instructions", in: context, rows: [instructions]))
      column.append(AgentMCPSection(form: form, context: context).makeView())
      let delete = ContentAction("Delete Agent…", in: context) {
        remove(form.value.id, name: form.value.name)
      }
      let save = SettingsSubmit("Save", identifier: "custom-agent-save", in: context) {
        !state.isSaving && form.value != state.editing
      } action: {
        actions.save(form.value)
      }
      let busy = NativeValue(get: { state.isSaving }, set: { _ in })
      column.append(
        context.settingsActions([context.settingsProgress(busy), save], leading: delete))
      return NativeScrollPane(content: column)
    }
  }
}

// MARK: - AgentMCPSection

/// MCP changes remain local to the draft until the agent is saved.
struct AgentMCPSection {
  let form: NativeValue<CustomAgentConfigForm>
  let context: NativeViewContext

  private struct Servers: Equatable {
    let stored: [CustomAgentMCPServer]
    let removed: Set<String>
    let added: [MCPServerEdit]

    init(_ form: CustomAgentConfigForm) {
      stored = form.mcpServers
      removed = form.removedMCPServers
      added = form.mcpEdits.values.filter(\.isNew).sorted { $0.name < $1.name }
    }
  }

  func makeView() -> NativeView {
    ObservedContent(
      reading: { Servers(form.value) },
      render: { servers in
        let add = ContentAction("Add", symbol: "plus", in: context) {
          open(MCPServerEdit(isNew: true))
        }
        add.identify("custom-agent-add-mcp")
        let title = context.settingsActions([add], leading: context.formHeading("MCP Servers"))
        var rows = [title]
        if servers.stored.isEmpty, servers.added.isEmpty { rows.append(context.formDetail("None")) }
        for item in servers.stored {
          rows.append(stored(item, removed: servers.removed.contains(item.id)))
        }
        for edit in servers.added {
          let amend = ContentAction("Edit…", in: context) { open(edit) }
          let remove = ContentAction("Remove", in: context) { form.value.mcpEdits[edit.name] = nil }
          let label = context.settingsCaption(edit.name, detail: "New")
          rows.append(context.settingsActions([amend, remove], leading: label))
        }
        return settingsGroup(in: context, rows: rows)
      })
  }

  private func stored(_ item: CustomAgentMCPServer, removed: Bool) -> NativeView {
    let name = contentLabel(item.id, font: context.font(.body))
    if removed {
      let text = NSAttributedString(
        string: item.id,
        attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
      #if os(macOS)
        name.attributedStringValue = text
      #else
        name.attributedText = text
      #endif
      name.describeContent("\(item.id), removed")
    }
    let label = NativeStack(spacing: 2, views: [name, context.formDetail(item.summary)])
    guard item.isEditable else { return label }
    var buttons: [NativeView] = []
    if !removed, let edit = item.edit {
      buttons.append(
        ContentAction("Edit…", in: context) { open(form.value.mcpEdits[item.id] ?? edit) })
    }
    buttons.append(
      ContentAction(removed ? "Keep" : "Remove", in: context) {
        if removed {
          form.value.removedMCPServers.remove(item.id)
        } else {
          form.value.removedMCPServers.insert(item.id)
        }
      })
    return context.settingsActions(buttons, leading: label)
  }

  private func open(_ server: MCPServerEdit) {
    let title = server.isNew ? "Add MCP Server" : "Edit \(server.name)"
    context.presentSheet(title, size: CGSize(width: 460, height: 460), showsDone: false) { sheet in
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
}

// MARK: - MCPServerEditorSheet

/// A stored header or environment variable in the MCP server editor. Values are never read
/// back: an existing one is kept, replaced or removed.
nonisolated public struct MCPCredentialEdit: Identifiable, Hashable, Sendable {
  /// What to do with it.
  public enum Action: Hashable, Sendable {
    /// Keep the stored value.
    case keep
    /// Store `value`.
    case replace
    /// Remove it.
    case remove
  }

  /// Stable within the editor.
  public let id = UUID()
  /// Name.
  public var name: String
  /// The new value, for `replace`.
  public var value: String
  /// What to do.
  public var action: Action
  /// The server already stores it.
  public var existing: Bool

  /// Creates a credential row.
  public init(name: String, value: String = "", action: Action = .keep, existing: Bool) {
    self.name = name
    self.value = value
    self.action = action
    self.existing = existing
  }
}

/// An MCP server being added to or changed in an agent (the web's `MCPDraft`).
nonisolated public struct MCPServerEdit: Identifiable, Hashable, Sendable {
  /// Tool name.
  public var name: String
  /// The name it was stored or last saved under; empty for one never saved.
  public var originalName: String
  /// Not yet on the server.
  public var isNew: Bool
  /// `http` or `stdio`.
  public var transport: String
  /// Description.
  public var description: String
  /// Endpoint, for `http`.
  public var url: String
  /// Executable, for `stdio`.
  public var command: String
  /// Arguments, space separated, for `stdio`.
  public var arguments: String
  /// Headers (`http`) or environment variables (`stdio`).
  public var credentials: [MCPCredentialEdit]

  /// The editor's identity: the stored name, or the typed one for a new server.
  public var id: String { originalName.isEmpty ? "new:\(name)" : originalName }

  /// Creates an edit.
  public init(
    name: String = "", originalName: String = "", isNew: Bool, transport: String = "http",
    description: String = "", url: String = "", command: String = "", arguments: String = "",
    credentials: [MCPCredentialEdit] = []
  ) {
    self.name = name
    self.originalName = originalName
    self.isNew = isNew
    self.transport = transport
    self.description = description
    self.url = url
    self.command = command
    self.arguments = arguments
    self.credentials = credentials
  }
}

/// Adds or changes one MCP server: its transport (new servers only), URL or command and
/// arguments, description, and its headers or environment variables.
struct MCPServerEditorSheet: SettingsContent {
  let server: MCPServerEdit
  /// Names other servers use.
  let taken: Set<String>
  let save: @MainActor (MCPServerEdit) -> Void
  let cancel: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let edit = NativeValue.local(server)
    let sheet = NativeStack(spacing: 12, insets: ContentInsets(16))
    sheet.append(context.formHeading(server.isNew ? "Add MCP Server" : "Edit \(server.name)"))
    let error = ObservedContent {
      Self.problem(in: edit.value, taken: taken).map(context.settingsError)
    }
    let content = NativeStack(
      spacing: 16,
      views: [
        serverSection(edit, in: context), credentials(edit, in: context), error,
      ])
    sheet.append(NativeScrollPane(content: content), share: 1)
    let close = ContentAction("Cancel", in: context, action: cancel)
    #if os(macOS)
      close.keyEquivalent = "\u{1B}"
    #endif
    let done = SettingsSubmit("Done", identifier: "mcp-server-done", primary: true, in: context) {
      Self.problem(in: edit.value, taken: taken) == nil
    } action: {
      save(Self.finished(edit.value))
    }
    sheet.append(context.settingsActions([close, done]))
    return sheet
  }

  private func serverSection(_ edit: NativeValue<MCPServerEdit>, in context: NativeViewContext)
    -> NativeView
  {
    let values = context.setting(\.isEnabled, context.isEnabled && server.isNew)
    let form = SettingsColumn(in: values)
    let transport = form.choice(
      "Transport", identifier: "mcp-server-transport",
      selection: edit.transport, choices: ["http", "stdio"]
    ) { $0 == "http" ? "HTTP" : "Command" }
    let address = ObservedContent(
      reading: { edit.value.transport },
      render: { transport in
        if transport == "http" {
          return context.settingsField(
            "URL", placeholder: "https://example.com/mcp", text: edit.url)
        }
        return NativeStack(
          spacing: 10,
          views: [
            context.settingsField("Command", placeholder: "npx", text: edit.command),
            context.settingsField(
              "Arguments", placeholder: "-y @scope/server", text: edit.arguments),
          ])
      })
    form.stack.append(
      settingsGroup(
        in: context,
        rows: [
          values.settingsField("Name", placeholder: "docs", text: edit.name), transport, address,
          context.settingsField("Description", text: edit.description),
        ]))
    form.apply(values)
    return form
  }

  private func credentials(_ edit: NativeValue<MCPServerEdit>, in context: NativeViewContext)
    -> NativeView
  {
    let title = ObservedContent(
      reading: { edit.value.transport },
      render: { transport in
        context.formHeading(transport == "http" ? "Headers" : "Environment")
      })
    let add = ContentAction("Add", symbol: "plus", in: context) {
      edit.value.credentials.append(MCPCredentialEdit(name: "", action: .replace, existing: false))
    }
    add.identify("mcp-credential-add")
    let fields = ObservedContent(
      reading: { edit.value.credentials.map(\.id) },
      render: { ids in
        guard !ids.isEmpty else { return nil }
        let rows = ids.map { id -> NativeView in
          let credential = NativeValue<MCPCredentialEdit>(
            get: {
              edit.value.credentials.first { $0.id == id }
                ?? MCPCredentialEdit(name: "", existing: false)
            },
            set: { next in
              guard let index = edit.value.credentials.firstIndex(where: { $0.id == id }) else {
                return
              }
              edit.value.credentials[index] = next
            })
          return credentialRow(credential, in: context) {
            edit.value.credentials.removeAll { $0.id == id }
          }
        }
        return settingsGroup(in: context, rows: rows)
      })
    return NativeStack(
      spacing: 8,
      views: [
        context.settingsActions([add], leading: title), fields,
        context.formDetail(
          "Stored values are never shown. Keep them, replace them or remove them."),
      ])
  }

  private func credentialRow(
    _ credential: NativeValue<MCPCredentialEdit>,
    in context: NativeViewContext, remove: @escaping @MainActor () -> Void
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: 8)
    let existing = credential.value.existing
    let name = ContentField("Name", text: credential.name, in: context)
    name.setEditable(context.isEnabled && !existing)
    row.append(name, share: 1)
    let field = ObservedContent(
      reading: { credential.value.action },
      render: { action in
        if action == .replace || !existing {
          return ContentField("Value", text: credential.field(\.value), secure: true, in: context)
        }
        return context.formDetail(action == .remove ? "Removed" : "Stored")
      })
    row.append(field, share: 1)
    row.append(
      context.settingsMenu("Change") {
        var options: [TabMenuEntry] = []
        if existing {
          options.append(.action(.init(title: "Keep") { credential.value.action = .keep }))
        }
        options.append(.action(.init(title: "Replace") { credential.value.action = .replace }))
        options.append(
          .action(
            .init(title: "Remove") {
              if existing { credential.value.action = .remove } else { remove() }
            }))
        return options
      })
    return row
  }

  /// The edit as saved: the spaces a paste brings along removed, and a new server named.
  static func finished(_ edit: MCPServerEdit) -> MCPServerEdit {
    var saved = edit
    saved.name = saved.name.trimmingCharacters(in: .whitespaces)
    saved.url = saved.url.trimmingCharacters(in: .whitespaces)
    saved.command = saved.command.trimmingCharacters(in: .whitespaces)
    if saved.isNew { saved.originalName = saved.name }
    return saved
  }

  /// Why the server cannot be saved yet.
  static func problem(in edit: MCPServerEdit, taken: Set<String>) -> String? {
    let name = edit.name.trimmingCharacters(in: .whitespaces)
    if name.isEmpty { return "Name the server." }
    if taken.contains(name) { return "Another MCP server has this name." }
    if edit.transport == "http" {
      let url = URLComponents(string: edit.url.trimmingCharacters(in: .whitespaces))
      guard let scheme = url?.scheme?.lowercased(), ["http", "https"].contains(scheme),
        url?.host?.isEmpty == false
      else { return "Use an HTTP or HTTPS URL." }
    } else if edit.command.trimmingCharacters(in: .whitespaces).isEmpty {
      return "Enter the command."
    }
    if edit.credentials.contains(where: { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }) {
      return "Name each \(edit.transport == "http" ? "header" : "variable")."
    }
    return nil
  }
}
