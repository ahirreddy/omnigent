import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Tab counts are updated as the host returns the catalog.
struct HarnessCatalogTabs: SettingsContent {
  let catalog: HarnessCatalogState
  @NativeValue var tab: HarnessCatalogState.Tab

  func makeView(in context: NativeViewContext) -> NativeView {
    let controls = SettingsColumn(in: context)
    controls.stack.append(
      controls.choice(
        "View", identifier: "harness-catalog-tabs", selection: $tab,
        segmented: true, choices: HarnessCatalogState.Tab.allCases, title: catalog.label))
    controls.apply(context)
    return controls
  }
}

/// The server, skill and plugin lists share the catalog's navigation.
struct HarnessCatalogList: SettingsContent {
  let catalog: HarnessCatalogState
  let tab: HarnessCatalogState.Tab
  let openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?
  let openPlugin: @MainActor (HarnessCatalogState.Plugin) -> Void
  var probeServer: (@MainActor (String) -> Void)?
  var setServerEnabled: (@MainActor (String, Bool) -> Void)?
  var expanded: NativeValue<Set<String>> = .local([])

  func makeView(in context: NativeViewContext) -> NativeView {
    let rows: [NativeView]
    switch tab {
    case .mcpServers:
      if let notice = catalog.serversNotice {
        rows = [context.formDetail(notice)]
      } else {
        rows = catalog.servers.map { server($0, in: context) }
      }
    case .skills:
      if let notice = catalog.skillsNotice {
        rows = [context.formDetail(notice)]
      } else {
        rows = catalog.skills.map {
          HarnessSkillRow(skill: $0, open: openSkill).makeView(in: context)
        }
      }
    case .plugins:
      if let notice = catalog.pluginsNotice {
        rows = [context.formDetail(notice)]
      } else {
        rows = catalog.plugins.map { plugin in
          let detail = [plugin.detail, plugin.description].compactMap { $0 }.joined(
            separator: " · ")
          return catalogLine(
            plugin.name, symbol: "powerplug", detail: detail,
            identifier: "harness-plugin-\(plugin.name)", in: context
          ) { openPlugin(plugin) }
        }
      }
    case .settings: rows = []
    }
    let list = settingsGroup(in: context, rows: rows)
    list.identify("harness-catalog-\(tab.rawValue)")
    return list
  }

  private func server(_ server: HarnessCatalogState.Server, in context: NativeViewContext)
    -> NativeView
  {
    let line = NativeStack(.horizontal, spacing: 8, alignment: .start)
    if server.probes, !server.isOff, let probeServer {
      let open = NativeValue(
        get: { expanded.value.contains(server.id) },
        set: { visible in
          if visible { expanded.value.insert(server.id) } else { expanded.value.remove(server.id) }
        })
      let row = HarnessProbedServerRow(server: server, probe: probeServer, expanded: open)
      line.append(row.makeView(in: context), share: 1)
    } else {
      line.append(HarnessServerRow(server: server).makeView(in: context), share: 1)
    }
    if let current = server.omnigentSwitch {
      line.append(
        HarnessMcpSwitchView(
          server: server, current: current, toggle: setServerEnabled, in: context))
    }
    return line
  }
}

private func catalogLine(
  _ title: String, symbol: String, detail: String, identifier: String,
  in context: NativeViewContext, action: (@MainActor () -> Void)? = nil
) -> NativeView {
  let line = NativeStack(.horizontal, spacing: 8)
  line.append(contentIcon(symbol))
  line.append(context.settingsCaption(title, detail: detail.isEmpty ? nil : detail), share: 1)
  guard let action else {
    line.identify(identifier)
    return line
  }
  line.append(contentIcon("chevron.forward", size: 13))
  let button = PressableContent(line, label: title, in: context, action: action)
  button.button.identify(identifier)
  return button
}

struct HarnessServerRow: SettingsContent {
  let server: HarnessCatalogState.Server

  func makeView(in context: NativeViewContext) -> NativeView {
    let detail = [server.detail, server.isOff ? "Off" : nil].compactMap { $0 }.joined(
      separator: " · ")
    let line = catalogLine(
      server.title, symbol: "server.rack", detail: detail,
      identifier: "harness-mcp-\(server.id)", in: context)
    line.fade(server.isOff ? 0.5 : 1)
    return line
  }
}

struct HarnessSkillRow: SettingsContent {
  let skill: HarnessCatalogState.Skill
  let open: (@MainActor (HarnessCatalogState.Skill) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    var action: (@MainActor () -> Void)?
    if skill.opens, let open { action = { open(skill) } }
    return catalogLine(
      skill.title, symbol: "sparkle", detail: skill.description,
      identifier: "harness-skill-\(skill.name)", in: context, action: action)
  }
}

/// A plugin's details, skills and MCP servers.
struct HarnessPluginPage: SettingsContent {
  let plugin: HarnessCatalogState.Plugin
  let back: @MainActor () -> Void
  let openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?
  var showsServers: NativeValue<Bool> = .local(false)

  func makeView(in context: NativeViewContext) -> NativeView {
    let form = SettingsColumn(in: context)
    let close = ContentAction("Plugins", symbol: "chevron.backward", in: context, action: back)
    close.identify("harness-plugin-back")
    form.stack.append(close)
    let info = NativeStack(
      spacing: 6, views: [context.formHeading(plugin.name), context.formDetail(plugin.detail)])
    if let description = plugin.description { info.append(context.settingsCaption(description)) }
    let tabs = form.choice(
      "Plugin view", identifier: "harness-plugin-tabs", selection: showsServers,
      segmented: true, choices: [false, true]
    ) { serverList in
      serverList ? "MCPs · \(plugin.servers.count)" : "Skills · \(plugin.skills.count)"
    }
    form.stack.append(settingsGroup(in: context, rows: [info, tabs]))
    form.stack.append(
      ObservedContent(
        reading: { showsServers.value },
        render: { servers in
          let list = settingsGroup(in: context, rows: rows(servers, in: context))
          list.identify("harness-plugin-page")
          return list
        }))
    form.apply(context)
    return form
  }

  private func rows(_ servers: Bool, in context: NativeViewContext) -> [NativeView] {
    if servers {
      var rows: [NativeView] = []
      if let notice = plugin.serversNotice { rows.append(context.formDetail(notice)) }
      if plugin.servers.isEmpty { rows.append(context.formDetail("No MCPs found.")) }
      for server in plugin.servers {
        rows.append(HarnessServerRow(server: server).makeView(in: context))
      }
      return rows
    }
    if let notice = plugin.skillsNotice { return [context.formDetail(notice)] }
    guard !plugin.skills.isEmpty else { return [context.formDetail("No skills found.")] }
    return plugin.skills.map { HarnessSkillRow(skill: $0, open: openSkill).makeView(in: context) }
  }
}

/// Skill contents use the transcript's selectable Markdown renderer.
struct HarnessSkillPage: SettingsContent {
  let page: HarnessSkillPageState
  let back: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: 14)
    let close = ContentAction(page.backTitle, symbol: "chevron.backward", in: context, action: back)
    close.identify("harness-skill-back")
    column.append(close)
    var rows = [context.formHeading(page.name)]
    if let notice = page.notice {
      rows.append(context.formDetail(notice))
    } else if !page.description.isEmpty {
      rows.append(context.settingsCaption(page.description))
    }
    column.append(settingsGroup(in: context, rows: rows))
    if page.notice == nil {
      var content: [NativeView] = []
      if page.truncated {
        content.append(context.formDetail("Contents truncated (256 KiB limit)."))
      }
      content.append(MarkdownView(page.content).makeView(in: context))
      let section = settingsGroup("Contents", in: context, rows: content)
      section.identify("harness-skill-page")
      column.append(section)
    }
    return column
  }
}
