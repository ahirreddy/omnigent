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
    manager: LocalServerManager, preferences: LocalServerPreferences,
    showLogs: @escaping () -> Void
  ) {
    self.manager = manager
    self.preferences = preferences
    self.showLogs = showLogs
  }

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    if manager.capability.isAvailable, manager.cli == .notChecked {
      Task { [manager] in await manager.refreshCLI() }
    }
    return MacGeneralSettingsForm(in: context) { [self] context in
      if case .unavailable(let reason) = manager.capability {
        return [
          DesktopSettingsSection(
            rows: [LocalServerNotice.content(reason.explanation, locked: true)]),
          menuBarSection,
        ]
      }
      return [
        statusSection(context.locale), cliSection(context.locale), startupSection(context.locale),
        menuBarSection, logsSection,
      ]
    }
  }

  private var fields: NativeValue<LocalServerPreferences> { .constant(preferences) }

  private func statusSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = [
      ServiceRow.content(
        title: "Server", tone: manager.server.tone, summary: manager.server.summary,
        startTitle: "Start", canStart: manager.server.canStart, canStop: manager.server.canStop,
        start: { [manager] in LocalServerActions.startServer(manager) },
        stop: { [manager] in LocalServerActions.stopServer(manager) })
    ]
    if let ownership = manager.server.ownership {
      rows.append(
        SettingsValueRow.content(
          String(localized: "Started by", locale: locale), value: ownership.label))
    }
    if let version = manager.server.endpoint?.manifest?.serverVersion {
      rows.append(
        SettingsValueRow.content(
          String(localized: "Server version", locale: locale), value: version))
    }
    rows.append(
      ServiceRow.content(
        title: "Host", tone: manager.host.tone, summary: manager.host.summary,
        startTitle: "Start…", canStart: manager.host.canStart, canStop: manager.host.canStop,
        start: { [manager] in LocalServerActions.startHost(manager, fallback: nil) },
        stop: { [manager] in LocalServerActions.stopHost(manager) }))
    return DesktopSettingsSection(
      "This Mac",
      footer:
        "Hosting lets a server run agents on this Mac. This Mac's own server hosts without asking; any other server asks first.",
      rows: rows)
  }

  private func cliSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = [
      SettingsValueRow.content(
        String(localized: "Command", locale: locale), value: cliDescription,
        error: manager.cli.resolution == nil, selectable: true)
    ]
    if case .missing(let error) = manager.cli {
      rows.append(LocalServerNotice.content(error.message))
    }
    rows.append(
      LocalSettingsActions.content([
        .init("Choose…", help: "Choose command-line tool", perform: chooseCLI),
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

  private var cliDescription: String {
    switch manager.cli {
    case .notChecked, .checking: "Looking\u{2026}"
    case .found(let resolution): resolution.command.displayString
    case .missing: "Not found"
    }
  }

  private func startupSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = [
      LocalPreferenceRow.toggle("Start the server when Omnigent opens", fields.startOnLaunch),
      LocalPreferenceRow.toggle("Restart the server or host after a crash", fields.restartOnCrash),
      LocalPreferenceRow.toggle("Choose port automatically", automaticPort),
    ]
    if preferences.port != nil { rows.append(LocalPreferenceRow.port(preferences)) }
    rows.append(
      SettingsValueRow.content(
        String(localized: "Data directory", locale: locale), value: manager.dataDirectory.path,
        selectable: true, lineBreakMode: .byTruncatingMiddle))
    rows.append(
      LocalSettingsActions.content([
        .init("Choose…", help: "Choose data directory", perform: chooseDataDirectory),
        .init("Use Default", enabled: preferences.dataDirectory != nil) { [preferences] in
          preferences.dataDirectory = nil
        },
      ]))
    return DesktopSettingsSection(
      "Server",
      footer:
        "An automatic port uses 6767 when it is free and is shared with `omnigent run` in Terminal. A fixed port runs a separate server. Changes apply the next time the server starts.",
      rows: rows)
  }

  private var menuBarSection: DesktopSettingsSection {
    DesktopSettingsSection(
      "Menu Bar",
      rows: [
        LocalPreferenceRow.toggle(
          "Show Omnigent in the menu bar", fields.showsMenuBarExtra,
          anchor: "settings.local-server.menu-bar")
      ])
  }

  private var logsSection: DesktopSettingsSection {
    var rows: [NativeSettingsContent] = [
      LocalSettingsActions.content([
        .init("Show Server Logs") { [showLogs] in showLogs() },
        .init("Open Log Folder") { [self] in
          message = LocalServerActions.revealLogFolder(manager)
        },
      ])
    ]
    if let message { rows.append(LocalServerNotice.content(message)) }
    return DesktopSettingsSection("Logs", rows: rows)
  }

  private var automaticPort: NativeValue<Bool> {
    NativeValue(
      get: { [preferences] in preferences.port == nil },
      set: { [preferences] in preferences.port = $0 ? nil : 6767 })
  }

  private func choosePath(message: String, directory: Bool) -> String? {
    let panel = NSOpenPanel()
    panel.message = message
    panel.allowsMultipleSelection = false
    panel.canChooseFiles = !directory
    panel.canChooseDirectories = directory
    if directory {
      panel.canCreateDirectories = true
    } else {
      panel.treatsFilePackagesAsDirectories = true
      panel.allowedContentTypes = [.unixExecutable, .item]
    }
    return panel.runModal() == .OK ? panel.url?.path : nil
  }

  private func chooseCLI() {
    guard let path = choosePath(message: "Choose the omnigent command-line tool.", directory: false)
    else { return }
    preferences.cliPath = path
    Task { await manager.refreshCLI() }
  }

  private func chooseDataDirectory() {
    let message = "Choose the directory for the server's database, artifacts and logs."
    guard let path = choosePath(message: message, directory: true) else { return }
    preferences.dataDirectory = path
  }
}

final class LocalPreferenceRow: NativeLayoutView {
  private let stack = NativeStack(.horizontal, spacing: 12, alignment: .center)
  private let label = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private let targetControl: NSControl
  private var toggle: NativeToggle?
  private var portField: NativeTextField?
  private var picker: NativeChoicePicker?
  private var preferences: LocalServerPreferences?
  private var search: AppKitSettingsRow?
  private var locale = Locale.current

  static func toggle(
    _ title: String.LocalizationValue, _ value: NativeValue<Bool>, anchor: String? = nil
  ) -> NativeSettingsContent {
    NativeSettingsContent.row(
      reuseID: String(localized: title),
      make: {
        let control = NativeToggle(id: anchor)
        let row = LocalPreferenceRow(editor: control, target: control, anchor: anchor)
        row.toggle = control
        return row
      },
      update: { (row: LocalPreferenceRow, environment) in
        row.toggle?.onChange = { value.wrappedValue = $0 }
        row.apply(title, in: environment)
        row.toggle?.isOn = value.wrappedValue
      })
  }

  static func port(_ preferences: LocalServerPreferences) -> NativeSettingsContent {
    NativeSettingsContent.row(
      reuseID: "port",
      make: {
        let field = NativeTextField()
        let row = LocalPreferenceRow(editor: field, target: field.textField, fixedWidth: 90)
        row.portField = field
        field.ended = { [weak row] in row?.commitPort() }
        return row
      },
      update: { (row: LocalPreferenceRow, environment) in
        row.preferences = preferences
        row.apply("Port", in: environment)
        if row.targetControl.currentEditor() == nil { row.showPort() }
      })
  }

  static func picker(
    _ title: String.LocalizationValue, choices: [String], selection: NativeValue<String>,
    enabled: Bool = true
  ) -> NativeSettingsContent {
    NativeSettingsContent.row(
      reuseID: String(localized: title),
      make: {
        let control = NativeChoicePicker()
        let row = LocalPreferenceRow(editor: control, target: control)
        row.picker = control
        return row
      },
      update: { (row: LocalPreferenceRow, environment) in
        if row.picker?.items.map(\.title) != choices {
          row.picker?.items = choices.map { NativeMenuItem(title: $0) }
        }
        row.picker?.selectedID = selection.wrappedValue
        row.picker?.onSelect = { selection.wrappedValue = $0 }
        row.apply(title, enabled: enabled, in: environment)
      })
  }

  private init(
    editor: NativeView, target: NSControl, fixedWidth: CGFloat? = nil, anchor: String? = nil
  ) {
    targetControl = target
    super.init(frame: .zero)
    label.configureAccessibility(isElement: false)
    stack.append(label, share: 1)
    stack.append(editor, fixed: fixedWidth)
    addSubview(stack)
    if let anchor {
      targetControl.identify(anchor)
      search = AppKitSettingsRow(anchor, row: self, control: targetControl)
    }
    attachmentDidChange = { [weak self] attached in
      if attached { self?.search?.revealIfMounted() }
    }
  }

  private func apply(
    _ title: String.LocalizationValue, enabled: Bool = true, in environment: NativeViewContext
  ) {
    locale = environment.locale
    stack.applyLayoutDirection(environment.isRightToLeft ? .rightToLeft : .leftToRight)
    label.value = String(localized: title, locale: locale)
    label.align(environment.isRightToLeft ? .right : .left)
    targetControl.configureAccessibility(label: label.value)
    targetControl.isEnabled = environment.isEnabled && enabled
    setSurface(background: search?.update(in: environment), cornerRadius: 5)
    invalidateMeasurement()
  }

  private var format: IntegerFormatStyle<Int> { .number.grouping(.never).locale(locale) }

  private func showPort() {
    if let current = preferences?.port { portField?.value = current.formatted(format) }
  }

  private func commitPort() {
    // Removing the field for Automatic can end an edit after the port was cleared.
    guard let preferences, let previous = preferences.port, let portField else { return }
    if let next = try? Int(portField.value, format: format, lenient: false),
      (1...65_535).contains(next), next != previous
    {
      preferences.port = next
    }
    showPort()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }

  override func mouseUp(with event: NSEvent) {
    if targetControl.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) {
      targetControl.performClick(nil)
    }
  }
}

final class LocalServerNotice: NativeLayoutView {
  private let stack = NativeStack(.horizontal, spacing: 8, alignment: .start)
  private let icon = NativeIcon(symbol: "lock.shield", pointSize: 16)
  private let label = NativeLabel()

  static func content(_ text: String, locked: Bool = false) -> NativeSettingsContent {
    NativeSettingsContent.row(
      make: { LocalServerNotice() },
      update: { row, environment in
        let rtl = environment.isRightToLeft
        row.stack.applyLayoutDirection(rtl ? .rightToLeft : .leftToRight)
        row.label.align(rtl ? .right : .left)
        row.label.value = text
        row.label.isSecondary = !locked
        row.label.font = .preferredFont(forTextStyle: locked ? .body : .callout)
        row.icon.isHidden = !locked
        row.invalidateMeasurement()
      })
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    stack.append(icon, fixed: 16)
    stack.append(label, share: 1)
    addSubview(stack)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = stack.preferredSize(in: limit)
    return CGSize(width: limit.width ?? size.width, height: max(16, size.height))
  }
}

final class LocalSettingsActions: NativeLayoutView {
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
      self.title = title
      self.help = help
      self.enabled = enabled
      self.trailing = trailing
      self.perform = perform
    }
  }

  private var buttons: [NativeButton] = []
  private var trailing = false
  private var rtl = false

  static func content(_ actions: [Action]) -> NativeSettingsContent {
    NativeSettingsContent.row(
      reuseID: actions.first.map { String(localized: $0.title) },
      make: { LocalSettingsActions() },
      update: { $0.apply(actions, in: $1) })
  }

  private func apply(_ actions: [Action], in environment: NativeViewContext) {
    rtl = environment.isRightToLeft
    trailing = actions.last?.trailing == true
    while buttons.count > actions.count { buttons.removeLast().removeFromSuperview() }
    for (index, action) in actions.enumerated() {
      if buttons.count == index {
        let button = NativeButton("")
        addSubview(button)
        buttons.append(button)
      }
      let button = buttons[index]
      button.setTitle(String(localized: action.title, locale: environment.locale))
      button.configureAccessibility(
        help: action.help.map { String(localized: $0, locale: environment.locale) })
      button.isEnabled = environment.isEnabled && action.enabled
      button.onPress = action.perform
    }
    invalidateMeasurement()
  }

  private func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    for button in buttons {
      let size = button.fittingSize
      if leading > 0 && leading + size.width > width {
        top = bottom + 6
        leading = 0
      }
      if trailing && button === buttons.last { leading = max(0, width - size.width) }
      if place {
        button.place(
          x: rtl ? width - leading - size.width : leading, y: top,
          width: size.width, height: size.height)
      }
      leading += size.width + 8
      bottom = top + size.height
    }
    return bottom
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return CGSize(width: width, height: height(at: width))
  }

  override func arrange(in rect: CGRect) { _ = height(at: rect.width, place: true) }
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
    self.preferences = preferences
    self.notifications = notifications
    self.isAvailable = isAvailable
  }

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    var current = preferences.soundName
    sounds.bind { [preferences] in
      preferences.soundName
    } update: { [weak self] name in
      guard current != name else { return }
      current = name
      self?.preview()
    }
    loadSounds()
    Task { [weak self] in await self?.refreshAuthorization() }
    return MacGeneralSettingsForm(in: context) { [self] context in sections(context.locale) }
  }

  private func sections(_ locale: Locale) -> [DesktopSettingsSection] {
    let fields = NativeValue<DesktopPreferences>.constant(preferences)
    var permissionRows: [NativeSettingsContent] = [
      SettingsValueRow.content(
        String(localized: "Permission", locale: locale), value: permissionLabel)
    ]
    if let action = permissionAction {
      permissionRows.append(LocalSettingsActions.content([action]))
    }
    var soundRows: [NativeSettingsContent] = [
      LocalPreferenceRow.toggle(
        "Play sound", fields.soundEnabled, anchor: "settings.notifications.play-sound"),
      LocalPreferenceRow.picker(
        "Sound", choices: soundNames, selection: fields.soundName,
        enabled: preferences.soundEnabled && !soundNames.isEmpty),
    ]
    if let errorMessage { soundRows.append(SettingsValueRow.content(errorMessage, error: true)) }
    return [
      DesktopSettingsSection(rows: permissionRows),
      DesktopSettingsSection(
        "Notify when",
        footer: "The conversation you are viewing in the frontmost window never notifies.",
        rows: [
          LocalPreferenceRow.toggle("A turn finishes", fields.notifyTurnEnded),
          LocalPreferenceRow.toggle("An agent asks for input", fields.notifyElicitations),
          LocalPreferenceRow.toggle("A runner goes offline", fields.notifyRunnerOffline),
        ]),
      DesktopSettingsSection("Sound", rows: soundRows),
    ]
  }

  private var permissionAction: LocalSettingsActions.Action? {
    switch notifications.authorization {
    case .notDetermined, .unknown:
      .init("Allow Notifications\u{2026}", enabled: isAvailable) { [weak self] in
        Task { await self?.requestAuthorization() }
      }
    case .denied, .provisional:
      .init("Open Notification Settings\u{2026}") { [weak self] in
        self?.openSystemNotificationSettings()
      }
    case .authorized:
      nil
    }
  }

  private var permissionLabel: String {
    guard isAvailable else { return "Unavailable outside the app" }
    return switch notifications.authorization {
    case .unknown: "Checking\u{2026}"
    case .notDetermined: "Not requested"
    case .denied: "Off in System Settings"
    case .authorized: "Allowed"
    case .provisional: "Delivered quietly"
    }
  }

  private func loadSounds() {
    do {
      soundNames = try listSounds()
      if !soundNames.contains(preferences.soundName), let first = soundNames.first {
        preferences.soundName =
          soundNames.contains(SystemSounds.defaultName) ? SystemSounds.defaultName : first
      }
    } catch {
      soundNames = []
      errorMessage = "Could not list system sounds: \(error.localizedDescription)"
    }
  }

  private func preview() {
    do { try SystemSounds.play(preferences.soundName) } catch {
      errorMessage = "Could not play \(preferences.soundName)."
    }
  }

  private func runAuthorization(
    _ description: String, _ operation: () async throws -> Void
  ) async {
    do { try await operation() } catch {
      errorMessage = "Could not \(description) notification permission: \(error)"
    }
  }

  private func refreshAuthorization() async {
    guard isAvailable else { return }
    await runAuthorization("read") { try await notifications.refreshAuthorization() }
  }

  private func requestAuthorization() async {
    await runAuthorization("request") { try await notifications.requestAuthorization() }
  }

  private func openSystemNotificationSettings() {
    let url = DesktopNotificationCenter.systemSettingsURL(
      bundleIdentifier: Bundle.main.bundleIdentifier)
    guard let url, NSWorkspace.shared.open(url) else {
      errorMessage = "Open System Settings > Notifications to change this."
      return
    }
  }
}
