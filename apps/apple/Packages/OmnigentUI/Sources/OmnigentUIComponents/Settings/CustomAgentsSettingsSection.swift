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
