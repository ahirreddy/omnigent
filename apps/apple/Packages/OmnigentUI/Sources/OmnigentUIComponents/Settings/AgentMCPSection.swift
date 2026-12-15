import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
