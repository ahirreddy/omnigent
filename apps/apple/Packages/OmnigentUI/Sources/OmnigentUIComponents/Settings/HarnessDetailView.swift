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
    /// Variable name.
    public let name: String
    /// Variable value.
    public let value: String
    /// Stable identity matching ``name``.
    public var id: String { name }
    /// Creates a variable.
    public init(name: String, value: String) { (self.name, self.value) = (name, value) }
  }
  /// Resolved startup command or executable path.
  public var command: String
  /// Whether the executable was found.
  public var found: Bool
  /// Origin description for the command.
  public var source: String
  /// Whether environment overrides are listed individually.
  public var listsEnvironment: Bool
  /// Environment overrides.
  public var environment: [Variable]
  /// Explanatory note under the environment list.
  public var environmentNote: String
  /// Startup arguments.
  public var arguments: [String]
  /// Explanatory note when arguments are empty.
  public var argumentsNote: String
  /// Creates the state.
  public init(
    command: String, found: Bool, source: String, listsEnvironment: Bool,
    environment: [Variable], environmentNote: String, arguments: [String], argumentsNote: String
  ) {
    (self.command, self.found, self.source, self.listsEnvironment) = (
      command, found, source, listsEnvironment
    )
    (self.environment, self.environmentNote, self.arguments, self.argumentsNote) = (
      environment, environmentNote, arguments, argumentsNote
    )
  }
}

/// One harness on one host: Settings > Harnesses > a harness.
public struct HarnessDetailState: Equatable, Sendable {
  /// Availability state of the startup command section.
  public enum Startup: Equatable, Sendable {
    case hidden
    case loading
    case unavailable(String)
    case loaded(HarnessStartupState)
  }
  /// A problem with the harness and the button that fixes it.
  public struct Warning: Equatable, Sendable {
    /// Problem description.
    public var message: String
    /// Repair button label, or `nil` when not fixable in-app.
    public var action: String?
    /// Creates a warning.
    public init(message: String, action: String?) {
      (self.message, self.action) = (message, action)
    }
  }
  /// Harness identifier for its glyph.
  public var harness: String
  /// Display name.
  public var name: String
  /// Host display name.
  public var hostName: String
  /// Status summary, if reported.
  public var status: String?
  /// Whether the harness is ready.
  public var isReady: Bool
  /// Active warning and optional fix action.
  public var warning: Warning?
  /// Credential row title.
  public var credentialLabel: String
  /// Credential row subtitle.
  public var credentialDescription: String
  /// Whether the credential row indicates a warning.
  public var credentialWarning: Bool
  /// Credential action button title, if any.
  public var credentialAction: String?
  /// Notice describing the last completed fix.
  public var notice: String?
  /// Startup command section state.
  public var startup: Startup
  /// Catalog tabs (MCP servers, skills, plugins), if available.
  public var catalog: HarnessCatalogState?
  /// Currently opened skill detail page, if any.
  public var skillPage: HarnessSkillPageState?
  /// Creates the state.
  public init(
    harness: String, name: String, hostName: String, status: String? = nil, isReady: Bool = false,
    warning: Warning? = nil, credentialLabel: String, credentialDescription: String,
    credentialWarning: Bool = false, credentialAction: String? = nil, notice: String? = nil,
    startup: Startup = .hidden
  ) {
    (self.harness, self.name, self.hostName, self.status, self.isReady, self.warning) = (
      harness, name, hostName, status, isReady, warning
    )
    (
      self.credentialLabel, self.credentialDescription, self.credentialWarning,
      self.credentialAction, self.notice, self.startup
    ) = (
      credentialLabel, credentialDescription, credentialWarning, credentialAction, notice, startup
    )
  }
}

/// Actions exposed by the harness detail view.
public struct HarnessDetailActions {
  /// Returns to the harness list.
  public var back: @MainActor () -> Void
  /// Invokes the warning repair button.
  public var fixWarning: @MainActor () -> Void
  /// Invokes the credential action button.
  public var fixCredential: @MainActor () -> Void
  /// Opens a skill's page; `nil` leaves skills non-interactive.
  public var openSkill: (@MainActor (HarnessCatalogState.Skill) -> Void)?
  /// Closes the open skill page.
  public var closeSkill: (@MainActor () -> Void)?
  /// Probes an expanded MCP server's tools by id.
  public var probeServer: (@MainActor (String) -> Void)?
  /// Toggles an MCP server on or off for Omnigent sessions.
  public var setServerEnabled: (@MainActor (String, Bool) -> Void)?
  /// Creates the actions.
  public init(
    back: @escaping @MainActor () -> Void, fixWarning: @escaping @MainActor () -> Void,
    fixCredential: @escaping @MainActor () -> Void
  ) { (self.back, self.fixWarning, self.fixCredential) = (back, fixWarning, fixCredential) }
}

/// Harness status, credential actions, catalog tabs, and startup configuration.
public struct HarnessDetailView: SettingsContent {
  private let state: HarnessDetailState
  private let actions: HarnessDetailActions
  /// Creates the details.
  public init(state: HarnessDetailState, actions: HarnessDetailActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds a harness detail page with its available configuration actions.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let route = Route()
      return context.scrollPage([ObservedContent { input.value.page(route, in: context) }])
    }
  }
  /// Refreshes harness details while preserving the current setup route.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }

  private struct Route {
    let tab = NativeValue<HarnessCatalogState.Tab?>.local(nil)
    let plugin = NativeValue<String?>.local(nil)
    let servers = NativeValue.local(false)
    let expanded = NativeValue<Set<String>>.local([])
  }

  private func page(_ route: Route, in ctx: NativeViewContext) -> NativeView {
    if let page = state.skillPage, let close = actions.closeSkill {
      return harnessSkillPage(page, back: close, in: ctx)
    }
    if let catalog = state.catalog,
      let plugin = catalog.plugins.first(where: { $0.id == route.plugin.value })
    {
      return harnessPluginPage(
        plugin, skillsOpen: catalog.skillsOpen, back: { route.plugin.value = nil },
        openSkill: actions.openSkill, showsServers: route.servers, in: ctx)
    }
    guard let catalog = state.catalog else {
      return vStack(16, [header(in: ctx), settings(in: ctx)])
    }
    let tab = NativeValue({ route.tab.value ?? catalog.firstTab }, { route.tab.value = $0 })
    return vStack(
      16,
      [
        header(in: ctx),
        ctx.choiceRow(
          "View", id: "harness-catalog-tabs", selection: tab, segmented: true,
          choices: HarnessCatalogState.Tab.allCases, title: catalog.label),
        ObservedContent(
          { tab.value },
          {
            $0 == .settings
              ? settings(in: ctx)
              : harnessCatalogList(
                catalog, tab: $0, openSkill: actions.openSkill,
                openPlugin: { (route.servers.value, route.plugin.value) = (false, $0.id) },
                probeServer: actions.probeServer, setServerEnabled: actions.setServerEnabled,
                expanded: route.expanded, in: ctx)
          }),
      ])
  }

  private func header(in ctx: NativeViewContext) -> NativeView {
    let title = vStack(2, [ctx.formHeading(state.name)])
    if let status = state.status {
      title.append(ctx.formDetail(status, color: state.isReady ? .systemGreen : .systemOrange))
    }
    var rows: [NativeView] = [
      settingsRow(
        leading: HarnessGlyph(harness: state.harness, size: 28).makeView(in: ctx), title,
        spacing: 10),
      ContentPair(ctx.caption("Machine"), ctx.caption(state.hostName)),
    ]
    if let notice = state.notice {
      rows.append(ctx.noticeView(notice).named("harness-detail-notice"))
    }
    if let warning = state.warning {
      let label = ctx.warningView(warning.message, filled: true)
      rows.append(
        warning.action.map {
          ContentPair(
            label, ctx.actionButton($0, id: "harness-detail-fix", action: actions.fixWarning))
        } ?? label)
    }
    return vStack(
      10,
      [
        ctx.backButton("Harnesses", id: "harness-detail-back", action: actions.back),
        ctx.group(rows),
      ])
  }

  private func settings(in ctx: NativeViewContext) -> NativeView {
    let trailing: [NativeView] =
      state.credentialAction.map {
        [
          ctx.actionButton(
            $0, id: "harness-detail-credential-action", action: actions.fixCredential)
        ]
      } ?? (state.isReady ? [ctx.formDetail("Configured", color: .systemGreen)] : [])
    let line = settingsRow(
      leading: contentIcon(
        state.credentialWarning ? "exclamationmark.triangle" : "key",
        color: state.credentialWarning ? .systemOrange : .secondaryText),
      ctx.caption(state.credentialLabel, detail: state.credentialDescription),
      trailing: trailing, spacing: 10
    ).named("harness-detail-credential")
    let startupView: NativeView? =
      switch state.startup {
      case .hidden: nil
      case .loading: ctx.group("Startup Configuration", [LoadingCaptionView(title: "Loading…")])
      case .unavailable(let reason): ctx.group("Startup Configuration", [ctx.formDetail(reason)])
      case .loaded(let startup): startupSections(startup, in: ctx)
      }
    return vStack(16, [ctx.group("Credential", [line])] + (startupView.map { [$0] } ?? []))
  }

  private func startupSections(_ startup: HarnessStartupState, in ctx: NativeViewContext)
    -> NativeView
  {
    func code(_ text: String) -> NativeView {
      contentLabel(text.isEmpty ? "\"\"" : text, font: Theme.codeFont, selectable: true)
    }
    var command: [NativeView] = [
      contentLabel(startup.command, font: Theme.codeFont, selectable: true)
    ]
    if !startup.found {
      command.append(ctx.formDetail("Executable not found.", color: .systemOrange))
    }
    var environment: [NativeView] = startup.environment.map {
      ContentPair(contentLabel($0.name, font: Theme.codeFont), code($0.value))
    }
    if environment.isEmpty && startup.listsEnvironment {
      environment.append(ctx.formDetail("None configured"))
    }
    var arguments: [NativeView] = startup.arguments.enumerated().map {
      ContentPair(ctx.caption("\($0 + 1)"), code($1))
    }
    if arguments.isEmpty { arguments.append(ctx.formDetail(startup.argumentsNote)) }
    return vStack(
      16,
      [
        ctx.group(
          "Startup Configuration",
          footer:
            "\(startup.source) Read-only host defaults, not a running session’s full command or "
            + "environment. Sessions and workspaces may override these.", command),
        ctx.group("Environment", footer: startup.environmentNote, environment),
        ctx.group("Arguments", arguments),
      ])
  }
}

/// State for the harness repair sheet.
public struct HarnessFixSheetState: Equatable, Sendable {
  /// Step currently shown by the repair sheet.
  public enum Phase: Equatable, Sendable {
    case confirmSwitch(account: String?, asksForEmail: Bool)
    case working(String)
    case deviceCode(link: URL?, code: String, expiresAt: Date)
    case waitingForOtherSignIn
    case runCommand(command: String, hint: String, stillNotReady: Bool)
    case needsSetup(String)
    case failed(String)
    case done(String)
  }
  /// Sheet title.
  public var title: String
  /// Host display name.
  public var hostName: String
  /// Active phase.
  public var phase: Phase
  /// Whether a Check Again request is in flight.
  public var isChecking: Bool
  /// Creates the state.
  public init(title: String, hostName: String, phase: Phase, isChecking: Bool = false) {
    (self.title, self.hostName, self.phase, self.isChecking) = (title, hostName, phase, isChecking)
  }
}

/// Actions exposed by the harness repair sheet.
public struct HarnessFixActions {
  /// Confirms signing out and switching accounts, optionally with an email hint.
  public var confirmSwitch: @MainActor (String?) -> Void
  /// Re-checks readiness after running a terminal command.
  public var checkAgain: @MainActor () -> Void
  /// Retries the failed step.
  public var retry: @MainActor () -> Void
  /// Opens the setup sheet to complete remaining steps.
  public var continueSetup: @MainActor () -> Void
  /// Closes the sheet and cancels any pending sign-in.
  public var close: @MainActor () -> Void
  /// Creates the actions.
  public init(
    confirmSwitch: @escaping @MainActor (String?) -> Void,
    checkAgain: @escaping @MainActor () -> Void, retry: @escaping @MainActor () -> Void,
    continueSetup: @escaping @MainActor () -> Void, close: @escaping @MainActor () -> Void
  ) {
    (self.confirmSwitch, self.checkAgain, self.retry, self.continueSetup, self.close) = (
      confirmSwitch, checkAgain, retry, continueSetup, close
    )
  }
}

/// Repair sheet for switching accounts, device sign-in, updates, or setup commands.
public struct HarnessFixSheet: SettingsContent {
  private let state: HarnessFixSheetState
  private let actions: HarnessFixActions
  /// Creates the sheet.
  public init(state: HarnessFixSheetState, actions: HarnessFixActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the repair form for a harness that needs attention.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let email = NativeValue.local("")
      return context.sheetLayout(
        heading: ObservedContent { context.formHeading(input.value.state.title) },
        id: "harness-fix-sheet", spacing: 14,
        body: ObservedContent(
          { input.value.state.phase }, { _ in input.value.content(email, in: context) }),
        footer: ObservedContent { input.value.toolbar(email, in: context) })
    }
  }
  /// Applies the latest repair state without clearing the email field.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }

  private func content(_ email: NativeValue<String>, in ctx: NativeViewContext) -> NativeView {
    let host = state.hostName
    var rows: [NativeView] = []
    switch state.phase {
    case .confirmSwitch(let account, let asksForEmail):
      rows = [
        ctx.caption("\(host) is signed in as \(account ?? "the current account")."),
        ctx.warningView(
          "Switching signs this machine out of that account. Every session on \(host) that uses "
            + "this harness will use the new account. Running sessions keep working until their token expires."
        ),
      ]
      if asksForEmail {
        rows.append(
          ctx.fieldRow(
            "Account to sign in with (optional)", placeholder: "name@example.com", text: email,
            id: "harness-fix-email"))
      }
    case .working(let message):
      rows = [LoadingCaptionView(title: message), ctx.formDetail("This can take a few minutes.")]
    case .deviceCode(let link, let code, let expiresAt):
      return deviceCodeSection(link: link, code: code, expiresAt: expiresAt, in: ctx)
    case .waitingForOtherSignIn:
      rows = [
        LoadingCaptionView(
          title: "Another sign-in is already in progress on \(host). Waiting for it to finish…")
      ]
    case .runCommand(let command, let hint, let stillNotReady):
      rows = [
        ctx.caption("Run this in a terminal on \(host), then come back."),
        CopyCommandButton(command: command).makeView(in: ctx), ctx.formDetail(hint),
      ]
      if stillNotReady {
        rows.append(
          ctx.errorView("Still not signed in on \(host).").named("harness-fix-still-not-ready"))
      }
    case .needsSetup(let message): rows = [ctx.warningView(message)]
    case .failed(let message):
      rows = [
        ctx.caption(
          "Nothing changed on \(host). Try again, or run setup in a terminal on that machine."),
        ctx.errorView(message).named("harness-fix-error"),
        CopyCommandButton(command: "omni setup").makeView(in: ctx),
      ]
    case .done(let message): rows = [ctx.noticeView(message).named("harness-fix-done")]
    }
    return ctx.group(rows)
  }

  private func toolbar(_ email: NativeValue<String>, in ctx: NativeViewContext) -> NativeView {
    func footer(_ closeTitle: String, _ extra: NativeView? = nil) -> NativeView {
      let cancel = ctx.cancelButton(closeTitle, action: actions.close)
      return ctx.bar(extra.map { [cancel, $0] } ?? [cancel])
    }
    switch state.phase {
    case .confirmSwitch:
      return footer(
        "Cancel",
        ctx.actionButton("Sign Out and Switch", id: "harness-fix-confirm-switch") {
          actions.confirmSwitch(email.value.trimmedSpaces.nilIfEmpty)
        })
    case .runCommand:
      return footer(
        "Close",
        ctx.actionButton(
          state.isChecking ? "Checking…" : "Check Again", id: "harness-fix-check-again",
          enabled: !state.isChecking, action: actions.checkAgain))
    case .needsSetup:
      return footer(
        "Close", ContentAction("Continue Setup…", in: ctx, action: actions.continueSetup))
    case .failed:
      return footer(
        "Close", ctx.actionButton("Try Again", id: "harness-fix-retry", action: actions.retry))
    case .done: return footer("Done")
    case .working, .deviceCode, .waitingForOtherSignIn: return footer("Cancel")
    }
  }

  private func deviceCodeSection(
    link: URL?, code: String, expiresAt: Date, in ctx: NativeViewContext
  ) -> NativeView {
    guard let link else { return ctx.errorView("The host returned an invalid sign-in link.") }
    func copyButton(_ value: String, title: String) -> ContentAction {
      let button = ContentAction(title, symbol: "doc.on.doc", in: ctx) {}
      button.describeContent(title)
      button.invoke = { [weak button] in
        Pasteboard.copy(value)
        button?.setPresentation(title: "Copied", symbol: "checkmark")
      }
      return button
    }
    let open = ctx.actionButton(
      "Open Sign-In Page", symbol: "arrow.up.right.square", id: "harness-fix-open-link"
    ) { ctx.openURL(link) }
    let first = vStack(
      8,
      [
        ctx.caption("1. Open the ChatGPT sign-in page and choose the account for Codex."),
        hStack(10, [open, copyButton(link.absoluteString, title: "Copy Link")]),
      ])
    let codeLabel = contentLabel(
      code, font: .monospaced(size: ctx.font(.title2).pointSize, weight: .semibold),
      selectable: true
    ).named("harness-fix-code")
    let second = vStack(
      8,
      [
        ctx.caption("2. Enter this one-time code when asked:"),
        ContentPair(codeLabel, copyButton(code, title: "Copy Code")),
      ])
    return ctx.group([first, second, DeviceSignInTimer(expiresAt: expiresAt)])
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
          let rem = Self.countdown(until: expiresAt, now: .now)
          caption.title = "Waiting for you to finish in the browser… Code expires in \(rem)."
          if rem == "0:00" { break }
          try? await Task.sleep(for: .seconds(1))
        }
      }
    }
  }
  deinit { task?.cancel() }
  private static func countdown(until date: Date, now: Date) -> String {
    let rem = date.timeIntervalSince(now).rounded(.up)
    let sec = rem > 0 ? Int(min(rem, TimeInterval(Int32.max))) : 0
    return "\(sec / 60):\(sec % 60 < 10 ? "0" : "")\(sec % 60)"
  }
}
