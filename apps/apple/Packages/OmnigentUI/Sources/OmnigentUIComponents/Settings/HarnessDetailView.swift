public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A harness's startup command on a host, as the details show it.
public struct HarnessStartupState: Equatable, Sendable {
  /// One environment override.
  public struct Variable: Equatable, Sendable, Identifiable {
    /// Name.
    public let name: String
    /// Value.
    public let value: String
    /// The name.
    public var id: String { name }

    /// Creates a variable.
    public init(name: String, value: String) {
      self.name = name
      self.value = value
    }
  }

  /// The command, resolved to its path when found.
  public var command: String
  /// The executable was found.
  public var found: Bool
  /// Where the command comes from.
  public var source: String
  /// Whether the host separates the environment overrides, so they are listed.
  public var listsEnvironment: Bool
  /// Environment overrides.
  public var environment: [Variable]
  /// The note under the environment: inherited or cleared, and removed variables.
  public var environmentNote: String
  /// The arguments; empty when none, or when the host reports only how many.
  public var arguments: [String]
  /// Shown instead of the arguments when there are none to list.
  public var argumentsNote: String

  /// Creates the state.
  public init(
    command: String, found: Bool, source: String, listsEnvironment: Bool,
    environment: [Variable], environmentNote: String, arguments: [String],
    argumentsNote: String
  ) {
    self.command = command
    self.found = found
    self.source = source
    self.listsEnvironment = listsEnvironment
    self.environment = environment
    self.environmentNote = environmentNote
    self.arguments = arguments
    self.argumentsNote = argumentsNote
  }
}

/// One harness on one host: Settings > Harnesses > a harness (the web's harness details page).
public struct HarnessDetailState: Equatable, Sendable {
  /// The startup section.
  public enum Startup: Equatable, Sendable {
    /// Not shown: the host does not report it.
    case hidden
    /// Loading.
    case loading
    /// Why it cannot show, e.g. "Update Mac to see launch settings."
    case unavailable(String)
    /// The command.
    case loaded(HarnessStartupState)
  }

  /// A problem with the harness and the button that fixes it.
  public struct Warning: Equatable, Sendable {
    /// What is wrong.
    public var message: String
    /// The button; `nil` when it cannot be fixed from the app.
    public var action: String?

    /// Creates a warning.
    public init(message: String, action: String?) {
      self.message = message
      self.action = action
    }
  }

  /// The harness id, for its glyph.
  public var harness: String
  /// Name.
  public var name: String
  /// The host's name.
  public var hostName: String
  /// `Configured · you@example.com`, `Needs sign-in`, ...
  public var status: String?
  /// Ready.
  public var isReady: Bool
  /// What is wrong, and the button that fixes it, when not set up or out of date.
  public var warning: Warning?
  /// The credential row's label.
  public var credentialLabel: String
  /// Its description.
  public var credentialDescription: String
  /// A credential problem.
  public var credentialWarning: Bool
  /// The credential row's button: Switch Account, Sign In Again or Reconfigure.
  public var credentialAction: String?
  /// What the last fix did.
  public var notice: String?
  /// The startup command.
  public var startup: Startup
  /// The MCP servers, skills and plugins tabs; `nil` where the harness lists none.
  public var catalog: HarnessCatalogState?
  /// The open skill's page.
  public var skillPage: HarnessSkillPageState?

  /// Creates the state.
  public init(
    harness: String, name: String, hostName: String, status: String? = nil,
    isReady: Bool = false, warning: Warning? = nil,
    credentialLabel: String, credentialDescription: String, credentialWarning: Bool = false,
    credentialAction: String? = nil, notice: String? = nil, startup: Startup = .hidden
  ) {
    self.harness = harness
    self.name = name
    self.hostName = hostName
    self.status = status
    self.isReady = isReady
    self.warning = warning
    self.credentialLabel = credentialLabel
    self.credentialDescription = credentialDescription
    self.credentialWarning = credentialWarning
    self.credentialAction = credentialAction
    self.notice = notice
    self.startup = startup
  }
}

/// What the details can do.
public struct HarnessDetailActions {
  /// Back to the harness list.
  public var back: @MainActor () -> Void
  /// The warning's button: install, update or set up.
  public var fixWarning: @MainActor () -> Void
  /// The credential row's button: switch account, sign in again or reconfigure.
  public var fixCredential: @MainActor () -> Void
  /// Opens a skill's page; `nil` leaves skills as rows.
  public var openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?
  /// Closes the skill's page.
  public var closeSkill: (@MainActor () -> Void)?
  /// Probes an opened MCP server row's tools, by its id.
  public var probeServer: (@MainActor (String) -> Void)?
  /// Turn an MCP server (by row id) on or off for Omnigent sessions.
  public var setServerEnabled: (@MainActor (String, Bool) -> Void)?

  /// Creates the actions.
  public init(
    back: @escaping @MainActor () -> Void, fixWarning: @escaping @MainActor () -> Void,
    fixCredential: @escaping @MainActor () -> Void
  ) {
    self.back = back
    self.fixWarning = fixWarning
    self.fixCredential = fixCredential
  }
}

/// A harness's details on the selected host: its status, the warning with its fix, the
/// credential with Switch Account or Reconfigure, and the read-only startup command.
public struct HarnessDetailView: SettingsContent {
  private let state: HarnessDetailState
  private let actions: HarnessDetailActions

  /// Creates the details.
  public init(state: HarnessDetailState, actions: HarnessDetailActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds a harness detail page with its available configuration actions.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let route = Route()
      let body = ObservedContent { input.value.page(route, in: context) }
      return NativeScrollPane(content: NativeStack(insets: ContentInsets(16), views: [body]))
    }
  }

  /// Refreshes harness details while preserving the current setup route.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private struct Route {
    let tab = NativeValue<HarnessCatalogState.Tab?>.local(nil)
    let plugin = NativeValue<String?>.local(nil)
    let servers = NativeValue.local(false)
    let expanded = NativeValue.local(Set<String>())
  }

  private func page(_ route: Route, in context: NativeViewContext) -> NativeView {
    if let page = state.skillPage, let close = actions.closeSkill {
      return HarnessSkillPage(page: page, back: close).makeView(in: context)
    }
    if let plugin = state.catalog?.plugins.first(where: { $0.id == route.plugin.value }) {
      return HarnessPluginPage(
        plugin: plugin, back: { route.plugin.value = nil },
        openSkill: actions.openSkill, showsServers: route.servers
      ).makeView(in: context)
    }
    let column = NativeStack(spacing: 16)
    column.append(header(in: context))
    guard let catalog = state.catalog else {
      column.append(settings(in: context))
      return column
    }
    let tab = NativeValue(
      get: { route.tab.value ?? catalog.firstTab }, set: { route.tab.value = $0 })
    column.append(HarnessCatalogTabs(catalog: catalog, tab: tab).makeView(in: context))
    column.append(
      ObservedContent(
        reading: { tab.value },
        render: { shown in
          if shown == .settings { return settings(in: context) }
          return HarnessCatalogList(
            catalog: catalog, tab: shown, openSkill: actions.openSkill,
            openPlugin: {
              route.servers.value = false
              route.plugin.value = $0.id
            },
            probeServer: actions.probeServer, setServerEnabled: actions.setServerEnabled,
            expanded: route.expanded
          ).makeView(in: context)
        }))
    return column
  }

  private func header(in context: NativeViewContext) -> NativeView {
    let back = ContentAction(
      "Harnesses", symbol: "chevron.backward", in: context, action: actions.back)
    back.identify("harness-detail-back")
    let title = NativeStack(spacing: 2, views: [context.formHeading(state.name)])
    if let status = state.status {
      title.append(context.formDetail(status, color: state.isReady ? .systemGreen : .systemOrange))
    }
    let name = NativeStack(.horizontal, spacing: 10)
    name.append(HarnessGlyph(harness: state.harness, size: 28).makeView(in: context))
    name.append(title, share: 1)
    let machine = ContentPair(
      context.settingsCaption("Machine"), context.settingsCaption(state.hostName))
    var rows: [NativeView] = [name, machine]
    if let notice = state.notice {
      let success = contentCaption(
        notice, symbol: "checkmark.circle.fill", in: context, color: .systemGreen)
      success.identify("harness-detail-notice")
      rows.append(success)
    }
    if let warning = state.warning {
      let label = contentCaption(
        warning.message, symbol: "exclamationmark.triangle.fill", in: context,
        color: .systemOrange)
      if let action = warning.action {
        let fix = ContentAction(action, in: context, action: actions.fixWarning)
        fix.identify("harness-detail-fix")
        rows.append(ContentPair(label, fix))
      } else {
        rows.append(label)
      }
    }
    return NativeStack(spacing: 10, views: [back, settingsGroup(in: context, rows: rows)])
  }

  private func settings(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 10)
    line.append(
      contentIcon(
        state.credentialWarning ? "exclamationmark.triangle" : "key",
        color: state.credentialWarning ? .systemOrange : .secondaryText))
    line.append(
      context.settingsCaption(state.credentialLabel, detail: state.credentialDescription), share: 1)
    if let action = state.credentialAction {
      let fix = ContentAction(action, in: context, action: actions.fixCredential)
      fix.identify("harness-detail-credential-action")
      line.append(fix)
    } else if state.isReady {
      line.append(context.formDetail("Configured", color: .systemGreen))
    }
    line.identify("harness-detail-credential")
    let list = NativeStack(
      spacing: 16, views: [settingsGroup("Credential", in: context, rows: [line])])
    switch state.startup {
    case .hidden: break
    case .loading:
      list.append(
        settingsGroup(
          "Startup Configuration", in: context, rows: [LoadingCaptionView(title: "Loading…")]))
    case .unavailable(let reason):
      list.append(
        settingsGroup("Startup Configuration", in: context, rows: [context.formDetail(reason)]))
    case .loaded(let startup):
      list.append(HarnessStartupSections(startup: startup).makeView(in: context))
    }
    return list
  }
}

/// The host's read-only startup command, environment and arguments.
struct HarnessStartupSections: SettingsContent {
  let startup: HarnessStartupState

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: 16)
    let footer =
      "\(startup.source) Read-only host defaults, not a running session’s full command or environment. "
      + "Sessions and workspaces may override these."
    var command: [NativeView] = [
      contentLabel(startup.command, font: Theme.codeFont, selectable: true)
    ]
    if !startup.found {
      command.append(context.formDetail("Executable not found.", color: .systemOrange))
    }
    column.append(
      settingsGroup("Startup Configuration", footer: footer, in: context, rows: command))
    var environment: [NativeView] = startup.environment.map { variable in
      ContentPair(contentLabel(variable.name, font: Theme.codeFont), value(variable.value))
    }
    if environment.isEmpty && startup.listsEnvironment {
      environment.append(context.formDetail("None configured"))
    }
    column.append(
      settingsGroup("Environment", footer: startup.environmentNote, in: context, rows: environment))
    var arguments: [NativeView] = startup.arguments.enumerated().map { index, argument in
      ContentPair(context.settingsCaption("\(index + 1)"), value(argument))
    }
    if arguments.isEmpty { arguments.append(context.formDetail(startup.argumentsNote)) }
    column.append(settingsGroup("Arguments", in: context, rows: arguments))
    return column
  }

  private func value(_ text: String) -> NativeView {
    contentLabel(text.isEmpty ? "\"\"" : text, font: Theme.codeFont, selectable: true)
  }
}
