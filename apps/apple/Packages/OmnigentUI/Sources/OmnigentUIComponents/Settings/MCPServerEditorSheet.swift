public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
