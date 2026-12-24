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
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalPreferenceRow.toggle("Start the server when Omnigent opens", fields.startOnLaunch))
    rows.append(
      LocalPreferenceRow.toggle(
        "Restart the server or host after a crash", fields.restartOnCrash))
    rows.append(LocalPreferenceRow.toggle("Choose port automatically", automaticPort))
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
    let rows = [
      LocalPreferenceRow.toggle(
        "Show Omnigent in the menu bar", fields.showsMenuBarExtra,
        anchor: "settings.local-server.menu-bar")
    ]
    return DesktopSettingsSection("Menu Bar", rows: rows)
  }

  private var logsSection: DesktopSettingsSection {
    var rows: [NativeSettingsContent] = []
    rows.append(
      LocalSettingsActions.content([
        .init("Show Server Logs") { [showLogs] in showLogs() },
        .init("Open Log Folder") { [self] in message = LocalServerActions.revealLogFolder(manager)
        },
      ]))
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

/// The menu bar's service controls, bound to Settings' local-only host actions.
struct LocalServiceSettings {
  let title: String.LocalizationValue
  let tone: LocalServiceTone
  let summary: String
  let startTitle: String.LocalizationValue
  let canStart: Bool
  let canStop: Bool
  let start: () -> Void
  let stop: () -> Void

  var content: NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title), makeView: { ServiceRow(title: title) },
      update: { row, environment in
        row.apply(
          tone: tone, summary: summary, startTitle: startTitle, canStart: canStart, canStop: canStop
        )
        row.button.isEnabled = environment.isEnabled && (canStart || canStop)
        row.button.invoke = canStop ? stop : start
        row.button.setAccessibilityHelp(String(localized: title, locale: environment.locale))
      },
      height: { row, width in row.height(at: width) }
    )
  }
}

/// The editable port and on/off preferences keep their field editor as status rows change.
final class LocalPreferenceRow: NSView, NSTextFieldDelegate {
  private let label = NSTextField(wrappingLabelWithString: "")
  private let control: NSControl
  private var toggle: NativeValue<Bool>?
  private var preferences: LocalServerPreferences?
  private var search: AppKitSettingsRow?
  private var highlight: NSColor?
  private var rtl = false
  private var locale = Locale.current
  override var isFlipped: Bool { true }

  static func toggle(
    _ title: String.LocalizationValue, _ value: NativeValue<Bool>, anchor: String? = nil
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: String(localized: title),
      makeView: { LocalPreferenceRow(NSSwitch(), anchor: anchor) },
      update: { row, environment in
        row.toggle = value
        row.apply(title, in: environment)
        if let button = row.control as? NSSwitch, (button.state == .on) != value.wrappedValue {
          button.state = value.wrappedValue ? .on : .off
        }
      },
      height: { row, width in row.height(at: width) }
    )
  }

  static func port(_ preferences: LocalServerPreferences) -> NativeSettingsContent {
    NativeSettingsContent(
      reuseID: "port", makeView: { LocalPreferenceRow(NSTextField(), anchor: nil) },
      update: { row, environment in
        row.preferences = preferences
        row.apply("Port", in: environment)
        if row.control.currentEditor() == nil { row.showPort() }
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private init(_ control: NSControl, anchor: String?) {
    self.control = control
    super.init(frame: .zero)
    addSubview(label)
    addSubview(control)
    label.setAccessibilityElement(false)
    if let field = control as? NSTextField {
      field.delegate = self
    } else {
      control.target = self
      control.action = #selector(changed)
    }
    if let anchor {
      control.setAccessibilityIdentifier(anchor)
      search = AppKitSettingsRow(anchor, row: self, control: control)
    }
  }

  required init?(coder: NSCoder) { nil }

  private func apply(_ title: String.LocalizationValue, in environment: NativeViewContext) {
    locale = environment.locale
    rtl = environment.isRightToLeft
    label.stringValue = String(localized: title, locale: locale)
    label.font = .preferredFont(forTextStyle: .body)
    label.alignment = rtl ? .right : .left
    control.setAccessibilityLabel(label.stringValue)
    control.isEnabled = environment.isEnabled
    highlight = search?.update(in: environment)
    needsDisplay = true
    needsLayout = true
  }

  @objc private func changed(_ sender: NSSwitch) {
    toggle?.wrappedValue = sender.state == .on
  }

  private var format: IntegerFormatStyle<Int> { .number.grouping(.never).locale(locale) }

  private func showPort() {
    if let current = preferences?.port { control.stringValue = current.formatted(format) }
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    // Removing the field for Automatic can end an edit after the port was cleared.
    guard let preferences, let previous = preferences.port else { return }
    if let next = try? Int(control.stringValue, format: format, lenient: false),
      (1...65_535).contains(next), next != previous
    {
      preferences.port = next
    }
    showPort()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    search?.revealIfMounted()
  }

  private var controlWidth: CGFloat {
    control is NSTextField ? 90 : control.intrinsicContentSize.width
  }

  private func labelWidth(_ width: CGFloat) -> CGFloat {
    max(1, width - controlWidth - 12)
  }

  func height(at width: CGFloat) -> CGFloat {
    let rect = CGRect(x: 0, y: 0, width: labelWidth(width), height: .greatestFiniteMagnitude)
    return max(
      control.intrinsicContentSize.height, label.cell?.cellSize(forBounds: rect).height ?? 0)
  }

  override func layout() {
    super.layout()
    let width = labelWidth(bounds.width)
    label.frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    let height = control.intrinsicContentSize.height
    control.frame = CGRect(
      x: rtl ? 0 : bounds.width - controlWidth, y: floor(bounds.midY - height / 2),
      width: controlWidth, height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    if let highlight {
      highlight.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
  }

  override func mouseUp(with event: NSEvent) {
    if control.isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) {
      control.performClick(nil)
    }
  }
}

final class LocalServerNotice: NSView {
  private let label = NSTextField(wrappingLabelWithString: "")
  private let icon = NSImageView()
  private var rtl = false
  override var isFlipped: Bool { true }

  static func content(_ text: String, locked: Bool = false) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { LocalServerNotice() },
      update: { row, environment in
        row.rtl = environment.isRightToLeft
        row.label.alignment = row.rtl ? .right : .left
        row.label.stringValue = text
        row.label.textColor = locked ? .labelColor : .secondaryLabelColor
        row.label.font =
          .preferredFont(forTextStyle: locked ? .body : .callout)
        row.icon.isHidden = !locked
        row.needsLayout = true
      }, height: { row, width in row.height(at: width) }
    )
  }

  private init() {
    super.init(frame: .zero)
    icon.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil)
    icon.setAccessibilityElement(false)
    addSubview(icon)
    addSubview(label)
  }
  required init?(coder: NSCoder) { nil }

  private var inset: CGFloat { icon.isHidden ? 0 : 24 }

  private func height(at width: CGFloat) -> CGFloat {
    let rect = CGRect(x: 0, y: 0, width: max(1, width - inset), height: .greatestFiniteMagnitude)
    return max(16, label.cell?.cellSize(forBounds: rect).height ?? 0)
  }

  override func layout() {
    super.layout()
    icon.frame = CGRect(x: rtl ? bounds.width - 16 : 0, y: 0, width: 16, height: 16)
    label.frame = CGRect(
      x: rtl ? 0 : inset, y: 0, width: max(1, bounds.width - inset), height: bounds.height)
  }
}

/// Action groups wrap at narrow widths, keeping Refresh at the trailing edge.
final class LocalSettingsActions: NSView {
  struct Action {
    let title: String.LocalizationValue
    let help: String.LocalizationValue?
    let enabled: Bool
    let trailing: Bool
    let perform: () -> Void

    init(
      _ title: String.LocalizationValue, help: String.LocalizationValue? = nil,
      enabled: Bool = true, trailing: Bool = false, perform: @escaping () -> Void
    ) {
      self.title = title
      self.help = help
      self.enabled = enabled
      self.trailing = trailing
      self.perform = perform
    }
  }

  private var buttons: [PanelButton] = []
  private var trailing = false
  private var rtl = false
  override var isFlipped: Bool { true }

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
        let button = PanelButton()
        button.target = button
        button.action = #selector(PanelButton.pressed)
        addSubview(button)
        buttons.append(button)
      }
      let button = buttons[index]
      button.title = String(localized: action.title, locale: environment.locale)
      button.setAccessibilityHelp(
        action.help.map { String(localized: $0, locale: environment.locale) })
      button.isEnabled = environment.isEnabled && action.enabled
      button.invoke = action.perform
    }
    needsLayout = true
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
        button.frame = CGRect(
          origin: CGPoint(x: rtl ? width - leading - size.width : leading, y: top), size: size)
      }
      leading += size.width + 8
      bottom = top + size.height
    }
    return bottom
  }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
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

  final class Form: NSScrollView {
    var owner: NotificationSettingsTab?
    private let observation = NativeObservation()

    func update(in context: NativeViewContext) {
      observation.observe { [weak self] in
        guard let self, let owner else { return }
        apply(owner.model, in: context)
      }
    }

    private let permission = NSTextField(labelWithString: "")
    private let authorization = NSButton(title: "", target: nil, action: nil)
    private let actionRow = NSStackView()
    private let turnEnded = NSSwitch()
    private let asksForInput = NSSwitch()
    private let runnerOffline = NSSwitch()
    private let playSound = NSSwitch()
    private let sounds = NSPopUpButton(frame: .zero, pullsDown: false)
    private let error = NSTextField(wrappingLabelWithString: "")
    private let soundRow: BackgroundStack
    private lazy var reveal = AppKitSettingsRow(Self.soundID, row: soundRow, control: playSound)
    private var model: NotificationSettingsForm?
    static let soundID = "settings.notifications.play-sound"

    init() {
      soundRow = Self.row("Play sound", control: playSound)
      super.init(frame: .zero)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      let column = Column()
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = 8
      column.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 20, right: 20)
      column.translatesAutoresizingMaskIntoConstraints = false

      configureControls()
      let permissionGroup = Self.group([Self.row("Permission", control: permission), actionRow])
      let notificationGroup = Self.group([
        Self.row("A turn finishes", control: turnEnded),
        Self.row("An agent asks for input", control: asksForInput),
        Self.row("A runner goes offline", control: runnerOffline),
      ])
      let soundGroup = Self.group([soundRow, Self.row("Sound", control: sounds)])
      let footer = NSTextField(
        wrappingLabelWithString:
          "The conversation you are viewing in the frontmost window never notifies.")
      footer.font = .preferredFont(forTextStyle: .caption1)
      footer.textColor = .secondaryLabelColor
      error.font = .preferredFont(forTextStyle: .callout)
      error.textColor = .systemRed
      for view in [
        permissionGroup, Self.heading("Notify when"), notificationGroup, footer,
        Self.heading("Sound"), soundGroup, error,
      ] {
        column.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -40).isActive = true
      }
      column.setCustomSpacing(16, after: permissionGroup)
      column.setCustomSpacing(16, after: footer)
      documentView = column
      NSLayoutConstraint.activate([
        column.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        column.topAnchor.constraint(equalTo: contentView.topAnchor),
        column.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      ])
    }

    private func configureControls() {
      authorization.bezelStyle = .rounded
      authorization.target = self
      authorization.action = #selector(performPermissionAction)
      actionRow.addArrangedSubview(authorization)
      actionRow.alignment = .centerY
      actionRow.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
      playSound.setAccessibilityIdentifier(Self.soundID)
      for toggle in [turnEnded, asksForInput, runnerOffline, playSound] {
        toggle.target = self
        toggle.action = #selector(toggleChanged)
      }
      sounds.target = self
      sounds.action = #selector(soundChanged)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal.revealIfMounted()
    }

    func apply(_ model: NotificationSettingsForm, in environment: NativeViewContext) {
      self.model = model
      if permission.stringValue != model.permission { permission.stringValue = model.permission }
      if let action = model.permissionAction {
        if authorization.title != action.title { authorization.title = action.title }
        authorization.isEnabled = environment.isEnabled && action.enabled
      }
      actionRow.isHidden = model.permissionAction == nil
      for (toggle, value) in [
        (turnEnded, model.turnEnded), (asksForInput, model.asksForInput),
        (runnerOffline, model.runnerOffline), (playSound, model.playSound),
      ] {
        if (toggle.state == .on) != value { toggle.state = value ? .on : .off }
        toggle.isEnabled = environment.isEnabled
      }
      if sounds.itemTitles != model.choices {
        sounds.removeAllItems()
        sounds.addItems(withTitles: model.choices)
      }
      if sounds.titleOfSelectedItem != model.sound { sounds.selectItem(withTitle: model.sound) }
      sounds.isEnabled = environment.isEnabled && model.playSound && !model.choices.isEmpty
      if error.stringValue != model.error ?? "" { error.stringValue = model.error ?? "" }
      error.isHidden = model.error == nil
      soundRow.fill = reveal.update(in: environment)
    }

    @objc private func toggleChanged(_ sender: NSSwitch) {
      guard let model else { return }
      let enabled = sender.state == .on
      switch sender {
      case turnEnded: model.turnEnded = enabled
      case asksForInput: model.asksForInput = enabled
      case runnerOffline: model.runnerOffline = enabled
      case playSound:
        model.playSound = enabled
        sounds.isEnabled = sender.isEnabled && enabled && !model.choices.isEmpty
      default: break
      }
    }

    @objc private func soundChanged() {
      if let title = sounds.titleOfSelectedItem { model?.sound = title }
    }

    @objc private func performPermissionAction() { model?.permissionAction?.perform() }

    private static func heading(_ title: String) -> NSTextField {
      let label = NSTextField(labelWithString: title)
      label.font = .preferredFont(forTextStyle: .headline)
      label.setAccessibilityRole(.init(rawValue: "AXHeading"))
      return label
    }

    private static func row(_ title: String, control: NSView) -> BackgroundStack {
      let label = NSTextField(wrappingLabelWithString: title)
      control.setAccessibilityLabel(title)
      control.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let row = BackgroundStack(views: [label, control])
      row.alignment = .centerY
      row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 33).isActive = true
      return row
    }

    private static func group(_ rows: [NSStackView]) -> NSView {
      let group = BackgroundStack()
      group.orientation = .vertical
      group.alignment = .leading
      group.spacing = 0
      group.fill = .controlBackgroundColor
      for row in rows {
        group.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
      }
      return group
    }
  }

  private final class BackgroundStack: NSStackView {
    var fill: NSColor? {
      didSet { if oldValue != fill { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
      }
      super.draw(dirtyRect)
    }
  }

  private final class Column: NSStackView {
    override var isFlipped: Bool { true }
  }
}
