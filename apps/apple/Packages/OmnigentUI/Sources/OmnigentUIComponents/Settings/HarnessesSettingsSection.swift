import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
    (self.hosts, self.selectedHostID, self.rows, self.isLoading, self.errorMessage) = (
      hosts, selectedHostID, rows, isLoading, errorMessage
    )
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
  ) {
    (self.selectHost, self.setUp, self.refresh, self.open) = (selectHost, setUp, refresh, open)
  }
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
              "Show", identifier: "harness-settings-filter", selection: configured,
              segmented: true, choices: [false, true]
            ) { $0 ? "Configured" : "All" },
            context.fieldRow(
              "Search", placeholder: "Search harnesses", text: query, id: "harness-settings-search"
            ),
          ]),
          noHosts, context.bar([refresh], leading: context.formHeading("Harnesses")),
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
    case mcpServers
    case skills
    case plugins
    case settings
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
    case connected
    case attention
    case failed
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
          let detail = [plugin.detail, plugin.description].compactMap { $0 }.joined(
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
  let detail = [server.detail, server.isOff ? "Off" : nil].compactMap { $0 }.joined(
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
      reading: { showsServers.value },
      render: { (servers: Bool) in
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
      ctx.group("Contents", note + [MarkdownView(page.content).makeView(in: ctx)])
        .named("harness-skill-page"))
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
