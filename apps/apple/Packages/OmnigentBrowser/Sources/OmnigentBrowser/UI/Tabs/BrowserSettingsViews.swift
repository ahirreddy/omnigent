internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  public import UIKit
#endif

private enum BrowserSettingsMenus {
  static func engines(
    _ offered: [BrowserEngineKind], select: @escaping @MainActor (BrowserEngineKind) -> Void
  ) -> [NativeMenuItem] {
    offered.map { kind in
      NativeMenuItem(title: kind.displayName, identifier: kind.rawValue) { select(kind) }
    }
  }

  static func searchEngines(
    locale: Locale = .current, select: @escaping @MainActor (String) -> Void
  ) -> [NativeMenuItem] {
    BrowserSearchEngine.builtIn.map { engine in
      NativeMenuItem(title: engine.name, identifier: engine.id) { select(engine.id) }
    } + [
      NativeMenuItem(title: String(localized: "Custom", locale: locale), identifier: "custom") {
        select("custom")
      }
    ]
  }
}

#if os(macOS)
  final class MacBrowsingForm: NativeLayoutView {
    static let engineID = "settings.browser.searchEngine"
    private let profile = MacBrowserProfileRow()
    private let popup = NativeChoicePicker(id: engineID)
    private let bookmarksSwitch = NativeToggle(id: "settings.browser.bookmarksBar")
    private let agentsSwitch = NativeToggle(id: "settings.browser.agentDevTools")
    private let advancedSwitch = NativeToggle(id: "settings.browser.advancedAgentTools")
    private let templateField = NativeTextField(id: "settings.browser.searchTemplate")
    private let templateWarning = NativeLabel.browser("", secondary: true, lines: 0, style: .caption1)
    private let engine: BrowsingControlRow
    private let bookmarks: BrowsingControlRow
    private let agents: BrowsingControlRow
    private let advanced: BrowsingControlRow
    private let stack = NativeStack(.vertical, spacing: 10)
    private lazy var reveal = AppKitSettingsRow(Self.engineID, row: engine, control: popup)
    private var settings: BrowserSettings?
    private var labelsLocale: Locale?
    private var highlight: NSColor?

    init() {
      engine = BrowsingControlRow(control: popup)
      bookmarks = BrowsingControlRow(control: bookmarksSwitch)
      agents = BrowsingControlRow(control: agentsSwitch)
      advanced = BrowsingControlRow(control: advancedSwitch)
      super.init(frame: .zero)
      popup.cell?.setAccessibilityIdentifier(Self.engineID)
      templateField.textField.cell?.setAccessibilityIdentifier("settings.browser.searchTemplate")
      templateField.changed = { [weak self] in self?.settings?.customSearchTemplate = $0 }
      templateField.isHidden = true
      templateWarning.isHidden = true
      bookmarksSwitch.onChange = { [weak self] in self?.settings?.showsBookmarksBar = $0 }
      agentsSwitch.onChange = { [weak self] in self?.settings?.agentDevTools = $0 }
      advancedSwitch.onChange = { [weak self] in self?.settings?.advancedAgentTools = $0 }
      for child in [
        engine, templateField, templateWarning, NativeRule(), bookmarks, NativeRule(), agents,
        NativeRule(), advanced, NativeRule(), profile,
      ] as [NativeView] {
        stack.append(child)
      }
      addSubview(stack)
    }

    func configure(_ browser: BrowserEnvironment, context environment: NativeViewContext) {
      let settings = browser.settings
      profile.update(browser, context: environment)
      self.settings = settings
      let direction: NSUserInterfaceLayoutDirection =
        environment.isRightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction { userInterfaceLayoutDirection = direction }
      if labelsLocale != environment.locale { setLabels(locale: environment.locale) }
      let custom = settings.searchEngineID == "custom"
      let invalid = custom && !BrowserSearchEngine.isValidTemplate(settings.customSearchTemplate)
      templateField.isHidden = !custom
      templateWarning.isHidden = !invalid
      templateField.value = settings.customSearchTemplate
      templateField.isEnabled = environment.isEnabled
      if popup.selectedID != settings.searchEngineID { popup.selectedID = settings.searchEngineID }
      bookmarksSwitch.isOn = settings.showsBookmarksBar
      agentsSwitch.isOn = settings.agentDevTools
      advancedSwitch.isOn = settings.advancedAgentTools
      for control in [popup, bookmarksSwitch, agentsSwitch, advancedSwitch] as [NSControl] {
        control.isEnabled = environment.isEnabled
      }
      for row in [engine, bookmarks, agents, advanced] { row.place(rtl: environment.isRightToLeft) }
      let fill = reveal.update(in: environment)
      if fill != highlight {
        highlight = fill
        needsDisplay = true
      }
      invalidateMeasurement()
    }

    private func setLabels(locale: Locale) {
      labelsLocale = locale
      let title = String(localized: "Search engine", locale: locale)
      engine.label(title)
      popup.cell?.setAccessibilityLabel(title)
      popup.items = BrowserSettingsMenus.searchEngines(locale: locale) { [weak self] in
        self?.settings?.searchEngineID = $0
      }
      let prompt = String(localized: "Search URL with %s", locale: locale)
      templateField.placeholder = prompt
      templateField.textField.configureAccessibility(label: prompt)
      templateWarning.value = String(
        localized: BrowserSettingsSections.invalidTemplate, locale: locale)
      bookmarks.label(String(localized: "Show bookmarks bar", locale: locale))
      agents.label(
        String(localized: "Let agents use this browser", locale: locale),
        detail: String(localized: BrowserSettingsSections.agentDetail, locale: locale))
      advanced.label(String(localized: "Advanced browser tools for agents", locale: locale))
      let help = String(localized: BrowserSettingsSections.advancedHelp, locale: locale)
      advancedSwitch.setToolTip(help)
      advancedSwitch.configureAccessibility(help: help)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal.revealIfMounted()
    }

    func height(at width: CGFloat) -> CGFloat {
      stack.contentSizeThatFits(width: width).height
    }

    override func draw(_ dirtyRect: NSRect) {
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: engine.frame, xRadius: 5, yRadius: 5).fill()
      }
    }
  }

  class BrowsingControlRow: NativeLayoutView {
    let control: NSControl
    private let textLabel = NativeLabel("", lines: 0)
    private let row = NativeStack(.horizontal, spacing: 10, alignment: .center)

    init(control: NSControl) {
      self.control = control
      super.init(frame: .zero)
      textLabel.configureAccessibility(isElement: false)
      row.append(textLabel, share: 1)
      row.append(control)
      addSubview(row)
    }

    func label(
      _ title: String, detail: String = "", font: NSFont = .preferredFont(forTextStyle: .body)
    ) {
      let content = NSMutableAttributedString(
        string: title, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
      if !detail.isEmpty {
        content.append(
          NSAttributedString(
            string: "\n" + detail,
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .subheadline),
              .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        control.configureAccessibility(help: detail)
      }
      textLabel.attributedText = content
      control.configureAccessibility(label: title)
      invalidateMeasurement()
    }

    func setOn(_ value: Bool) {
      if let toggle = control as? NativeToggle {
        toggle.isOn = value
      } else if let toggle = control as? NSSwitch, (toggle.state == .on) != value {
        toggle.state = value ? .on : .off
      }
    }

    func place(rtl: Bool) {
      let direction: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction { userInterfaceLayoutDirection = direction }
      textLabel.align(rtl ? .right : .left)
      requestLayout()
    }

    func height(at width: CGFloat) -> CGFloat {
      let minimum: CGFloat = control is NSSwitch ? 17 : 24
      return max(minimum, row.contentSizeThatFits(width: width).height)
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? row.contentSizeThatFits().width
      return CGSize(width: width, height: height(at: width))
    }

    override func mouseUp(with event: NSEvent) {
      if control.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
        control.performClick(nil)
      }
    }
  }

  final class MacBrowserEngineControl: NativeLayoutView {
    private let popup = NativeChoicePicker(id: "settings.browserEngine")
    private let row: BrowsingControlRow
    private let warning = NativeLabel.browser("", lines: 0, style: .caption1)
    private let stack = NativeStack(.vertical, spacing: 8)
    private var choices: [BrowserEngineKind] = []
    private var preferences: BrowserPreferences?
    private var localizedLabel: String?
    private var fill: NSColor?
    private lazy var search = AppKitSettingsRow("settings.browserEngine", row: row, control: popup)

    init() {
      row = BrowsingControlRow(control: popup)
      super.init(frame: .zero)
      warning.textColor = .systemRed
      warning.isHidden = true
      stack.append(row)
      stack.append(warning)
      addSubview(stack)
    }

    func apply(
      _ preferences: BrowserPreferences, provider: any BrowserEngineProvider,
      in context: NativeViewContext
    ) {
      self.preferences = preferences
      let title = String(localized: "Browser engine", locale: context.locale)
      if title != localizedLabel {
        localizedLabel = title
        row.label(title)
      }
      let engines = provider.offeredEngines
      if choices != engines {
        choices = engines
        popup.items = BrowserSettingsMenus.engines(engines) { [weak self] in
          self?.preferences?.engine = $0
        }
      }
      popup.selectedID = preferences.engine.rawValue
      popup.isEnabled = context.isEnabled
      row.place(rtl: context.isRightToLeft)
      if case .unavailable(let error) = provider.availability(of: preferences.engine) {
        warning.value = error.localizedDescription
        warning.isHidden = false
      } else {
        warning.isHidden = true
      }
      let highlight = search.update(in: context)
      if highlight != fill {
        fill = highlight
        needsDisplay = true
      }
      invalidateMeasurement()
    }

    func height(at width: CGFloat) -> CGFloat {
      stack.contentSizeThatFits(width: width).height
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill {
        fill.setFill()
        NSBezierPath(roundedRect: row.frame, xRadius: 6, yRadius: 6).fill()
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      search.revealIfMounted()
    }
  }

  final class MacBrowserProfileRow: NativeLayoutView {
    private let label = NativeLabel.browser()
    private let chip = BrowserProfileChip(profile: nil)
    private let manage = NativeButton.bordered("Manage…", id: "settings.browser.profiles")
    private let row = NativeStack(.horizontal, spacing: 8, alignment: .center)

    init() {
      super.init(frame: .zero)
      row.append(label)
      row.appendSpace()
      row.append(chip)
      row.append(manage)
      addSubview(row)
    }

    func update(_ browser: BrowserEnvironment, context: NativeViewContext) {
      label.value = String(localized: "Profiles", locale: context.locale)
      chip.setProfile(browser.profiles.defaultProfile)
      manage.setTitle(String(localized: "Manage…", locale: context.locale))
      manage.isEnabled = context.isEnabled
      manage.onPress = { [weak self] in
        guard let self else { return }
        BrowserSheets.present(
          BrowserProfileManagerView(environment: browser), from: self, width: 520, height: 420)
      }
      userInterfaceLayoutDirection = context.isRightToLeft ? .rightToLeft : .leftToRight
      requestLayout()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? row.contentSizeThatFits().width, height: 28)
    }
  }
#endif

/// Cross-platform download folder and confirmation controls used in both settings and the popover.
final class DownloadSettingsControls: NativeLayoutView {
  private let folder = NativeLabel.browser(style: .callout)
  private let askLabel = NativeLabel.browser(
    "Ask where to save each download", lines: 0, style: .callout)
  private let ask = NativeToggle(id: "browser.downloads.ask")
  #if os(macOS)
    private let change = NativeButton.bordered("")
  #endif
  private let stack = NativeStack(.vertical, spacing: 6)
  private var settings: BrowserDownloadSettings?
  private var locale: Locale?

  init(inForm: Bool) {
    super.init(frame: .zero)
    ask.onChange = { [weak self] in self?.settings?.askBeforeDownload = $0 }
    let folderRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
    folderRow.append(folder, share: 1)
    #if os(macOS)
      change.font = .preferredFont(forTextStyle: .callout)
      change.onPress = { [weak self] in self?.chooseFolder() }
      folderRow.append(change)
    #endif
    let askRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
    askRow.append(askLabel, share: 1)
    askRow.append(ask)
    stack.append(folderRow)
    stack.append(askRow)
    addSubview(stack)
  }

  func show(_ settings: BrowserDownloadSettings, in context: NativeViewContext) {
    self.settings = settings
    if locale != context.locale {
      locale = context.locale
      let title = String(localized: "Ask where to save each download", locale: context.locale)
      askLabel.value = title
      ask.configureAccessibility(label: title)
      #if os(macOS)
        change.setTitle(String(localized: "Change…", locale: context.locale))
      #endif
    }
    let rtl = context.isRightToLeft
    #if os(macOS)
      userInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      change.isEnabled = context.isEnabled
    #endif
    folder.align(rtl ? .right : .left)
    askLabel.align(rtl ? .right : .left)
    folder.value = String(
      localized: "Save to \(settings.directory.lastPathComponent)", locale: context.locale)
    ask.isEnabled = context.isEnabled
    ask.isOn = settings.askBeforeDownload
    invalidateMeasurement()
  }

  #if os(macOS)
    private func chooseFolder() {
      guard let settings else { return }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.directoryURL = settings.directory
      if panel.runModal() == .OK, let url = panel.url { settings.directory = url }
    }
  #endif

  func height(at width: CGFloat) -> CGFloat {
    stack.contentSizeThatFits(width: width).height
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.contentSizeThatFits(width: limit.width, height: limit.height)
  }
}

#if os(iOS)
  /// Native iPhone and iPad settings for the engines and profiles available in this edition.
  public final class BrowserSettingsController: UITableViewController {
    private let browser: BrowserEnvironment
    private let observation = NativeObservation()
    private let engine = UITableViewCell()
    private let search = UITableViewCell()
    private let custom = UITableViewCell()
    private let bookmarks = UITableViewCell()
    private let agents = UITableViewCell()
    private let advanced = UITableViewCell()
    private let profiles = UITableViewCell()
    private let enginePicker = NativeChoicePicker(
      label: "Browser engine", id: "settings.browserEngine")
    private let searchPicker = NativeChoicePicker(
      label: "Search engine", id: "settings.browser.searchEngine")
    private let template = NativeTextField(
      "Search URL with %s", id: "settings.browser.searchTemplate", contentType: .URL)
    private var sections: [[UITableViewCell]] = []

    /// Edits a browser environment's persisted choices.
    public init(environment: BrowserEnvironment) {
      browser = environment
      super.init(style: .insetGrouped)
      title = "Browser"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Installs the switches once, so external changes keep text input and selection intact.
    public override func viewDidLoad() {
      super.viewDidLoad()
      tableView.keyboardDismissMode = .onDrag
      for (cell, picker) in [(engine, enginePicker), (search, searchPicker)] {
        cell.selectionStyle = .none
        cell.accessoryView = picker
      }
      setSwitch(
        bookmarks, title: "Show bookmarks bar", setting: \.showsBookmarksBar, id: "bookmarksBar")
      setSwitch(
        agents, title: "Let agents use this browser", setting: \.agentDevTools,
        id: "agentDevTools", detail: String(localized: BrowserSettingsSections.agentDetail))
      setSwitch(
        advanced, title: "Advanced browser tools for agents", setting: \.advancedAgentTools,
        id: "advancedAgentTools", detail: String(localized: BrowserSettingsSections.advancedHelp))
      template.frame.size = CGSize(width: 166, height: 38)
      template.changed = { [weak browser] in browser?.settings.customSearchTemplate = $0 }
      custom.accessoryView = template
      profiles.accessoryType = .disclosureIndicator
      observation.observe { [weak self] in self?.updateSettings() }
    }

    private func configure(
      _ cell: UITableViewCell, title: String, detail: String? = nil, isError: Bool = false,
      image: UIImage? = nil
    ) {
      var config = cell.defaultContentConfiguration()
      config.text = title
      config.secondaryText = detail
      if isError { config.secondaryTextProperties.color = .systemRed }
      config.image = image
      cell.contentConfiguration = config
    }

    private func updateSettings() {
      let preferences = browser.preferences
      let settings = browser.settings
      let unavailable: String? =
        if case .unavailable(let error) = browser.provider.availability(of: preferences.engine) {
          error.localizedDescription
        } else { nil }
      configure(engine, title: "Browser engine", detail: unavailable, isError: unavailable != nil)
      enginePicker.items = BrowserSettingsMenus.engines(browser.provider.offeredEngines) {
        preferences.engine = $0
      }
      enginePicker.selectedID = preferences.engine.rawValue
      enginePicker.sizeToFit()

      configure(search, title: "Search engine")
      searchPicker.items = BrowserSettingsMenus.searchEngines { settings.searchEngineID = $0 }
      searchPicker.selectedID = settings.searchEngineID
      searchPicker.sizeToFit()

      let editing = settings.searchEngineID == "custom"
      if editing {
        template.value = settings.customSearchTemplate
        let warning =
          BrowserSearchEngine.isValidTemplate(template.value)
          ? nil : String(localized: BrowserSettingsSections.invalidTemplate)
        configure(custom, title: "Search URL", detail: warning)
      }
      (bookmarks.accessoryView as? NativeToggle)?.isOn = settings.showsBookmarksBar
      (agents.accessoryView as? NativeToggle)?.isOn = settings.agentDevTools
      (advanced.accessoryView as? NativeToggle)?.isOn = settings.advancedAgentTools
      configure(
        profiles, title: "Manage Profiles…", detail: browser.profiles.defaultProfile.name,
        image: BrowserProfileAvatar.image(for: browser.profiles.defaultProfile, size: 24))
      let next = [
        [engine], [search] + (editing ? [custom] : []) + [bookmarks, agents, advanced, profiles],
      ]
      if sections != next {
        sections = next
        tableView.reloadData()
      } else {
        tableView.performBatchUpdates(nil)
      }
    }

    private func setSwitch(
      _ cell: UITableViewCell, title: String,
      setting: ReferenceWritableKeyPath<BrowserSettings, Bool>, id: String, detail: String? = nil
    ) {
      configure(cell, title: title, detail: detail)
      cell.selectionStyle = .none
      let toggle = NativeToggle(label: title, id: "settings.browser.\(id)") { [weak browser] in
        browser?.settings[keyPath: setting] = $0
      }
      toggle.configureAccessibility(help: detail)
      cell.accessoryView = toggle
    }

    public override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int)
      -> Int
    { sections[section].count }

    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    { sections[indexPath.section][indexPath.row] }

    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    { section == 0 ? "Browser" : "Browsing" }

    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    { section == 0 ? BrowserSettingsSections.engineFooter(preferences: browser.preferences) : nil }

    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: true)
      guard sections[indexPath.section][indexPath.row] === profiles else { return }
      BrowserSheets.present(
        BrowserProfileManagerView(environment: browser), from: view, width: 520, height: 420)
    }
  }
#endif
