internal import OmnigentPlatform

#if os(macOS)
  internal import AppKit
#else
  public import UIKit
#endif

#if os(macOS)
  final class MacBrowsingForm: NSView, NSTextFieldDelegate, NSMenuDelegate {
    static let engineID = "settings.browser.searchEngine"
    private let profile = MacBrowserProfileRow()
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private struct CustomTemplate {
      let field = NSTextField()
      let warning = NSTextField(wrappingLabelWithString: "")
    }
    private var customTemplate: CustomTemplate?
    private let engine: BrowsingControlRow
    private let bookmarks: BrowsingControlRow
    private let agents: BrowsingControlRow
    private let advanced: BrowsingControlRow
    private lazy var reveal = AppKitSettingsRow(
      Self.engineID, row: engine, control: popup)
    private var settings: BrowserSettings?
    private var labelsLocale: Locale?
    private var selectedEngine: String?
    private var highlight: NSColor?
    private var rightToLeft = false
    private var showsCustom = false
    private var showsWarning = false
    override var isFlipped: Bool { true }

    init() {
      engine = BrowsingControlRow(control: popup)
      bookmarks = BrowsingControlRow(control: NSSwitch())
      agents = BrowsingControlRow(control: NSSwitch())
      advanced = BrowsingControlRow(control: NSSwitch())
      super.init(frame: .zero)
      for row in [engine, bookmarks, agents, advanced, profile] as [NSView] { addSubview(row) }
      popup.setAccessibilityIdentifier(Self.engineID)
      popup.cell?.setAccessibilityIdentifier(Self.engineID)
      popup.menu?.delegate = self
      popup.target = self
      popup.action = #selector(changeEngine)
      for (row, action, identifier) in [
        (bookmarks, #selector(changeBookmarks), "bookmarksBar"),
        (agents, #selector(changeAgents), "agentDevTools"),
        (advanced, #selector(changeAdvanced), "advancedAgentTools"),
      ] {
        row.control.target = self
        row.control.action = action
        row.control.setAccessibilityIdentifier("settings.browser." + identifier)
      }
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ browser: BrowserEnvironment, context environment: NativeViewContext) {
      let settings = browser.settings
      profile.update(browser, context: environment)
      self.settings = settings
      let localeChanged = labelsLocale != environment.locale
      if localeChanged { setLabels(locale: environment.locale) }
      let custom = settings.searchEngineID == "custom"
      let invalid = custom && !BrowserSearchEngine.isValidTemplate(settings.customSearchTemplate)
      let rtl = environment.isRightToLeft
      if showsCustom != custom || showsWarning != invalid || rightToLeft != rtl || localeChanged {
        rightToLeft = rtl
        showsCustom = custom
        showsWarning = invalid
        if custom || customTemplate != nil {
          configureTemplate(isVisible: custom, invalid: invalid, locale: environment.locale)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
      }
      if selectedEngine != settings.searchEngineID || localeChanged {
        selectedEngine = settings.searchEngineID
        if let item = popup.itemArray.first(where: {
          $0.representedObject as? String == selectedEngine
        }),
          !localeChanged
        {
          popup.select(item)
        } else {
          popup.removeAllItems()
          addEngine(settings.searchEngineID, title: engineTitle(settings.searchEngineID))
        }
      }
      if let field = customTemplate?.field, field.stringValue != settings.customSearchTemplate {
        field.stringValue = settings.customSearchTemplate
      }
      customTemplate?.field.isEnabled = environment.isEnabled
      bookmarks.setOn(settings.showsBookmarksBar)
      agents.setOn(settings.agentDevTools)
      advanced.setOn(settings.advancedAgentTools)
      for control in [popup, bookmarks.control, agents.control, advanced.control] {
        control.isEnabled = environment.isEnabled
      }
      let fill = reveal.update(in: environment)
      if fill != highlight {
        highlight = fill
        needsDisplay = true
      }
    }

    private func setLabels(locale: Locale) {
      labelsLocale = locale
      let title = String(localized: "Search engine", locale: locale)
      engine.label(title)
      popup.cell?.setAccessibilityLabel(title)
      bookmarks.label(String(localized: "Show bookmarks bar", locale: locale))
      agents.label(
        String(localized: "Let agents use this browser", locale: locale),
        detail: String(localized: BrowserSettingsSections.agentDetail, locale: locale))
      advanced.label(String(localized: "Advanced browser tools for agents", locale: locale))
      advanced.control.toolTip = String(
        localized: BrowserSettingsSections.advancedHelp, locale: locale)
      advanced.control.setAccessibilityHelp(advanced.control.toolTip)
    }

    private func configureTemplate(isVisible: Bool, invalid: Bool, locale: Locale) {
      let custom = customTemplate ?? CustomTemplate()
      if customTemplate == nil {
        customTemplate = custom
        addSubview(custom.field)
        addSubview(custom.warning)
        custom.field.delegate = self
        custom.field.setAccessibilityIdentifier("settings.browser.searchTemplate")
        custom.field.cell?.setAccessibilityIdentifier("settings.browser.searchTemplate")
        custom.warning.font = .preferredFont(forTextStyle: .caption1)
        custom.warning.textColor = .secondaryLabelColor
      }
      let prompt = String(localized: "Search URL with %s", locale: locale)
      custom.field.placeholderString = prompt
      custom.field.setAccessibilityLabel(prompt)
      custom.field.cell?.setAccessibilityLabel(prompt)
      custom.warning.stringValue = String(
        localized: BrowserSettingsSections.invalidTemplate, locale: locale)
      custom.field.isHidden = !isVisible
      custom.warning.isHidden = !invalid
    }

    private func engineTitle(_ id: String) -> String {
      if id == "custom" { return String(localized: "Custom", locale: labelsLocale ?? .current) }
      return BrowserSearchEngine.builtIn.first { $0.id == id }?.name ?? ""
    }

    private func addEngine(_ id: String, title: String) {
      popup.addItem(withTitle: title)
      popup.lastItem?.representedObject = id
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard menu.numberOfItems <= 1 else { return }
      popup.removeAllItems()
      for engine in BrowserSearchEngine.builtIn { addEngine(engine.id, title: engine.name) }
      addEngine("custom", title: engineTitle("custom"))
      popup.select(menu.items.first { $0.representedObject as? String == selectedEngine })
    }

    @objc private func changeEngine() {
      if let id = popup.selectedItem?.representedObject as? String {
        settings?.searchEngineID = id
      }
    }
    @objc private func changeBookmarks(_ sender: NSSwitch) {
      settings?.showsBookmarksBar = sender.state == .on
    }
    @objc private func changeAgents(_ sender: NSSwitch) {
      settings?.agentDevTools = sender.state == .on
    }
    @objc private func changeAdvanced(_ sender: NSSwitch) {
      settings?.advancedAgentTools = sender.state == .on
    }
    func controlTextDidChange(_ notification: Notification) {
      if let field = customTemplate?.field { settings?.customSearchTemplate = field.stringValue }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal.revealIfMounted()
    }

    func height(at width: CGFloat, place: Bool = false) -> CGFloat {
      var offset: CGFloat = 0
      func positioned(_ view: NSView, height: CGFloat) {
        if place { view.frame = CGRect(x: 0, y: offset, width: width, height: height) }
        offset += height
      }
      for row in [engine, bookmarks, agents, advanced] {
        if row !== engine { offset += 20 }
        positioned(row, height: row.height(at: width))
        if place { row.place(rtl: rightToLeft) }
        if row === engine, showsCustom, let customTemplate {
          let template = customTemplate.field
          let warning = customTemplate.warning
          offset += 10
          positioned(template, height: template.intrinsicContentSize.height)
          if showsWarning {
            offset += 4
            positioned(
              warning,
              height: ceil(
                warning.cell?.cellSize(
                  forBounds: NSRect(
                    x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
                ).height ?? 0))
          }
        }
      }
      offset += 20
      positioned(profile, height: 28)
      return offset
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width, place: true)
    }

    override func draw(_ dirtyRect: NSRect) {
      if let highlight {
        highlight.setFill()
        NSBezierPath(roundedRect: engine.frame, xRadius: 5, yRadius: 5).fill()
      }
      NSColor.separatorColor.withAlphaComponent(0.35).setFill()
      for row in [bookmarks, agents, advanced, profile] as [NSView] {
        NSRect(x: 0, y: row.frame.minY - 10, width: bounds.width, height: 1).fill()
      }
    }
  }

  class BrowsingControlRow: NSView {
    let control: NSControl
    private var text = NSAttributedString()
    private var measured: (width: CGFloat, size: CGSize)?
    private var rightToLeft = false
    override var isFlipped: Bool { true }

    init(control: NSControl) {
      self.control = control
      super.init(frame: .zero)
      addSubview(control)
    }
    required init?(coder: NSCoder) { nil }

    func label(
      _ title: String, detail: String = "", font: NSFont = .preferredFont(forTextStyle: .body)
    ) {
      let content = NSMutableAttributedString(
        string: title,
        attributes: [
          .font: font, .foregroundColor: NSColor.labelColor,
        ])
      if !detail.isEmpty {
        content.append(
          NSAttributedString(
            string: "\n" + detail,
            attributes: [
              .font: NSFont.preferredFont(forTextStyle: .subheadline),
              .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        control.setAccessibilityHelp(detail)
      }
      text = content
      measured = nil
      needsDisplay = true
      control.setAccessibilityLabel(title)
    }

    func setOn(_ value: Bool) {
      if let toggle = control as? NSSwitch, (toggle.state == .on) != value {
        toggle.state = value ? .on : .off
      }
    }

    private var accessoryWidth: CGFloat {
      control.intrinsicContentSize.width
    }

    private func textSize(_ width: CGFloat) -> CGSize {
      if let measured, measured.width == width { return measured.size }
      let size = text.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
      ).integral.size
      measured = (width, size)
      return size
    }

    private func availableWidth(_ width: CGFloat) -> CGFloat {
      max(1, width - min(width / 2, accessoryWidth) - 10)
    }

    func height(at width: CGFloat) -> CGFloat {
      let height = textSize(availableWidth(width)).height
      let minimum: CGFloat = control is NSSwitch ? 17 : 24
      return max(minimum, height)
    }

    func place(rtl: Bool) {
      if rightToLeft != rtl {
        rightToLeft = rtl
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = rtl ? .right : .left
        let aligned = NSMutableAttributedString(attributedString: text)
        aligned.addAttribute(
          .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: aligned.length))
        text = aligned
      }
      let width = min(bounds.width / 2, accessoryWidth)
      let height = control.intrinsicContentSize.height
      let frame = NSRect(
        x: rtl ? 0 : bounds.width - width, y: floor((bounds.height - height) / 2),
        width: width, height: height)
      if control.frame != frame { control.frame = frame }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let space = availableWidth(bounds.width)
      let size = textSize(space)
      let origin = rightToLeft ? bounds.width - min(space, size.width) : 0
      text.draw(
        with: NSRect(
          x: origin, y: floor((bounds.height - size.height) / 2),
          width: min(space, size.width), height: size.height),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    override func mouseUp(with event: NSEvent) {
      if control.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
        control.performClick(nil)
      }
    }
  }

  final class MacBrowserEngineControl: NSView {
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let row: BrowsingControlRow
    private let warning = BrowserLabel.browserLabel("", lines: 0)
    private var choices: [BrowserEngineKind] = []
    private var preferences: BrowserPreferences?
    private var localizedLabel: String?
    private var fill: NSColor?
    private var rtl = false
    private lazy var search = AppKitSettingsRow("settings.browserEngine", row: row, control: popup)
    override var isFlipped: Bool { true }

    init() {
      row = BrowsingControlRow(control: popup)
      super.init(frame: .zero)
      popup.target = self
      popup.action = #selector(changed)
      popup.browserID("settings.browserEngine")
      warning.textColor = .systemRed
      warning.font = .preferredFont(forTextStyle: .caption1)
      addSubview(row)
      addSubview(warning)
    }

    required init?(coder: NSCoder) { nil }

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
        popup.removeAllItems()
        popup.addItems(withTitles: choices.map(\.displayName))
      }
      let index = choices.firstIndex(of: preferences.engine) ?? -1
      if popup.indexOfSelectedItem != index { popup.selectItem(at: index) }
      popup.isEnabled = context.isEnabled
      rtl = context.isRightToLeft
      if case .unavailable(let error) = provider.availability(of: preferences.engine) {
        warning.stringValue = error.localizedDescription
        warning.isHidden = false
      } else {
        warning.isHidden = true
      }
      needsLayout = true
      let highlight = search.update(in: context)
      if highlight != fill {
        fill = highlight
        needsDisplay = true
      }
    }

    func height(at width: CGFloat) -> CGFloat {
      row.height(at: width)
        + (warning.isHidden ? 0 : warning.contentSizeThatFits(width: width).height + 8)
    }

    override func layout() {
      super.layout()
      row.frame = CGRect(x: 0, y: 0, width: bounds.width, height: row.height(at: bounds.width))
      row.place(rtl: rtl)
      guard !warning.isHidden else { return }
      warning.frame = CGRect(
        x: 0, y: row.frame.maxY + 8, width: bounds.width,
        height: warning.contentSizeThatFits(width: bounds.width).height)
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

    @objc private func changed() {
      let index = popup.indexOfSelectedItem
      guard choices.indices.contains(index) else { return }
      preferences?.engine = choices[index]
    }
  }

  final class MacBrowserProfileRow: NSView {
    private let label = NSTextField(labelWithString: "")
    private let chip = BrowserProfileChip(profile: nil)
    private let manage = BrowserButton("Manage…", identifier: "settings.browser.profiles")
    private var rtl = false

    init() {
      super.init(frame: .zero)
      for view in [label, chip, manage] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ browser: BrowserEnvironment, context: NativeViewContext) {
      label.stringValue = String(localized: "Profiles", locale: context.locale)
      chip.setProfile(browser.profiles.defaultProfile)
      manage.title = String(localized: "Manage…", locale: context.locale)
      manage.isEnabled = context.isEnabled
      manage.pressed = { [weak self] in
        guard let self else { return }
        let manager = BrowserProfileManagerView(environment: browser)
        BrowserSheets.present(manager, from: self, width: 520, height: 420)
      }
      rtl = context.isRightToLeft
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let button = manage.intrinsicContentSize
      manage.frame = CGRect(
        x: rtl ? 0 : bounds.width - button.width,
        y: floor(bounds.midY - button.height / 2), width: button.width, height: button.height)
      let caption = label.intrinsicContentSize
      label.frame = CGRect(
        x: rtl ? bounds.width - caption.width : 0,
        y: floor(bounds.midY - caption.height / 2), width: caption.width, height: caption.height)
      let available = max(0, bounds.width - caption.width - button.width - 20)
      let width = min(available, chip.intrinsicContentSize.width)
      chip.isHidden = width < 22
      chip.frame = CGRect(
        x: rtl ? manage.frame.maxX + 8 : manage.frame.minX - 8 - width,
        y: floor(bounds.midY - 11), width: width, height: 22)
    }
  }
#endif

#if os(macOS)
  final class DownloadSettingsControls: NSView {
    private let folder = NSTextField(labelWithString: "")
    private let change = NSButton(title: "", target: nil, action: nil)
    private let ask: NSControl
    private let switchRow: BrowsingControlRow?
    private var settings: BrowserDownloadSettings?
    private var locale: Locale?
    private var rtl = false
    override var isFlipped: Bool { true }

    init(inForm: Bool) {
      if inForm {
        ask = NSSwitch()
        switchRow = BrowsingControlRow(control: ask)
      } else {
        let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        checkbox.cell?.wraps = true
        checkbox.lineBreakMode = .byWordWrapping
        ask = checkbox
        switchRow = nil
      }
      super.init(frame: .zero)
      folder.lineBreakMode = .byTruncatingTail
      change.target = self
      change.action = #selector(chooseFolder)
      ask.target = self
      ask.action = #selector(toggleAsk)
      ask.setAccessibilityIdentifier("browser.downloads.ask")
      addSubview(folder)
      addSubview(change)
      addSubview(switchRow ?? ask)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ settings: BrowserDownloadSettings, in environment: NativeViewContext) {
      self.settings = settings
      let locale = environment.locale
      rtl = environment.isRightToLeft
      let font = NSFont.preferredFont(forTextStyle: .callout)
      if self.locale != locale || folder.font != font {
        self.locale = locale
        folder.font = font
        change.title = String(localized: "Change…", locale: locale)
        change.font = font
        let label = String(localized: "Ask where to save each download", locale: locale)
        switchRow?.label(label, font: font)
        if let checkbox = ask as? NSButton {
          checkbox.title = label
          checkbox.font = font
        }
      }
      folder.alignment = rtl ? .right : .left
      let destination = String(
        localized: "Save to \(settings.directory.lastPathComponent)", locale: locale)
      if folder.stringValue != destination { folder.stringValue = destination }
      change.isEnabled = environment.isEnabled
      ask.isEnabled = environment.isEnabled
      switchRow?.setOn(settings.askBeforeDownload)
      if let checkbox = ask as? NSButton {
        checkbox.state = settings.askBeforeDownload ? .on : .off
      }
      needsLayout = true
    }

    @objc private func toggleAsk() {
      settings?.askBeforeDownload = ask.integerValue != 0
    }

    @objc private func chooseFolder() {
      guard let settings else { return }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.directoryURL = settings.directory
      if panel.runModal() == .OK, let url = panel.url { settings.directory = url }
    }

    private var folderHeight: CGFloat {
      max(folder.intrinsicContentSize.height, change.intrinsicContentSize.height)
    }

    private func askSize(at width: CGFloat) -> CGSize {
      if let switchRow { return CGSize(width: width, height: switchRow.height(at: width)) }
      let size = ask.intrinsicContentSize
      guard width < size.width else { return size }
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return CGSize(
        width: rect.width, height: ask.cell?.cellSize(forBounds: rect).height ?? size.height)
    }

    func height(at width: CGFloat) -> CGFloat {
      folderHeight + 6 + askSize(at: width).height
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let buttonSize = change.intrinsicContentSize
      let labelWidth = min(folder.intrinsicContentSize.width, max(1, width - buttonSize.width - 8))
      let top = folderHeight
      folder.frame = CGRect(
        x: rtl ? width - labelWidth : 0, y: floor((top - folder.intrinsicContentSize.height) / 2),
        width: labelWidth, height: folder.intrinsicContentSize.height)
      let left = labelWidth + 8
      change.frame = CGRect(
        x: rtl ? width - left - buttonSize.width : left, y: floor((top - buttonSize.height) / 2),
        width: buttonSize.width, height: buttonSize.height)
      let size = askSize(at: width)
      let row: NSView = switchRow ?? ask
      row.frame = CGRect(origin: CGPoint(x: rtl ? width - size.width : 0, y: top + 6), size: size)
      switchRow?.place(rtl: rtl)
    }
  }
#else
  final class DownloadSettingsControls: NativeLayoutView {
    private let folder = BrowserLabel.browserLabel("")
    private let label = BrowserLabel.browserLabel("Ask where to save each download", lines: 0)
    private let ask = UISwitch()
    private var settings: BrowserDownloadSettings?

    init(inForm: Bool) {
      super.init(frame: .zero)
      folder.font = .preferredFont(forTextStyle: .callout)
      label.font = .preferredFont(forTextStyle: .callout)
      ask.accessibilityLabel = label.text
      ask.accessibilityIdentifier = "browser.downloads.ask"
      ask.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          settings?.askBeforeDownload = ask.isOn
        }, for: .valueChanged)
      for child in [folder, label, ask] as [UIView] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ settings: BrowserDownloadSettings, in context: NativeViewContext) {
      self.settings = settings
      folder.text = String(
        localized: "Save to \(settings.directory.lastPathComponent)", locale: context.locale)
      ask.isEnabled = context.isEnabled
      ask.isOn = settings.askBeforeDownload
      requestLayout()
    }

    func height(at width: CGFloat) -> CGFloat {
      let textWidth = max(1, width - ask.intrinsicContentSize.width - 8)
      return ceil(folder.intrinsicContentSize.height)
        + max(44, label.contentSizeThatFits(width: textWidth).height) + 6
    }

    override func arrange(in rect: CGRect) {
      folder.frame = CGRect(
        x: 0, y: 0, width: rect.width, height: ceil(folder.intrinsicContentSize.height))
      let top = folder.frame.maxY + 6
      let size = ask.intrinsicContentSize
      let height = max(0, rect.maxY - top)
      ask.frame = CGRect(
        x: isLayoutRightToLeft ? 0 : rect.width - size.width, y: top + (height - size.height) / 2,
        width: size.width, height: size.height)
      label.frame = CGRect(
        x: isLayoutRightToLeft ? size.width + 8 : 0, y: top,
        width: max(1, rect.width - size.width - 8), height: height)
    }
  }
#endif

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
    private let template = BrowserTextField(
      "Search URL with %s", identifier: "settings.browser.searchTemplate")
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
      setSwitch(
        bookmarks, title: "Show bookmarks bar", setting: \.showsBookmarksBar, id: "bookmarksBar")
      setSwitch(
        agents, title: "Let agents use this browser", setting: \.agentDevTools,
        id: "agentDevTools", detail: String(localized: BrowserSettingsSections.agentDetail))
      setSwitch(
        advanced, title: "Advanced browser tools for agents", setting: \.advancedAgentTools,
        id: "advancedAgentTools", detail: String(localized: BrowserSettingsSections.advancedHelp))
      template.keyboardType = .URL
      template.autocorrectionType = .no
      template.autocapitalizationType = .none
      template.frame.size = CGSize(width: 166, height: 38)
      template.edit = { [weak browser] in browser?.settings.customSearchTemplate = $0 }
      custom.accessoryView = template
      profiles.accessoryType = .disclosureIndicator
      observation.observe { [weak self] in self?.updateSettings() }
    }

    private func updateSettings() {
      let preferences = browser.preferences
      let settings = browser.settings
      setMenu(
        engine, title: "Browser engine",
        items: browser.provider.offeredEngines.map { ($0.displayName, $0) },
        selected: preferences.engine
      ) { preferences.engine = $0 }
      var engines = BrowserSearchEngine.builtIn.map { ($0.name, $0.id) }
      engines.append(("Custom", "custom"))
      setMenu(
        search, title: "Search engine",
        items: engines, selected: settings.searchEngineID
      ) { settings.searchEngineID = $0 }
      let editing = settings.searchEngineID == "custom"
      if editing {
        template.value = settings.customSearchTemplate
        var label = custom.defaultContentConfiguration()
        label.text = "Search URL"
        if !BrowserSearchEngine.isValidTemplate(template.value) {
          label.secondaryText = String(localized: BrowserSettingsSections.invalidTemplate)
        }
        custom.contentConfiguration = label
      }
      (bookmarks.accessoryView as? UISwitch)?.isOn = settings.showsBookmarksBar
      (agents.accessoryView as? UISwitch)?.isOn = settings.agentDevTools
      (advanced.accessoryView as? UISwitch)?.isOn = settings.advancedAgentTools
      var profile = profiles.defaultContentConfiguration()
      profile.text = "Manage Profiles…"
      profile.secondaryText = browser.profiles.defaultProfile.name
      profile.image = BrowserProfileAvatar.image(for: browser.profiles.defaultProfile, size: 24)
      profiles.contentConfiguration = profile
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

    private func setMenu<Value: Equatable>(
      _ cell: UITableViewCell, title: String, items: [(String, Value)],
      selected: Value, apply: @escaping (Value) -> Void
    ) {
      var label = cell.defaultContentConfiguration()
      label.text = title
      if cell === engine,
        case .unavailable(let error) = browser.provider.availability(of: browser.preferences.engine)
      {
        label.secondaryText = error.localizedDescription
        label.secondaryTextProperties.color = .systemRed
      }
      cell.contentConfiguration = label
      cell.selectionStyle = .none
      let button = (cell.accessoryView as? UIButton) ?? UIButton(configuration: .plain())
      button.configuration?.title = items.first { $0.1 == selected }?.0
      button.accessibilityIdentifier =
        cell === engine ? "settings.browserEngine" : "settings.browser.searchEngine"
      button.accessibilityLabel = title
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(
        children: items.map { name, value in
          UIAction(title: name, state: value == selected ? .on : .off) { _ in apply(value) }
        })
      button.sizeToFit()
      cell.accessoryView = button
    }

    private func setSwitch(
      _ cell: UITableViewCell, title: String,
      setting: ReferenceWritableKeyPath<BrowserSettings, Bool>, id: String, detail: String? = nil
    ) {
      var label = cell.defaultContentConfiguration()
      label.text = title
      label.secondaryText = detail
      cell.contentConfiguration = label
      cell.selectionStyle = .none
      let toggle = UISwitch()
      toggle.accessibilityIdentifier = "settings.browser.\(id)"
      toggle.accessibilityLabel = title
      toggle.accessibilityHint = detail
      toggle.addAction(
        UIAction { [weak toggle, weak browser] _ in
          if let toggle { browser?.settings[keyPath: setting] = toggle.isOn }
        }, for: .valueChanged)
      cell.accessoryView = toggle
    }

    /// Engine selection and browsing preferences.
    public override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    /// Includes the custom URL field only for a custom engine.
    public override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int)
      -> Int
    {
      sections[section].count
    }

    /// Returns retained cells so external preference changes keep the editor.
    public override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      sections[indexPath.section][indexPath.row]
    }

    /// Labels the browser and browsing groups.
    public override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      section == 0 ? "Browser" : "Browsing"
    }

    /// Explains the engine default.
    public override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    {
      section == 0 ? BrowserSettingsSections.engineFooter(preferences: browser.preferences) : nil
    }

    /// Opens the same profile manager used by a browser tab.
    public override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: true)
      guard sections[indexPath.section][indexPath.row] === profiles else { return }
      BrowserSheets.present(
        BrowserProfileManagerView(environment: browser), from: view, width: 520, height: 420)
    }
  }
#endif
