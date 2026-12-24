public import Foundation
public import OmnigentCoreFFI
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
    if let catalog = state.catalog,
      let plugin = catalog.plugins.first(where: { $0.id == route.plugin.value })
    {
      return HarnessPluginPage(
        plugin: plugin, skillsOpen: catalog.skillsOpen, back: { route.plugin.value = nil },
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

// MARK: - HarnessFixSheet

/// The fix sheet for a harness on a host (the web's `HarnessFixDialog` beyond first setup).
public struct HarnessFixSheetState: Equatable, Sendable {
  /// What the sheet shows.
  public enum Phase: Equatable, Sendable {
    /// Before switching: who is signed in, and whether an account can be named.
    case confirmSwitch(account: String?, asksForEmail: Bool)
    /// In progress.
    case working(String)
    /// Enter `code` at `link` before `expiresAt`.
    case deviceCode(link: URL?, code: String, expiresAt: Date)
    /// Another sign-in is running on the host.
    case waitingForOtherSignIn
    /// Run `command` on the host, then check again.
    case runCommand(command: String, hint: String, stillNotReady: Bool)
    /// More setup is needed; Continue opens the setup sheet.
    case needsSetup(String)
    /// Failed.
    case failed(String)
    /// Done.
    case done(String)
  }

  /// The title.
  public var title: String
  /// The host's name.
  public var hostName: String
  /// What shows.
  public var phase: Phase
  /// A Check Again is in flight.
  public var isChecking: Bool

  /// Creates the state.
  public init(title: String, hostName: String, phase: Phase, isChecking: Bool = false) {
    self.title = title
    self.hostName = hostName
    self.phase = phase
    self.isChecking = isChecking
  }
}

/// What the fix sheet can do.
public struct HarnessFixActions {
  /// Sign out and switch, signing in as the optional email.
  public var confirmSwitch: @MainActor (String?) -> Void
  /// Check the harness again after running a command.
  public var checkAgain: @MainActor () -> Void
  /// Try the failed step again.
  public var retry: @MainActor () -> Void
  /// Continue in the setup sheet.
  public var continueSetup: @MainActor () -> Void
  /// Close; cancels a pending sign-in.
  public var close: @MainActor () -> Void

  /// Creates the actions.
  public init(
    confirmSwitch: @escaping @MainActor (String?) -> Void,
    checkAgain: @escaping @MainActor () -> Void, retry: @escaping @MainActor () -> Void,
    continueSetup: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void
  ) {
    self.confirmSwitch = confirmSwitch
    self.checkAgain = checkAgain
    self.retry = retry
    self.continueSetup = continueSetup
    self.close = close
  }
}

/// Switches a harness's account, signs it in with a device code, updates it, or walks through a
/// sign-in command run on the host, with Check Again.
public struct HarnessFixSheet: SettingsContent {
  private let state: HarnessFixSheetState
  private let actions: HarnessFixActions

  /// Creates the sheet.
  public init(state: HarnessFixSheetState, actions: HarnessFixActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the repair form for a harness that needs attention.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let email = NativeValue.local("")
      let page = NativeStack(spacing: 14, insets: ContentInsets(16))
      page.identify("harness-fix-sheet")
      page.append(ObservedContent { context.formHeading(input.value.state.title) })
      let body = ObservedContent(
        reading: { input.value.state.phase },
        render: { _ in
          input.value.content(email, in: context)
        })
      page.append(NativeScrollPane(content: body), share: 1)
      page.append(ObservedContent { input.value.toolbar(email, in: context) })
      return page
    }
  }

  /// Applies the latest repair state without clearing the email field.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  private func content(_ email: NativeValue<String>, in context: NativeViewContext) -> NativeView {
    let host = state.hostName
    var rows: [NativeView] = []
    switch state.phase {
    case .confirmSwitch(let account, let asksForEmail):
      return confirmation(account, asksForEmail: asksForEmail, email: email, in: context)
    case .working(let message):
      rows.append(LoadingCaptionView(title: message))
      rows.append(context.formDetail("This can take a few minutes."))
    case .deviceCode(let link, let code, let expiresAt):
      return HarnessDeviceCodeSection(link: link, code: code, expiresAt: expiresAt).makeView(
        in: context)
    case .waitingForOtherSignIn:
      rows.append(
        LoadingCaptionView(
          title: "Another sign-in is already in progress on \(host). Waiting for it to finish…"))
    case .runCommand(let command, let hint, let stillNotReady):
      rows.append(context.settingsCaption("Run this in a terminal on \(host), then come back."))
      rows.append(CopyCommandButton(command: command).makeView(in: context))
      rows.append(context.formDetail(hint))
      if stillNotReady {
        let label = context.settingsError("Still not signed in on \(host).")
        label.identify("harness-fix-still-not-ready")
        rows.append(label)
      }
    case .needsSetup(let message):
      rows.append(
        contentCaption(
          message, symbol: "exclamationmark.triangle", in: context, color: .systemOrange))
    case .failed(let message):
      rows.append(
        context.settingsCaption(
          "Nothing changed on \(host). Try again, or run setup in a terminal on that machine."))
      let failure = context.settingsError(message)
      failure.identify("harness-fix-error")
      rows.append(failure)
      rows.append(CopyCommandButton(command: "omni setup").makeView(in: context))
    case .done(let message):
      let label = contentCaption(
        message, symbol: "checkmark.circle.fill", in: context, color: .systemGreen)
      label.identify("harness-fix-done")
      rows.append(label)
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func confirmation(
    _ account: String?, asksForEmail: Bool, email: NativeValue<String>,
    in context: NativeViewContext
  ) -> NativeView {
    let host = state.hostName
    var rows: [NativeView] = []
    rows.append(
      context.settingsCaption("\(host) is signed in as \(account ?? "the current account")."))
    let message =
      "Switching signs this machine out of that account. Every session on \(host) that uses this "
      + "harness will use the new account. Running sessions keep working until their token expires."
    rows.append(
      contentCaption(
        message, symbol: "exclamationmark.triangle", in: context, color: .systemOrange))
    if asksForEmail {
      rows.append(
        context.settingsField(
          "Account to sign in with (optional)",
          placeholder: "name@example.com", text: email, identifier: "harness-fix-email"))
    }
    return settingsGroup(in: context, rows: rows)
  }

  private func toolbar(_ email: NativeValue<String>, in context: NativeViewContext) -> NativeView {
    func close(_ title: String) -> ContentAction {
      let button = ContentAction(title, in: context, action: actions.close)
      #if os(macOS)
        button.keyEquivalent = "\u{1B}"
      #endif
      return button
    }
    switch state.phase {
    case .confirmSwitch:
      let change = ContentAction("Sign Out and Switch", in: context) {
        let address = email.value.trimmingCharacters(in: .whitespaces)
        actions.confirmSwitch(address.isEmpty ? nil : address)
      }
      change.identify("harness-fix-confirm-switch")
      return context.settingsActions([close("Cancel"), change])
    case .runCommand:
      let check = ContentAction(
        state.isChecking ? "Checking…" : "Check Again", in: context,
        action: actions.checkAgain)
      check.isEnabled = context.isEnabled && !state.isChecking
      check.identify("harness-fix-check-again")
      return context.settingsActions([close("Close"), check])
    case .needsSetup:
      let setup = ContentAction("Continue Setup…", in: context, action: actions.continueSetup)
      return context.settingsActions([close("Close"), setup])
    case .failed:
      let retry = ContentAction("Try Again", in: context, action: actions.retry)
      retry.identify("harness-fix-retry")
      return context.settingsActions([close("Close"), retry])
    case .done: return context.settingsActions([close("Done")])
    case .working, .deviceCode, .waitingForOtherSignIn:
      return context.settingsActions([close("Cancel")])
    }
  }
}

/// Device sign-in keeps the one-time code visible while the host waits for authorization.
struct HarnessDeviceCodeSection: SettingsContent {
  let link: URL?
  let code: String
  let expiresAt: Date

  func makeView(in context: NativeViewContext) -> NativeView {
    guard let link else {
      return context.settingsError("The host returned an invalid sign-in link.")
    }
    let open = ContentAction("Open Sign-In Page", symbol: "arrow.up.right.square", in: context) {
      context.openURL(link)
    }
    open.identify("harness-fix-open-link")
    let links = NativeStack(
      .horizontal, spacing: 10,
      views: [
        open, CopyValueButton(value: link.absoluteString, title: "Copy Link").makeView(in: context),
      ])
    let first = NativeStack(
      spacing: 8,
      views: [
        context.settingsCaption(
          "1. Open the ChatGPT sign-in page and choose the account for Codex."), links,
      ])
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.title2).pointSize, weight: .semibold)
    let label = contentLabel(code, font: font, selectable: true)
    label.identify("harness-fix-code")
    let copy = CopyValueButton(value: code, title: "Copy Code").makeView(in: context)
    let second = NativeStack(
      spacing: 8,
      views: [
        context.settingsCaption("2. Enter this one-time code when asked:"),
        ContentPair(label, copy),
      ])
    return settingsGroup(
      in: context, rows: [first, second, DeviceSignInTimer(expiresAt: expiresAt)])
  }

  /// `m:ss` until `date`, never negative.
  static func countdown(until date: Date, now: Date) -> String {
    // A server's expiry can be any 64-bit value, which needn't fit an `Int` once it is relative.
    let remaining = date.timeIntervalSince(now).rounded(.up)
    let seconds = remaining > 0 ? Int(min(remaining, TimeInterval(Int32.max))) : 0
    let remainder = seconds % 60
    return "\(seconds / 60):\(remainder < 10 ? "0" : "")\(remainder)"
  }
}

private final class DeviceSignInTimer: NativeSlot {
  private var task: Task<Void, Never>?

  init(expiresAt: Date) {
    let caption = LoadingCaptionView(title: "")
    super.init(frame: .zero)
    content = caption
    attachmentDidChange = { [weak self] attached in
      self?.task?.cancel()
      guard attached else { return }
      self?.task = Task {
        while !Task.isCancelled {
          let remaining = HarnessDeviceCodeSection.countdown(until: expiresAt, now: .now)
          caption.title = "Waiting for you to finish in the browser… Code expires in \(remaining)."
          if remaining == "0:00" { break }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }

  deinit { task?.cancel() }
}

struct CopyValueButton: SettingsContent {
  let value: String
  let title: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let copied = NativeValue.local(false)
    return ObservedContent(
      reading: { copied.value },
      render: { done in
        let button = ContentAction(
          done ? "Copied" : title, symbol: done ? "checkmark" : "doc.on.doc",
          in: context
        ) {
          Pasteboard.copy(value)
          copied.value = true
        }
        button.describeContent(title)
        return button
      })
  }
}
