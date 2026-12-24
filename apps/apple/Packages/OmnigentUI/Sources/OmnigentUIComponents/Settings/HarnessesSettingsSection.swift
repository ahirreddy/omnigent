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
  /// Name.
  public let name: String
  /// Online.
  public let isOnline: Bool

  /// Creates a host.
  public init(id: String, name: String, isOnline: Bool) {
    self.id = id
    self.name = name
    self.isOnline = isOnline
  }
}

/// One harness on the selected host.
public struct HarnessesSettingsRow: Identifiable, Equatable, Sendable {
  /// The harness id.
  public let id: String
  /// Name.
  public let name: String
  /// One line.
  public let description: String
  /// Status line, e.g. Configured or Needs sign-in; `nil` when the host does not report it.
  public let status: String?
  /// Ready.
  public let isReady: Bool
  /// Not ready: offer Set Up.
  public let needsSetup: Bool

  /// Creates a row.
  public init(
    id: String, name: String, description: String, status: String?, isReady: Bool,
    needsSetup: Bool
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.status = status
    self.isReady = isReady
    self.needsSetup = needsSetup
  }
}

/// The Harnesses section of the server settings.
public struct HarnessesSettingsState: Equatable, Sendable {
  /// Hosts, online first.
  public var hosts: [HarnessesSettingsHost]
  /// The host whose harnesses show.
  public var selectedHostID: String?
  /// Its harnesses.
  public var rows: [HarnessesSettingsRow]
  /// Still loading.
  public var isLoading: Bool
  /// Why loading failed.
  public var errorMessage: String?

  /// Creates the state.
  public init(
    hosts: [HarnessesSettingsHost] = [], selectedHostID: String? = nil,
    rows: [HarnessesSettingsRow] = [], isLoading: Bool = false, errorMessage: String? = nil
  ) {
    self.hosts = hosts
    self.selectedHostID = selectedHostID
    self.rows = rows
    self.isLoading = isLoading
    self.errorMessage = errorMessage
  }
}

/// What the Harnesses section can do.
public struct HarnessesSettingsActions {
  /// Shows another host.
  public var selectHost: @MainActor (String) -> Void
  /// Opens the setup sheet for a harness on the selected host.
  public var setUp: @MainActor (HarnessesSettingsRow) -> Void
  /// Reads the hosts' readiness again.
  public var refresh: @MainActor () -> Void
  /// Opens a harness's details; `nil` hides the Details buttons.
  public var open: (@MainActor (HarnessesSettingsRow) -> Void)?

  /// Creates the actions.
  public init(
    selectHost: @escaping @MainActor (String) -> Void,
    setUp: @escaping @MainActor (HarnessesSettingsRow) -> Void,
    refresh: @escaping @MainActor () -> Void,
    open: (@MainActor (HarnessesSettingsRow) -> Void)? = nil
  ) {
    self.selectHost = selectHost
    self.setUp = setUp
    self.refresh = refresh
    self.open = open
  }
}

/// Settings > Harnesses (the web's harness inventory): pick a host, see each coding harness's
/// readiness on it, and set up one that is not ready. Search filters by name and description;
/// Configured shows only ready harnesses.
public struct HarnessesSettingsSection: SettingsContent {
  private let state: HarnessesSettingsState
  private let actions: HarnessesSettingsActions

  /// Creates the section.
  /// - Parameters:
  ///   - state: Hosts and harnesses.
  ///   - actions: Host choice, Set Up and refresh.
  public init(state: HarnessesSettingsState, actions: HarnessesSettingsActions) {
    self.state = state
    self.actions = actions
  }

  /// Creates the searchable list of harnesses.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let query = NativeValue.local("")
      let configured = NativeValue.local(false)
      let form = SettingsColumn(in: context)
      let hosts = ObservedContent(
        reading: { input.value.state.hosts },
        render: { hosts in
          let picker = SettingsColumn(in: context)
          let selection = NativeValue(
            get: { input.value.state.selectedHostID ?? "" },
            set: { input.value.actions.selectHost($0) })
          picker.stack.append(
            picker.choice(
              "Host", identifier: "harness-settings-host", selection: selection,
              choices: hosts.isEmpty ? [""] : hosts.map(\.id)
            ) { id in
              guard let host = hosts.first(where: { $0.id == id }) else { return "No hosts" }
              return host.isOnline ? host.name : "\(host.name) (offline)"
            })
          picker.apply(context)
          return picker
        })
      let filter = form.choice(
        "Show", identifier: "harness-settings-filter", selection: configured,
        segmented: true, choices: [false, true]
      ) { $0 ? "Configured" : "All" }
      let search = context.settingsField(
        "Search", placeholder: "Search harnesses", text: query,
        identifier: "harness-settings-search")
      form.stack.append(settingsGroup(in: context, rows: [hosts, filter, search]))
      form.stack.append(
        ObservedContent {
          let source = input.value.state
          guard source.hosts.isEmpty, !source.isLoading else { return nil }
          return context.formDetail("Connect a host to see and set up its harnesses.")
        })
      let refresh = ContentAction("Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context)
      {
        input.value.actions.refresh()
      }
      refresh.explain("Check the host's harnesses again")
      form.stack.append(
        context.settingsActions([refresh], leading: context.formHeading("Harnesses")))
      form.stack.append(
        ObservedContent {
          input.value.rows(query.value, configuredOnly: configured.value, in: context)
        })
      form.apply(context)
      return NativeScrollPane(content: NativeStack(insets: ContentInsets(16), views: [form]))
    }
  }

  /// Refreshes available harnesses without replacing the search field.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private func rows(_ query: String, configuredOnly: Bool, in context: NativeViewContext)
    -> NativeView
  {
    var rows: [NativeView] = []
    if state.isLoading && state.rows.isEmpty { rows.append(LoadingCaptionView(title: "Loading…")) }
    if let error = state.errorMessage { rows.append(context.settingsError(error)) }
    let visible = visibleRows(query: query, configuredOnly: configuredOnly)
    for row in visible { rows.append(harness(row, in: context)) }
    if visible.isEmpty && !state.rows.isEmpty {
      rows.append(context.formDetail(Self.emptyMessage(query: query)))
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func harness(_ row: HarnessesSettingsRow, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
    line.append(HarnessGlyph(harness: row.id, size: 22).makeView(in: context))
    let title = NativeStack(
      spacing: 2,
      views: [
        context.settingsCaption(row.name),
        contentLabel(
          row.description, font: context.font(.caption1), color: .secondaryText, lines: 2),
      ])
    if let status = row.status {
      title.append(
        contentCaption(
          status, symbol: row.isReady ? "checkmark.circle" : "exclamationmark.triangle",
          in: context, color: row.isReady ? .systemGreen : .systemOrange))
    }
    line.append(title, share: 1)
    if row.needsSetup {
      let setup = ContentAction("Set Up…", in: context) { actions.setUp(row) }
      setup.identify("harness-settings-setup-\(row.id)")
      line.append(setup)
    }
    if let open = actions.open, row.status != nil {
      let details = ContentAction("Details", symbol: "chevron.forward", iconOnly: true, in: context)
      { open(row) }
      details.identify("harness-settings-open-\(row.id)")
      details.explain("Show \(row.name)’s account and startup settings")
      line.append(details)
    }
    line.identify("harness-settings-row-\(row.id)")
    return line
  }

  /// Why no row shows: spaces alone aren't a search, so they read as the Configured filter.
  static func emptyMessage(query: String) -> String {
    let typed = query.trimmingCharacters(in: .whitespaces)
    return typed.isEmpty
      ? "No configured harnesses." : "No harnesses match \u{201C}\(typed)\u{201D}."
  }

  private func visibleRows(query: String, configuredOnly: Bool) -> [HarnessesSettingsRow] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    return state.rows.filter { row in
      (!configuredOnly || row.isReady)
        && (needle.isEmpty || row.name.lowercased().contains(needle)
          || row.description.lowercased().contains(needle))
    }
  }
}

// MARK: - HarnessCatalogState

/// A harness's MCP servers, skills and plugins on a host, as its Settings page's tabs list them
/// (the web's `HarnessCatalog`).
public struct HarnessCatalogState: Equatable, Sendable {
  /// The page's tabs, in order.
  public enum Tab: String, CaseIterable, Identifiable, Sendable {
    /// MCP servers.
    case mcpServers
    /// Skills.
    case skills
    /// Plugins.
    case plugins
    /// The credential and startup configuration.
    case settings

    /// The tab itself.
    public var id: Self { self }

    /// The label before its count.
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
  /// Skills no plugin ships.
  public var skills: [InventorySkill] = []
  /// Plugins.
  public var plugins: [InventoryPlugin] = []
  /// Whether skill rows open a detail page for this harness family.
  public var skillsOpen = false
  /// Whether top-level MCP server rows expand to probe their tools.
  public var probesServers = false
  /// Tool probe state by MCP server id.
  public var serverProbes: [String: HarnessMcpProbe] = [:]
  /// Connection badge by MCP server id.
  public var serverStatuses: [String: HarnessMcpStatus] = [:]
  /// Pending or overridden Omnigent switches by MCP server id.
  public var serverSwitches: [String: HarnessMcpSwitch] = [:]
  /// What shows instead of the servers: loading, a failure or none; `nil` lists them.
  public var serversNotice: String?
  /// What shows instead of the skills.
  public var skillsNotice: String?
  /// What shows instead of the plugins.
  public var pluginsNotice: String?
  /// The lists are being read, so the tabs show no counts.
  public var isLoading = false
  /// The tab that opens first: MCP servers for a ready harness, else Settings.
  public var firstTab: Tab = .mcpServers

  /// Creates the state.
  public init() {}

  /// A tab's label: `MCP servers · 2` once read, the bare label while reading.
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

  /// The Omnigent on/off switch for `server`, incorporating any pending write.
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
  /// The name asked for: `review`, or `toolkit:lint`.
  public var name: String
  /// Back to the list it came from: "Skills", or the plugin's name.
  public var backTitle: String
  /// What it does.
  public var description: String
  /// Its contents.
  public var content: String
  /// Cut at the host's 256 KiB limit.
  public var truncated: Bool
  /// Loading or why it can't show; `nil` shows the contents.
  public var notice: String?

  /// Creates a page.
  public init(
    name: String, backTitle: String, description: String = "", content: String = "",
    truncated: Bool = false, notice: String? = nil
  ) {
    self.name = name
    self.backTitle = backTitle
    self.description = description
    self.content = content
    self.truncated = truncated
    self.notice = notice
  }
}

/// An MCP server's switch for Omnigent sessions, as the web's `McpSwitch`.
public struct HarnessMcpSwitch: Equatable, Sendable {
  /// On for Omnigent sessions (the change in flight, while one is).
  public var isOn: Bool
  /// An organization fixed it.
  public var isLocked: Bool
  /// A change is in flight.
  public var isSaving: Bool

  /// Creates a switch.
  public init(isOn: Bool, isLocked: Bool = false, isSaving: Bool = false) {
    self.isOn = isOn
    self.isLocked = isLocked
    self.isSaving = isSaving
  }
}

// MARK: - HarnessCatalogViews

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
          HarnessSkillRow(skill: $0, opens: catalog.skillsOpen, open: openSkill).makeView(
            in: context)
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
    if catalog.probesServers, !server.isOff, let probeServer {
      let open = NativeValue(
        get: { expanded.value.contains(server.id) },
        set: { visible in
          if visible { expanded.value.insert(server.id) } else { expanded.value.remove(server.id) }
        })
      let row = HarnessProbedServerRow(
        server: server, probe: catalog.serverProbes[server.id],
        status: catalog.serverStatuses[server.id], onProbe: probeServer, expanded: open)
      line.append(row.makeView(in: context), share: 1)
    } else {
      line.append(HarnessServerRow(server: server).makeView(in: context), share: 1)
    }
    if let current = catalog.omnigentSwitch(for: server) {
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
  let opens: Bool
  let open: (@MainActor (HarnessCatalogState.Skill) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    var action: (@MainActor () -> Void)?
    if opens, let open { action = { open(skill) } }
    return catalogLine(
      skill.title, symbol: "sparkle", detail: skill.description,
      identifier: "harness-skill-\(skill.name)", in: context, action: action)
  }
}

/// A plugin's details, skills and MCP servers.
struct HarnessPluginPage: SettingsContent {
  let plugin: HarnessCatalogState.Plugin
  let skillsOpen: Bool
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
      serverList ? "MCPs · \(plugin.mcpServers.count)" : "Skills · \(plugin.skills.count)"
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
      if let notice = plugin.mcpNotice { rows.append(context.formDetail(notice)) }
      if plugin.mcpServers.isEmpty { rows.append(context.formDetail("No MCPs found.")) }
      for server in plugin.mcpServers {
        rows.append(HarnessServerRow(server: server).makeView(in: context))
      }
      return rows
    }
    if let notice = plugin.skillsNotice { return [context.formDetail(notice)] }
    guard !plugin.skills.isEmpty else { return [context.formDetail("No skills found.")] }
    let opens = skillsOpen && plugin.skillsNotice == nil
    return plugin.skills.map {
      HarnessSkillRow(skill: $0, opens: opens, open: openSkill).makeView(in: context)
    }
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

// MARK: - HarnessMcpProbeState

/// What an opened MCP server row shows, as the web's tool probe has it.
public enum HarnessMcpProbe: Equatable, Sendable {
  /// The host is connecting to the server.
  case loading
  /// It isn't connected, or the probe failed: why.
  case notice(String)
  /// Connected: its tools, and whether only the first 500 are listed.
  case tools([HarnessMcpTool], truncated: Bool)
}

/// One tool an MCP server offers.
public struct HarnessMcpTool: Equatable, Sendable, Hashable {
  /// Its name.
  public var name: String
  /// What it does.
  public var description: String?

  /// Creates a tool.
  public init(name: String, description: String? = nil) {
    self.name = name
    self.description = description
  }
}

/// The connection badge on a probed MCP server's row.
public struct HarnessMcpStatus: Equatable, Sendable {
  /// How it went.
  public enum Tone: Equatable, Sendable {
    /// Connected.
    case connected
    /// Needs a sign-in.
    case attention
    /// Failed to connect.
    case failed
  }

  /// "Connected", "Needs auth" or "Failed to connect".
  public var label: String
  /// Its color.
  public var tone: Tone
  /// "3 tools" once connected.
  public var toolCount: String?

  /// Creates a status.
  public init(label: String, tone: Tone, toolCount: String? = nil) {
    self.label = label
    self.tone = tone
    self.toolCount = toolCount
  }
}

// MARK: - HarnessProbedServerRow

/// Only opening a server starts a probe. A refreshed result keeps the disclosure open.
struct HarnessProbedServerRow: SettingsContent {
  let server: HarnessCatalogState.Server
  let probe: HarnessMcpProbe?
  let status: HarnessMcpStatus?
  let onProbe: @MainActor (String) -> Void
  var expanded: NativeValue<Bool> = .local(false)

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 8)
    line.append(contentIcon("server.rack"))
    let title = server.title + (status?.toolCount.map { " · \($0)" } ?? "")
    line.append(context.settingsCaption(title, detail: server.detail), share: 1)
    if let status {
      let color: NativeColor =
        switch status.tone {
        case .connected: .systemGreen
        case .attention: .systemOrange
        case .failed: .systemRed
        }
      let badge = NativeStack(
        .horizontal, spacing: 4,
        views: [
          contentIcon("circle.fill", size: 8, color: color), context.formDetail(status.label),
        ])
      badge.identify("harness-mcp-status")
      line.append(badge)
    }
    line.append(
      ObservedContent(
        reading: { expanded.value },
        render: { visible in
          contentIcon(visible ? "chevron.down" : "chevron.forward", size: 12)
        }))
    let toggle = PressableContent(line, label: title, in: context) {
      expanded.value.toggle()
      if expanded.value { onProbe(server.id) }
    }
    toggle.button.identify("harness-mcp-\(server.id)")
    let body = ObservedContent(
      reading: { expanded.value },
      render: { [weak button = toggle.button] visible in
        #if os(macOS)
          button?.setAccessibilityValue(visible ? "Expanded" : "Collapsed")
        #else
          button?.accessibilityValue = visible ? "Expanded" : "Collapsed"
        #endif
        return visible ? tools(in: context) : nil
      })
    return NativeStack(spacing: 6, views: [toggle, body])
  }

  private func tools(in context: NativeViewContext) -> NativeView {
    switch probe {
    case nil, .loading: return LoadingCaptionView(title: "Loading tools…")
    case .notice(let text): return context.formDetail(text)
    case .tools(let tools, let truncated):
      let list = NativeStack(spacing: 6, insets: ContentInsets(leading: 18))
      if tools.isEmpty { list.append(context.formDetail("No tools reported.")) }
      if truncated { list.append(context.formDetail("Showing the first 500 tools.")) }
      let font = NativeFont.monospacedSystemFont(
        ofSize: context.font(.caption1).pointSize, weight: .regular)
      for tool in tools {
        if let description = tool.description {
          list.append(
            contentDisclosure(tool.name, expanded: .local(false), in: context) {
              contentLabel(
                description, font: context.font(.caption1), color: .secondaryText, selectable: true)
            })
        } else {
          list.append(contentLabel(tool.name, font: font))
        }
      }
      return list
    }
  }
}

/// A managed server's switch remains visible but cannot be changed.
final class HarnessMcpSwitchView: NativeSlot {
  private let control = SettingsToggle(frame: .zero)
  private let change: @MainActor (Bool) -> Void

  init(
    server: HarnessCatalogState.Server, current: HarnessMcpSwitch,
    toggle: (@MainActor (String, Bool) -> Void)?, in context: NativeViewContext
  ) {
    change = { toggle?(server.id, $0) }
    super.init(frame: .zero)
    content = control
    control.identify("harness-mcp-switch-\(server.id)")
    control.describeContent("Enable \(server.title)")
    control.explain(current.isLocked ? "Managed by your organization" : "Omnigent sessions only")
    control.isEnabled = context.isEnabled && !current.isLocked && !current.isSaving && toggle != nil
    #if os(macOS)
      control.controlSize = .small
      control.state = current.isOn ? .on : .off
      control.target = self
      control.action = #selector(changed)
    #else
      control.isOn = current.isOn
      control.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
  }

  @objc private func changed() {
    guard control.isEnabled else { return }
    #if os(macOS)
      change(control.state == .on)
    #else
      change(control.isOn)
    #endif
  }
}
