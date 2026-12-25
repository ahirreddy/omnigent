public import AppKit
import Observation
public import OmnigentPlatform
import UniformTypeIdentifiers

/// Local Server preferences for apps that build their own Settings window.
public struct LocalServerSettingsView {
  private let desktop: DesktopController
  /// Creates the view with this desktop's services.
  public init(desktop: DesktopController) { self.desktop = desktop }
  /// Builds the scrolling, native settings form.
  public func makeView(in context: NativeViewContext = .init()) -> NSView {
    LocalServerSettingsTab(
      manager: desktop.localServer, preferences: desktop.localServerPreferences,
      showLogs: desktop.showServerLogs
    ).makeView(in: context)
  }
}

@Observable final class LocalServerSettingsTab {
  let manager: LocalServerManager
  let preferences: LocalServerPreferences
  let showLogs: () -> Void
  private var message: String?
  init(
    manager: LocalServerManager, preferences: LocalServerPreferences, showLogs: @escaping () -> Void
  ) { (self.manager, self.preferences, self.showLogs) = (manager, preferences, showLogs) }
  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    if manager.capability.isAvailable, manager.cli == .notChecked {
      Task { [manager] in await manager.refreshCLI() }
    }
    return MacGeneralSettingsForm(in: context) { [self] ctx in
      let menuBar = DesktopSettingsSection(
        "Menu Bar",
        rows: [
          .toggle(
            "Show Omnigent in the menu bar", fields.showsMenuBarExtra,
            anchor: "settings.local-server.menu-bar")
        ])
      if case .unavailable(let reason) = manager.capability {
        return [DesktopSettingsSection(rows: [.notice(reason.explanation, locked: true)]), menuBar]
      }
      return [
        statusSection(ctx.locale), cliSection(ctx.locale), startupSection(ctx.locale), menuBar,
        DesktopSettingsSection(
          "Logs",
          rows: [
            .actions([
              .init("Show Server Logs") { [showLogs] in showLogs() },
              .init("Open Log Folder") { [self] in
                message = LocalServerActions.revealLogFolder(manager)
              },
            ])
          ] + (message.map { [.notice($0)] } ?? [])),
      ]
    }
  }
  private var fields: NativeValue<LocalServerPreferences> { .constant(preferences) }
  private func statusSection(_ locale: Locale) -> DesktopSettingsSection {
    let (srv, host) = (manager.server, manager.host)
    var rows = [
      ServiceRow.content(
        title: "Server", tone: srv.toneColor, summary: srv.summary, startTitle: "Start",
        canStart: srv.canStart, canStop: srv.canStop,
        start: { [manager] in LocalServerActions.startServer(manager) },
        stop: { [manager] in LocalServerActions.stopServer(manager) })
    ]
    if let own = srv.ownership { rows.append(.value(loc("Started by", locale), own.label)) }
    if let ver = srv.endpoint?.manifest?.serverVersion {
      rows.append(.value(loc("Server version", locale), ver))
    }
    rows.append(
      ServiceRow.content(
        title: "Host", tone: host.toneColor, summary: host.summary, startTitle: "Start…",
        canStart: host.canStart, canStop: host.canStop,
        start: { [manager] in LocalServerActions.startHost(manager, fallback: nil) },
        stop: { [manager] in LocalServerActions.stopHost(manager) }))
    return DesktopSettingsSection(
      "This Mac",
      footer:
        "Hosting lets a server run agents on this Mac. This Mac's own server hosts without asking; any other server asks first.",
      rows: rows)
  }
  private func cliSection(_ locale: Locale) -> DesktopSettingsSection {
    let desc =
      switch manager.cli {
      case .notChecked, .checking: "Looking\u{2026}"
      case .found(let res): res.command.displayString
      case .missing: "Not found"
      }
    var rows: [NativeSettingsContent] = [
      .value(loc("Command", locale), desc, error: manager.cli.resolution == nil, selectable: true)
    ]
    if case .missing(let err) = manager.cli { rows.append(.notice(err.message)) }
    rows.append(
      .actions([
        .init("Choose…", help: "Choose command-line tool") { [self] in
          guard let path = choosePath("Choose the omnigent command-line tool.", directory: false)
          else { return }
          preferences.cliPath = path
          Task { await manager.refreshCLI() }
        },
        .init("Use Automatic", enabled: preferences.cliPath != nil) { [self] in
          preferences.cliPath = nil
          Task { await manager.refreshCLI() }
        },
        .init("Refresh", trailing: true) { [manager] in Task { await manager.refreshCLI() } },
      ]))
    return DesktopSettingsSection(
      "Command-Line Tool",
      footer:
        "Automatic looks on your login shell's PATH, then in ~/.local/bin (uv tool, pipx), Homebrew and ~/.cargo/bin.",
      rows: rows)
  }
  private func startupSection(_ locale: Locale) -> DesktopSettingsSection {
    let autoPort = NativeValue(
      get: { [preferences] in preferences.port == nil },
      set: { [preferences] in preferences.port = $0 ? nil : 6767 })
    var rows: [NativeSettingsContent] = [
      .toggle("Start the server when Omnigent opens", fields.startOnLaunch),
      .toggle("Restart the server or host after a crash", fields.restartOnCrash),
      .toggle("Choose port automatically", autoPort),
    ]
    if preferences.port != nil { rows.append(.port(preferences)) }
    rows += [
      .value(
        loc("Data directory", locale), manager.dataDirectory.path, selectable: true,
        mode: .byTruncatingMiddle),
      .actions([
        .init("Choose…", help: "Choose data directory") { [self] in
          let msg = "Choose the directory for the server's database, artifacts and logs."
          if let path = choosePath(msg, directory: true) { preferences.dataDirectory = path }
        },
        .init("Use Default", enabled: preferences.dataDirectory != nil) { [preferences] in
          preferences.dataDirectory = nil
        },
      ]),
    ]
    return DesktopSettingsSection(
      "Server",
      footer:
        "An automatic port uses 6767 when it is free and is shared with `omnigent run` in Terminal. A fixed port runs a separate server. Changes apply the next time the server starts.",
      rows: rows)
  }
  private func choosePath(_ message: String, directory: Bool) -> String? {
    let panel = NSOpenPanel()
    (
      panel.message, panel.allowsMultipleSelection, panel.canChooseFiles, panel.canChooseDirectories
    ) =
      (message, false, !directory, directory)
    if directory {
      panel.canCreateDirectories = true
    } else {
      (panel.treatsFilePackagesAsDirectories, panel.allowedContentTypes) =
        (true, [.unixExecutable, .item])
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
  }
}

extension NativeSettingsContent {
  static func toggle(
    _ title: String.LocalizationValue, _ value: NativeValue<Bool>, anchor: String? = nil
  ) -> Self {
    .row(
      reuseID: loc(title), make: { LocalPreferenceRow(NativeToggle(id: anchor), anchor: anchor) },
      update: { row, env in
        guard let ctl = row.editor as? NativeToggle else { return }
        ctl.onChange = { value.wrappedValue = $0 }
        ctl.isOn = value.wrappedValue
        row.apply(title, in: env)
      })
  }
  static func port(_ preferences: LocalServerPreferences) -> Self {
    .row(
      reuseID: "port",
      make: { () -> LocalPreferenceRow in
        let field = NativeTextField()
        let row = LocalPreferenceRow(field, field.textField, width: 90)
        field.ended = { [weak row] in row?.commitPort() }
        return row
      },
      update: { row, env in
        row.preferences = preferences
        row.apply("Port", in: env)
        if row.targetControl.currentEditor() == nil { row.showPort() }
      })
  }
  static func picker(
    _ title: String.LocalizationValue, choices: [String], selection: NativeValue<String>,
    enabled: Bool = true
  ) -> Self {
    .row(
      reuseID: loc(title), make: { LocalPreferenceRow(NativeChoicePicker()) },
      update: { row, env in
        guard let ctl = row.editor as? NativeChoicePicker else { return }
        if ctl.items.map(\.title) != choices {
          ctl.items = choices.map { NativeMenuItem(title: $0) }
        }
        ctl.selectedID = selection.wrappedValue
        ctl.onSelect = { selection.wrappedValue = $0 }
        row.apply(title, enabled: enabled, in: env)
      })
  }
  static func actions(_ items: [LocalSettingsActions.Action]) -> Self {
    .row(
      reuseID: items.first.map { loc($0.title) }, make: { LocalSettingsActions() },
      update: { $0.apply(items, in: $1) })
  }
}

final class LocalPreferenceRow: StackRow {
  private let label = NativeLabel.styled()
  let editor: NativeView
  let targetControl: NSControl
  var preferences: LocalServerPreferences?
  private var search: AppKitSettingsRow?
  private var locale = Locale.current
  convenience init(_ control: NSControl, anchor: String? = nil) {
    self.init(control, control, anchor: anchor)
  }
  init(_ editor: NativeView, _ target: NSControl, width: CGFloat? = nil, anchor: String? = nil) {
    (self.editor, targetControl) = (editor, target)
    super.init(.horizontal, spacing: 12, alignment: .center)
    label.configureAccessibility(isElement: false)
    root.append(label, share: 1)
    root.append(editor, fixed: width)
    if let anchor {
      targetControl.identify(anchor)
      search = AppKitSettingsRow(anchor, row: self, control: targetControl)
    }
    attachmentDidChange = { [weak self] in if $0 { self?.search?.revealIfMounted() } }
  }
  func apply(_ title: String.LocalizationValue, enabled: Bool = true, in env: NativeViewContext) {
    locale = env.locale
    root.applyRTL(env.isRightToLeft)
    label.value = loc(title, locale)
    label.align(env.isRightToLeft ? .right : .left)
    targetControl.configureAccessibility(label: label.value)
    targetControl.isEnabled = env.isEnabled && enabled
    setSurface(background: search?.update(in: env), cornerRadius: 5)
    invalidateMeasurement()
  }
  private var format: IntegerFormatStyle<Int> { .number.grouping(.never).locale(locale) }
  func showPort() {
    if let cur = preferences?.port { (editor as? NativeTextField)?.value = cur.formatted(format) }
  }
  func commitPort() {
    // Removing the field for Automatic can end an edit after the port was cleared.
    guard let prefs = preferences, let prev = prefs.port, let field = editor as? NativeTextField
    else { return }
    if let next = try? Int(field.value, format: format, lenient: false),
      (1...65_535).contains(next), next != prev
    {
      prefs.port = next
    }
    showPort()
  }
  override func mouseUp(with event: NSEvent) {
    if targetControl.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) {
      targetControl.performClick(nil)
    }
  }
}

final class LocalSettingsActions: FlowRow {
  struct Action {
    let title: String.LocalizationValue
    let help: String.LocalizationValue?
    let enabled: Bool
    let trailing: Bool
    let perform: @MainActor () -> Void
    init(
      _ title: String.LocalizationValue, help: String.LocalizationValue? = nil,
      enabled: Bool = true, trailing: Bool = false, perform: @escaping @MainActor () -> Void
    ) {
      (self.title, self.help, self.enabled, self.trailing, self.perform) =
        (title, help, enabled, trailing, perform)
    }
  }
  private var buttons: [NativeButton] = []
  private var trailing = false
  private var rtl = false
  func apply(_ actions: [Action], in env: NativeViewContext) {
    (rtl, trailing) = (env.isRightToLeft, actions.last?.trailing == true)
    while buttons.count > actions.count { buttons.removeLast().removeFromSuperview() }
    for (idx, act) in actions.enumerated() {
      if buttons.count == idx {
        let btn = NativeButton("")
        addSubview(btn)
        buttons.append(btn)
      }
      let btn = buttons[idx]
      btn.setTitle(loc(act.title, env.locale))
      btn.configureAccessibility(help: act.help.map { loc($0, env.locale) })
      (btn.isEnabled, btn.onPress) = (env.isEnabled && act.enabled, act.perform)
    }
    invalidateMeasurement()
  }
  override func height(at width: CGFloat, place: Bool) -> CGFloat {
    var (lead, top, bottom): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
    for btn in buttons {
      let size = btn.fittingSize
      if lead > 0 && lead + size.width > width { (top, lead) = (bottom + 6, 0) }
      if trailing && btn === buttons.last { lead = max(0, width - size.width) }
      if place {
        btn.place(
          x: rtl ? width - lead - size.width : lead, y: top, width: size.width, height: size.height)
      }
      (lead, bottom) = (lead + size.width + 8, top + size.height)
    }
    return bottom
  }
}

@Observable final class NotificationSettingsTab {
  let preferences: DesktopPreferences
  let notifications: DesktopNotificationCenter
  let isAvailable: Bool
  var listSounds: @MainActor () throws -> [String] = SystemSounds.names
  private var soundNames: [String] = []
  private var errorMessage: String?
  private let sounds = NativeObservation()
  init(
    preferences: DesktopPreferences, notifications: DesktopNotificationCenter,
    isAvailable: Bool = DesktopNotificationCenter.isAvailable
  ) {
    (self.preferences, self.notifications, self.isAvailable) =
      (preferences, notifications, isAvailable)
  }
  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    var current = preferences.soundName
    sounds.bind { [preferences] in
      preferences.soundName
    } update: { [weak self] name in
      guard let self, current != name else { return }
      current = name
      do { try SystemSounds.play(name) } catch { errorMessage = "Could not play \(name)." }
    }
    do {
      soundNames = try listSounds()
      if !soundNames.contains(preferences.soundName), let first = soundNames.first {
        preferences.soundName =
          soundNames.contains(SystemSounds.defaultName) ? SystemSounds.defaultName : first
      }
    } catch {
      (soundNames, errorMessage) = (
        [], "Could not list system sounds: \(error.localizedDescription)"
      )
    }
    Task { [weak self] in
      guard let self, isAvailable else { return }
      await runAuth("read") { try await self.notifications.refreshAuthorization() }
    }
    return MacGeneralSettingsForm(in: context) { [self] in sections($0.locale) }
  }
  private func sections(_ locale: Locale) -> [DesktopSettingsSection] {
    let fields = NativeValue<DesktopPreferences>.constant(preferences)
    let permLabel =
      switch (isAvailable, notifications.authorization) {
      case (false, _): "Unavailable outside the app"
      case (true, .unknown): "Checking\u{2026}"
      case (true, .notDetermined): "Not requested"
      case (true, .denied): "Off in System Settings"
      case (true, .authorized): "Allowed"
      case (true, .provisional): "Delivered quietly"
      }
    let permAct: LocalSettingsActions.Action? =
      switch notifications.authorization {
      case .notDetermined, .unknown:
        .init("Allow Notifications\u{2026}", enabled: isAvailable) { [weak self] in
          Task {
            await self?.runAuth("request") {
              _ = try await self?.notifications.requestAuthorization()
            }
          }
        }
      case .denied, .provisional:
        .init("Open Notification Settings\u{2026}") { [weak self] in
          let url = DesktopNotificationCenter.systemSettingsURL(
            bundleIdentifier: Bundle.main.bundleIdentifier)
          if let url, NSWorkspace.shared.open(url) { return }
          self?.errorMessage = "Open System Settings > Notifications to change this."
        }
      case .authorized: nil
      }
    let permRows =
      [NativeSettingsContent.value(loc("Permission", locale), permLabel)]
      + (permAct.map { [.actions([$0])] } ?? [])
    let soundRows: [NativeSettingsContent] =
      [
        .toggle("Play sound", fields.soundEnabled, anchor: "settings.notifications.play-sound"),
        .picker(
          "Sound", choices: soundNames, selection: fields.soundName,
          enabled: preferences.soundEnabled && !soundNames.isEmpty),
      ] + (errorMessage.map { [.value($0, error: true)] } ?? [])
    return [
      DesktopSettingsSection(rows: permRows),
      DesktopSettingsSection(
        "Notify when",
        footer: "The conversation you are viewing in the frontmost window never notifies.",
        rows: [
          .toggle("A turn finishes", fields.notifyTurnEnded),
          .toggle("An agent asks for input", fields.notifyElicitations),
          .toggle("A runner goes offline", fields.notifyRunnerOffline),
        ]),
      DesktopSettingsSection("Sound", rows: soundRows),
    ]
  }
  private func runAuth(_ desc: String, _ op: () async throws -> Void) async {
    do { try await op() } catch {
      errorMessage = "Could not \(desc) notification permission: \(error)"
    }
  }
}
