public import AppKit
import Observation
public import OmnigentPlatform
import UniformTypeIdentifiers

/// Local Server preferences for apps that build their own Settings window.
public struct LocalServerSettingsView {
  private let desktop: DesktopController

  /// Creates the view with this desktop's services.
  public init(desktop: DesktopController) {
    self.desktop = desktop
  }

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
          DesktopSettingsSection(rows: [LocalServerNotice.content(reason.explanation, locked: true)]
          ),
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
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalServiceSettings(
        title: "Server", tone: manager.server.tone, summary: manager.server.summary,
        startTitle: "Start", canStart: manager.server.canStart, canStop: manager.server.canStop,
        start: { [manager] in LocalServerActions.startServer(manager) },
        stop: { [manager] in LocalServerActions.stopServer(manager) }
      ).content)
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
      LocalServiceSettings(
        title: "Host", tone: manager.host.tone, summary: manager.host.summary,
        startTitle: "Start…", canStart: manager.host.canStart, canStop: manager.host.canStop,
        start: { [manager] in LocalServerActions.startHost(manager, fallback: nil) },
        stop: { [manager] in LocalServerActions.stopHost(manager) }
      ).content)
    return DesktopSettingsSection(
      "This Mac",
      footer:
        "Hosting lets a server run agents on this Mac. This Mac's own server hosts without asking; any other server asks first.",
      rows: rows)
  }

  private func cliSection(_ locale: Locale) -> DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      SettingsValueRow.content(
        String(localized: "Command", locale: locale), value: cliDescription,
        error: manager.cli.resolution == nil, selectable: true))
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
      LocalPreferenceRow.toggle(
        "Restart the server or host after a crash", fields.restartOnCrash),
      LocalPreferenceRow.toggle("Choose port automatically", automaticPort),
    ]
    if preferences.port != nil {
      rows.append(LocalPreferenceRow.port(preferences))
    }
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
        .init("Open Log Folder") { [self] in message = LocalServerActions.revealLogFolder(manager) },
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

  private func chooseCLI() {
    let panel = NSOpenPanel()
    panel.message = "Choose the omnigent command-line tool."
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.treatsFilePackagesAsDirectories = true
    panel.allowedContentTypes = [.unixExecutable, .item]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    preferences.cliPath = url.path
    Task { await manager.refreshCLI() }
  }

  private func chooseDataDirectory() {
    let panel = NSOpenPanel()
    panel.message = "Choose the directory for the server's database, artifacts and logs."
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    preferences.dataDirectory = url.path
  }
}

/// Local server/host status row shared with Settings.
struct LocalServiceSettings {
  let title: String.LocalizationValue
  let tone: LocalServiceTone
  let summary: String
  let startTitle: String.LocalizationValue
  let canStart: Bool
  let canStop: Bool
  let start: @MainActor () -> Void
  let stop: @MainActor () -> Void

  var content: NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title), makeView: { ServiceRow(title: title) },
      update: { row, environment in
        row.apply(
          tone: tone, summary: summary, startTitle: startTitle, canStart: canStart, canStop: canStop
        )
        row.button.isEnabled = environment.isEnabled && (canStart || canStop)
        row.button.onPress = canStop ? stop : start
        row.button.configureAccessibility(help: String(localized: title, locale: environment.locale))
      },
      height: { row, width in row.height(at: width) }
    )
  }
}

/// Editable port or toggle preference row preserving focus across updates.
final class LocalPreferenceRow: NativeLayoutView {
  private let label = NativeLabel("", font: .preferredFont(forTextStyle: .body))
  private let editorView: NativeView
  private let targetControl: NSControl
  private var toggle: NativeToggle?
  private var portField: NativeTextField?
  private var preferences: LocalServerPreferences?
  private var search: AppKitSettingsRow?
  private var rtl = false
  private var locale = Locale.current

  static func toggle(
    _ title: String.LocalizationValue, _ value: NativeValue<Bool>, anchor: String? = nil
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title),
      makeView: { LocalPreferenceRow(toggle: NativeToggle(id: anchor), anchor: anchor) },
      update: { row, environment in
        row.toggle?.onChange = { value.wrappedValue = $0 }
        row.apply(title, in: environment)
        row.toggle?.isOn = value.wrappedValue
      },
      height: { row, width in row.height(at: width) }
    )
  }

  static func port(_ preferences: LocalServerPreferences) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: "port",
      makeView: { LocalPreferenceRow(portField: NativeTextField()) },
      update: { row, environment in
        row.preferences = preferences
        row.apply("Port", in: environment)
        if row.targetControl.currentEditor() == nil { row.showPort() }
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private init(toggle: NativeToggle, anchor: String?) {
    self.toggle = toggle
    editorView = toggle
    targetControl = toggle
    super.init(frame: .zero)
    install(anchor: anchor)
  }

  private init(portField: NativeTextField) {
    self.portField = portField
    editorView = portField
    targetControl = portField.textField
    super.init(frame: .zero)
    portField.ended = { [weak self] in self?.commitPort() }
    install(anchor: nil)
  }

  private func install(anchor: String?) {
    label.configureAccessibility(isElement: false)
    addSubview(label)
    addSubview(editorView)
    if let anchor {
      targetControl.identify(anchor)
      search = AppKitSettingsRow(anchor, row: self, control: targetControl)
    }
    attachmentDidChange = { [weak self] attached in
      if attached { self?.search?.revealIfMounted() }
    }
  }

  private func apply(_ title: String.LocalizationValue, in environment: NativeViewContext) {
    locale = environment.locale
    rtl = environment.isRightToLeft
    label.value = String(localized: title, locale: locale)
    label.align(rtl ? .right : .left)
    targetControl.configureAccessibility(label: label.value)
    targetControl.isEnabled = environment.isEnabled
    setSurface(background: search?.update(in: environment), cornerRadius: 5)
    requestLayout()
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

  private var controlWidth: CGFloat {
    portField != nil ? 90 : editorView.contentSizeThatFits().width
  }

  private func labelWidth(_ width: CGFloat) -> CGFloat { max(1, width - controlWidth - 12) }

  func height(at width: CGFloat) -> CGFloat {
    max(editorView.contentSizeThatFits().height, label.height(for: labelWidth(width)))
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 400
    return CGSize(width: width, height: height(at: width))
  }

  override func arrange(in rect: CGRect) {
    let width = labelWidth(rect.width)
    label.place(x: rtl ? rect.width - width : 0, y: 0, width: width, height: rect.height)
    let height = editorView.contentSizeThatFits().height
    editorView.place(
      x: rtl ? 0 : rect.width - controlWidth, y: floor(rect.midY - height / 2),
      width: controlWidth, height: height)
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
    NativeSettingsContent(
      makeView: { LocalServerNotice() },
      update: { row, environment in
        let rtl = environment.isRightToLeft
        row.stack.userInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
        row.label.align(rtl ? .right : .left)
        row.label.value = text
        row.label.isSecondary = !locked
        row.label.font = .preferredFont(forTextStyle: locked ? .body : .callout)
        row.icon.isHidden = !locked
        row.invalidateMeasurement()
      },
      height: { row, width in max(16, row.contentSizeThatFits(width: width).height) }
    )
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

/// Action groups wrap at narrow widths, keeping Refresh at the trailing edge.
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
    NativeSettingsContent(
      reuseID: actions.first.map { String(localized: $0.title) },
      makeView: { LocalSettingsActions() },
      update: { row, environment in row.apply(actions, in: environment) },
      height: { row, width in row.height(at: width) }
    )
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

  override func arrange(in rect: CGRect) {
    _ = height(at: rect.width, place: true)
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
    self.preferences = preferences
    self.notifications = notifications
    self.isAvailable = isAvailable
  }

  func makeView(in context: NativeViewContext = .init()) -> NotificationSettingsForm.Form {
    let form = NotificationSettingsForm.Form()
    form.owner = self
    var current = preferences.soundName
    sounds.bind { [preferences] in
      preferences.soundName
    } update: { [weak self] name in
      guard current != name else { return }
      current = name
      self?.preview()
    }
    loadSounds()
    form.update(in: context)
    Task { [weak self] in await self?.refreshAuthorization() }
    return form
  }

  var model: NotificationSettingsForm {
    let fields = NativeValue<DesktopPreferences>.constant(preferences)
    return NotificationSettingsForm(
      permission: permissionLabel, permissionAction: permissionAction,
      turnEnded: fields.notifyTurnEnded, asksForInput: fields.notifyElicitations,
      runnerOffline: fields.notifyRunnerOffline, playSound: fields.soundEnabled,
      sound: fields.soundName, choices: soundNames, error: errorMessage)
  }

  private var permissionAction: NotificationSettingsForm.PermissionAction? {
    switch notifications.authorization {
    case .notDetermined, .unknown:
      .init(title: "Allow Notifications\u{2026}", enabled: isAvailable) {
        Task { await self.requestAuthorization() }
      }
    case .denied, .provisional:
      .init(
        title: "Open Notification Settings\u{2026}", enabled: true,
        perform: openSystemNotificationSettings)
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
    do {
      try SystemSounds.play(preferences.soundName)
    } catch {
      errorMessage = "Could not play \(preferences.soundName)."
    }
  }

  private func refreshAuthorization() async {
    guard isAvailable else { return }
    do {
      try await notifications.refreshAuthorization()
    } catch {
      errorMessage = "Could not read notification permission: \(error)"
    }
  }

  private func requestAuthorization() async {
    do {
      try await notifications.requestAuthorization()
    } catch {
      errorMessage = "Could not request notification permission: \(error)"
    }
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

struct NotificationSettingsForm {
  struct PermissionAction {
    let title: String
    let enabled: Bool
    let perform: () -> Void
  }

  let permission: String
  let permissionAction: PermissionAction?
  @NativeValue var turnEnded: Bool
  @NativeValue var asksForInput: Bool
  @NativeValue var runnerOffline: Bool
  @NativeValue var playSound: Bool
  @NativeValue var sound: String
  let choices: [String]
  let error: String?

  final class Form: NativeLayoutView {
    var owner: NotificationSettingsTab?
    private let observation = NativeObservation()
    private let column = NativeStack(
      .vertical, spacing: 8, insets: .init(top: 12, leading: 20, bottom: 20, trailing: 20))
    private let pane: NativeScrollPane
    private let permission = NativeLabel("", lines: 1)
    private let authorization = NativeButton("")
    private let actionRow = NativeStack(
      .horizontal, insets: .init(horizontal: 10, vertical: 4), alignment: .center)
    private let turnEnded = NativeToggle(label: "A turn finishes")
    private let asksForInput = NativeToggle(label: "An agent asks for input")
    private let runnerOffline = NativeToggle(label: "A runner goes offline")
    private let playSound = NativeToggle(label: "Play sound", id: soundID)
    private let sounds = NativeChoicePicker(label: "Sound")
    private let error = NativeLabel("", font: .preferredFont(forTextStyle: .callout))
    private let soundRow: NativeCardView
    private lazy var reveal = AppKitSettingsRow(Self.soundID, row: soundRow, control: playSound)
    private var model: NotificationSettingsForm?
    static let soundID = "settings.notifications.play-sound"

    override init(frame: CGRect) {
      soundRow = Self.cardRow("Play sound", control: playSound)
      pane = NativeScrollPane(content: column)
      super.init(frame: frame)
      actionRow.append(authorization)
      actionRow.appendSpace()
      authorization.onPress = { [weak self] in self?.model?.permissionAction?.perform() }
      turnEnded.onChange = { [weak self] in self?.model?.turnEnded = $0 }
      asksForInput.onChange = { [weak self] in self?.model?.asksForInput = $0 }
      runnerOffline.onChange = { [weak self] in self?.model?.runnerOffline = $0 }
      playSound.onChange = { [weak self] enabled in
        guard let self, let model else { return }
        model.playSound = enabled
        self.sounds.isEnabled = self.playSound.isEnabled && enabled && !model.choices.isEmpty
      }
      sounds.onSelect = { [weak self] in self?.model?.sound = $0 }

      let permissionGroup = Self.group([Self.row("Permission", control: permission), actionRow])
      let notificationGroup = Self.group([
        Self.row("A turn finishes", control: turnEnded),
        Self.row("An agent asks for input", control: asksForInput),
        Self.row("A runner goes offline", control: runnerOffline),
      ])
      let soundGroup = Self.group([soundRow, Self.row("Sound", control: sounds)])
      let footer = NativeLabel(
        "The conversation you are viewing in the frontmost window never notifies.",
        font: .preferredFont(forTextStyle: .caption1), secondary: true)
      error.textColor = .systemRed
      for view in [
        permissionGroup, Self.heading("Notify when"), notificationGroup, footer,
        Self.heading("Sound"), soundGroup, error,
      ] as [NativeView] {
        column.append(view)
      }
      addSubview(pane)
      attachmentDidChange = { [weak self] attached in
        if attached { self?.reveal.revealIfMounted() }
      }
    }

    func update(in context: NativeViewContext) {
      observation.observe { [weak self] in
        guard let self, let owner else { return }
        apply(owner.model, in: context)
      }
    }

    func apply(_ model: NotificationSettingsForm, in environment: NativeViewContext) {
      self.model = model
      permission.value = model.permission
      if let action = model.permissionAction {
        authorization.setTitle(action.title)
        authorization.isEnabled = environment.isEnabled && action.enabled
      }
      actionRow.isHidden = model.permissionAction == nil
      for (toggle, value) in [
        (turnEnded, model.turnEnded), (asksForInput, model.asksForInput),
        (runnerOffline, model.runnerOffline), (playSound, model.playSound),
      ] {
        toggle.isOn = value
        toggle.isEnabled = environment.isEnabled
      }
      if sounds.items.map(\.title) != model.choices {
        sounds.items = model.choices.map { NativeMenuItem(title: $0) }
      }
      sounds.selectedID = model.sound
      sounds.isEnabled = environment.isEnabled && model.playSound && !model.choices.isEmpty
      error.value = model.error ?? ""
      error.isHidden = model.error == nil
      soundRow.fillColor = reveal.update(in: environment) ?? .clear
      invalidateMeasurement()
    }

    private static func heading(_ title: String) -> NativeLabel {
      let label = NativeLabel(title, font: .preferredFont(forTextStyle: .headline), lines: 1)
      label.isHeading = true
      return label
    }

    private static func row(_ title: String, control: NativeView) -> NativeStack {
      let label = NativeLabel(title)
      control.configureAccessibility(label: title)
      let stack = NativeStack(
        .horizontal, spacing: 8, insets: .init(horizontal: 10, vertical: 6), alignment: .center)
      stack.append(label, share: 1)
      stack.append(control)
      return stack
    }

    private static func cardRow(_ title: String, control: NativeView) -> NativeCardView {
      let card = NativeCardView(
        cornerRadius: 8, borderWidth: 0, content: row(title, control: control))
      card.fillColor = .clear
      card.borderColor = .clear
      return card
    }

    private static func group(_ rows: [NativeView]) -> NativeCardView {
      let list = NativeStack(.vertical, views: rows)
      let card = NativeCardView(cornerRadius: 8, borderWidth: 0, content: list)
      card.fillColor = .surfaceFill
      card.borderColor = .clear
      return card
    }
  }
}
