public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One MCP server row in the create-agent form.
nonisolated public struct AgentMCPServerForm: Hashable, Sendable, Identifiable {
  /// How the server runs.
  public enum Transport: String, Hashable, Sendable, CaseIterable { case stdio, http }

  /// Row id.
  public var id = UUID()
  /// Tool name.
  public var name = ""
  /// Transport.
  public var transport = Transport.stdio
  /// Executable (stdio).
  public var command = ""
  /// Space-separated arguments (stdio).
  public var arguments = ""
  /// `KEY=VALUE` lines (stdio).
  public var environment = ""
  /// Endpoint (http).
  public var url = ""
  /// `Name: value` lines (http).
  public var headers = ""

  /// An empty row.
  public init() {}
}

/// The create-agent form, as typed.
nonisolated public struct AgentForm: Hashable, Sendable {
  /// Name: letters, numbers, hyphens and underscores.
  public var name = ""
  /// Description.
  public var description = ""
  /// Instructions (`AGENTS.md`).
  public var instructions = ""
  /// Harness id.
  public var harness: String
  /// Model.
  public var model = ""
  /// MCP servers.
  public var mcpServers: [AgentMCPServerForm] = []

  /// An empty form on `harness`.
  public init(harness: String) {
    self.harness = harness
  }
}

/// A harness a custom agent can run on.
nonisolated public struct AgentHarnessOption: Hashable, Sendable, Identifiable {
  /// Harness id.
  public let id: String
  /// Label.
  public let label: String

  /// Creates an option.
  public init(id: String, label: String) {
    self.id = id
    self.label = label
  }
}

/// The web's "Create custom agent" dialog: name, description, instructions, harness, model and
/// MCP servers, with "Import Bundle…" for a `.tar.gz` made elsewhere. Settings reuses the form
/// with its own title and save label.
public struct CreateAgentSheet {
  private let harnesses: [AgentHarnessOption]
  private let title: String
  private let saveLabel: String
  private let notice: String?
  private let isSaving: Bool
  private let errorMessage: String?
  private let problem: @MainActor (AgentForm) -> String?
  private let save: @MainActor (AgentForm) -> Void
  private let importBundle: (@MainActor () -> Void)?
  private let cancel: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - harnesses: Harness choices, the default first.
  ///   - title: The title.
  ///   - saveLabel: The save button.
  ///   - notice: A note above the form.
  ///   - isSaving: A save is in flight.
  ///   - errorMessage: Why the last save failed.
  ///   - problem: Why the form cannot be saved yet (the core's rule), or `nil`.
  ///   - save: Saves the form.
  ///   - importBundle: Picks a `.tar.gz` bundle instead; `nil` hides it.
  ///   - cancel: Closes the sheet.
  public init(
    harnesses: [AgentHarnessOption], title: String = "Create Custom Agent",
    saveLabel: String = "Create", notice: String? = nil, isSaving: Bool = false,
    errorMessage: String? = nil, problem: @escaping @MainActor (AgentForm) -> String?,
    save: @escaping @MainActor (AgentForm) -> Void,
    importBundle: (@MainActor () -> Void)? = nil, cancel: @escaping @MainActor () -> Void
  ) {
    self.harnesses = harnesses
    self.title = title
    self.saveLabel = saveLabel
    self.notice = notice
    self.isSaving = isSaving
    self.errorMessage = errorMessage
    self.problem = problem
    self.save = save
    self.importBundle = importBundle
    self.cancel = cancel
  }

  /// Mounts the editor for this agent.
  public func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { input in
      let form = NativeValue.local(AgentForm(harness: harnesses.first?.id ?? ""))
      let page = PageSheet(
        title, action: saveLabel, identifier: "create-agent-submit", in: context,
        cancel: { input.value.cancel() },
        submit: {
          let current = input.value
          guard !current.isSaving, current.problem(form.value) == nil else { return }
          current.save(form.value)
        })
      page.validate {
        let current = input.value
        let problem = current.problem(form.value)
        return .init(
          enabled: problem == nil, busy: current.isSaving, canCancelWhileBusy: true, reason: problem
        )
      }
      page.fields.append(ObservedContent { input.value.notice.map { context.formDetail($0) } })
      page.fields.append(
        ObservedContent(
          reading: { input.value.isSaving },
          render: { saving in
            let values = context.setting(\.isEnabled, context.isEnabled && !saving)
            return Self.fields(input, form: form, in: values)
          }))
      page.fields.append(
        ObservedContent {
          let current = input.value
          let problem = form.value.name.isEmpty ? nil : current.problem(form.value)
          guard let message = current.errorMessage ?? problem else { return nil }
          let tint = current.errorMessage == nil ? Theme.warning : Theme.failure
          return contentCaption(
            message, symbol: "exclamationmark.triangle.fill", in: context,
            color: tint.resolve(in: context), selectable: true
          ).named("create-agent-error")
        })
      return page.named("create-agent-sheet")
    }
  }

  /// Changes the saving state without clearing the form on a recoverable error.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private static func fields(
    _ input: NativeValue<Self>, form: NativeValue<AgentForm>,
    in context: NativeViewContext
  ) -> NativeView {
    let fields = NativeStack(spacing: Theme.Spacing.medium)
    fields.append(
      context.formSection(views: [
        ContentField("Name", text: form.name, in: context).named("create-agent-name"),
        ContentField("Description (optional)", text: form.description, in: context),
        ObservedContent(
          reading: { input.value.harnesses },
          render: { options in
            context.formChoice(
              "Harness", selection: form.harness,
              options: options.map { ($0.id, $0.label) }, identifier: "create-agent-harness")
          }),
        ContentField("Model", text: form.model, in: context).named("create-agent-model"),
      ]))
    fields.append(
      context.formSection(
        "Instructions",
        views: [
          ContentField("Instructions", text: form.instructions, lines: 4...12, in: context)
            .named("create-agent-instructions")
        ]))
    fields.append(serverFields(form: form, in: context))
    fields.append(
      ObservedContent(
        reading: { input.value.importBundle != nil },
        render: { enabled in
          guard enabled else { return nil }
          return ContentAction(
            "Import Bundle\u{2026}", symbol: "square.and.arrow.down", in: context
          ) {
            input.value.importBundle?()
          }.named("create-agent-import")
        }))
    return fields
  }

  private static func serverFields(
    form: NativeValue<AgentForm>, in context: NativeViewContext
  ) -> NativeView {
    let servers = context.formSection("MCP Servers")
    servers.append(
      ObservedContent(
        reading: { form.value.mcpServers.map(\.id) },
        render: { ids in
          let rows = NativeStack(spacing: Theme.Spacing.medium)
          for id in ids {
            if let initial = form.value.mcpServers.first(where: { $0.id == id }) {
              rows.append(serverRow(initial, form: form, in: context))
            }
          }
          return rows
        }))
    servers.append(
      ContentAction("Add MCP Server", symbol: "plus", in: context) {
        form.value.mcpServers.append(AgentMCPServerForm())
      }.named("create-agent-add-mcp"))
    return servers
  }

  private static func serverRow(
    _ initial: AgentMCPServerForm, form: NativeValue<AgentForm>,
    in context: NativeViewContext
  ) -> NativeView {
    let id = initial.id
    let server = NativeValue(
      get: {
        form.value.mcpServers.first { $0.id == id } ?? initial
      },
      set: { value in
        guard let index = form.value.mcpServers.firstIndex(where: { $0.id == id }) else { return }
        form.value.mcpServers[index] = value
      })
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(ContentField("Server name", text: server.name, in: context), share: 1)
    row.append(
      ContentAction("Remove", symbol: "trash", iconOnly: true, in: context) {
        form.value.mcpServers.removeAll { $0.id == id }
      }.named("create-agent-remove-mcp"))
    let transport = context.formChoice(
      "Transport", selection: server.transport,
      options: [(.stdio, "Local (stdio)"), (.http, "HTTP")], identifier: "create-agent-transport")
    let details = ObservedContent(
      reading: { server.value.transport },
      render: { transport in
        let stack = NativeStack(spacing: Theme.Spacing.small)
        switch transport {
        case .stdio:
          stack.append(ContentField("Command", text: server.command, in: context))
          stack.append(ContentField("Arguments", text: server.arguments, in: context))
          stack.append(
            ContentField(
              "KEY=value, one per line", text: server.environment, lines: 1...5, in: context))
        case .http:
          stack.append(ContentField("https://example.com/mcp", text: server.url, in: context))
          stack.append(
            ContentField(
              "Authorization: Bearer …, one per line", text: server.headers,
              lines: 1...5, in: context))
        }
        return stack
      })
    return NativeStack(spacing: Theme.Spacing.small, views: [row, transport, details])
  }
}
