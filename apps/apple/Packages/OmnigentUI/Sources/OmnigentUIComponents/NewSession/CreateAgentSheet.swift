public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// MCP server row in the create-agent form.
nonisolated public struct AgentMCPServerForm: Hashable, Sendable, Identifiable {
  /// Transport used by the MCP server.
  public enum Transport: String, Hashable, Sendable, CaseIterable {
    case stdio
    case http
  }

  /// Stable row identifier.
  public var id = UUID()
  /// Server display name.
  public var name = ""
  /// Transport mode.
  public var transport = Transport.stdio
  /// Executable path or command (stdio).
  public var command = ""
  /// Space-separated arguments (stdio).
  public var arguments = ""
  /// `KEY=VALUE` lines (stdio).
  public var environment = ""
  /// Endpoint URL (http).
  public var url = ""
  /// `Name: value` header lines (http).
  public var headers = ""

  /// Creates an empty MCP server form row.
  public init() {}
}

/// Editable custom-agent form state.
nonisolated public struct AgentForm: Hashable, Sendable {
  /// Agent identifier using letters, numbers, hyphens, and underscores.
  public var name = ""
  /// Optional description.
  public var description = ""
  /// Agent instructions (`AGENTS.md`).
  public var instructions = ""
  /// Target harness identifier.
  public var harness: String
  /// Optional model override.
  public var model = ""
  /// Configured MCP servers.
  public var mcpServers: [AgentMCPServerForm] = []

  /// Creates an empty form targeting `harness`.
  public init(harness: String) { self.harness = harness }
}

/// Harness option available for custom agents.
nonisolated public struct AgentHarnessOption: Hashable, Sendable, Identifiable {
  /// Harness identifier.
  public let id: String
  /// Display label.
  public let label: String

  /// Creates a harness option.
  public init(id: String, label: String) {
    self.id = id
    self.label = label
  }
}

/// Custom-agent creation and edit sheet supporting MCP servers and bundle import.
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

  /// Creates a custom-agent editor sheet with validation, save, and optional bundle import.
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
      page.fields.setViews([
        ObservedContent { input.value.notice.map { context.formDetail($0) } },
        ObservedContent(
          reading: { input.value.isSaving },
          render: { saving in
            Self.fields(
              input, form: form, in: context.setting(\.isEnabled, context.isEnabled && !saving))
          }),
        ObservedContent {
          let current = input.value
          let problem = form.value.name.isEmpty ? nil : current.problem(form.value)
          guard let message = current.errorMessage ?? problem else { return nil }
          let tint = current.errorMessage == nil ? Theme.warning : Theme.failure
          return contentCaption(
            message, symbol: "exclamationmark.triangle.fill", in: context,
            color: tint.resolve(in: context), selectable: true
          ).named("create-agent-error")
        },
      ])
      return page.named("create-agent-sheet")
    }
  }

  /// Updates the saving state without clearing the form on a recoverable error.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private static func fields(
    _ input: NativeValue<Self>, form: NativeValue<AgentForm>, in context: NativeViewContext
  ) -> NativeView {
    NativeStack(
      spacing: Theme.Spacing.medium,
      views: [
        context.formSection(views: [
          ContentField("Name", text: form.name, in: context).named("create-agent-name"),
          ContentField("Description (optional)", text: form.description, in: context),
          ObservedContent(
            reading: { input.value.harnesses },
            render: { options in
              context.formChoice(
                "Harness", selection: form.harness, options: options.map { ($0.id, $0.label) },
                identifier: "create-agent-harness")
            }),
          ContentField("Model", text: form.model, in: context).named("create-agent-model"),
        ]),
        context.formSection(
          "Instructions",
          views: [
            ContentField("Instructions", text: form.instructions, lines: 4...12, in: context)
              .named("create-agent-instructions")
          ]),
        serverFields(form: form, in: context),
        ObservedContent(
          reading: { input.value.importBundle != nil },
          render: { enabled in
            guard enabled else { return nil }
            return ContentAction(
              "Import Bundle\u{2026}", symbol: "square.and.arrow.down", in: context
            ) { input.value.importBundle?() }.named("create-agent-import")
          }),
      ])
  }

  private static func serverFields(form: NativeValue<AgentForm>, in context: NativeViewContext)
    -> NativeView
  {
    context.formSection(
      "MCP Servers",
      views: [
        ObservedContent(
          reading: { form.value.mcpServers.map(\.id) },
          render: { ids in
            NativeStack(
              spacing: Theme.Spacing.medium,
              views: ids.compactMap { id in
                form.value.mcpServers.first(where: { $0.id == id }).map {
                  serverRow($0, form: form, in: context)
                }
              })
          }),
        ContentAction("Add MCP Server", symbol: "plus", in: context) {
          form.value.mcpServers.append(AgentMCPServerForm())
        }.named("create-agent-add-mcp"),
      ])
  }

  private static func serverRow(
    _ initial: AgentMCPServerForm, form: NativeValue<AgentForm>, in context: NativeViewContext
  ) -> NativeView {
    let id = initial.id
    let server = NativeValue(
      get: { form.value.mcpServers.first { $0.id == id } ?? initial },
      set: { value in
        if let index = form.value.mcpServers.firstIndex(where: { $0.id == id }) {
          form.value.mcpServers[index] = value
        }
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
        switch transport {
        case .stdio:
          return NativeStack(
            spacing: Theme.Spacing.small,
            views: [
              ContentField("Command", text: server.command, in: context),
              ContentField("Arguments", text: server.arguments, in: context),
              ContentField(
                "KEY=value, one per line", text: server.environment, lines: 1...5, in: context),
            ])
        case .http:
          return NativeStack(
            spacing: Theme.Spacing.small,
            views: [
              ContentField("https://example.com/mcp", text: server.url, in: context),
              ContentField(
                "Authorization: Bearer …, one per line", text: server.headers, lines: 1...5,
                in: context),
            ])
        }
      })
    return NativeStack(spacing: Theme.Spacing.small, views: [row, transport, details])
  }
}
