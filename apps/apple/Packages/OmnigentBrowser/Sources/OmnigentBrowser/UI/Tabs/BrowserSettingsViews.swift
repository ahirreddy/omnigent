internal import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
#if os(macOS)
  private enum BrowserSettingsMenus {
    static func engines(_ offered: [BrowserEngineKind], select: @escaping @MainActor (BrowserEngineKind) -> Void) -> [NativeMenuItem] { offered.map { kind in NativeMenuItem(title: kind.displayName, identifier: kind.rawValue) { select(kind) } } }
    static func searchEngines(locale: Locale = .current, select: @escaping @MainActor (String) -> Void) -> [NativeMenuItem] { BrowserSearchEngine.builtIn.map { engine in NativeMenuItem(title: engine.name, identifier: engine.id) { select(engine.id) } } + [NativeMenuItem(title: String(localized: "Custom", locale: locale), identifier: "custom") { select("custom") }] }
  }
#endif
final class DownloadSettingsControls: NativeLayoutView {
  private let folder = NativeLabel.browser(style: .callout), askLabel = NativeLabel.browser("Ask where to save each download", lines: 0, style: .callout), ask = NativeToggle(id: "browser.downloads.ask"), change: NativeButton? = browserValue(mac: .bordered(""), touch: nil), stack = NativeStack(.vertical, spacing: 6)
  private var settings: BrowserDownloadSettings?, locale: Locale?
  init(inForm: Bool) {
    super.init(frame: .zero)
    ask.onChange = { [weak self] in self?.settings?.askBeforeDownload = $0 }
    let folderRow = NativeStack(.horizontal, spacing: 8).with(folder, share: 1)
    #if os(macOS)
      if let change {
        change.font = .preferredFont(forTextStyle: .callout)
        change.onPress = { [weak self] in
          guard let settings = self?.settings else { return }
          let panel = NSOpenPanel()
          (panel.canChooseDirectories, panel.canChooseFiles, panel.directoryURL) = (true, false, settings.directory)
          if panel.runModal() == .OK, let url = panel.url { settings.directory = url }
        }
        folderRow.append(change)
      }
    #endif
    stack.setViews([folderRow, NativeStack(.horizontal, spacing: 8).with(askLabel, share: 1).with(ask)])
    addSubview(stack)
  }
  func show(_ settings: BrowserDownloadSettings, in context: NativeViewContext) {
    self.settings = settings
    if locale != context.locale {
      locale = context.locale
      let title = String(localized: "Ask where to save each download", locale: context.locale)
      askLabel.value = title
      ask.configureAccessibility(label: title)
      change?.setTitle(String(localized: "Change…", locale: context.locale))
    }
    let align: NSTextAlignment = context.isRightToLeft ? .right : .left
    applyLayoutDirection(context.layoutDirection)
    folder.align(align)
    askLabel.align(align)
    change?.isEnabled = context.isEnabled
    (folder.value, ask.isEnabled, ask.isOn) = (String(localized: "Save to \(settings.directory.lastPathComponent)", locale: context.locale), context.isEnabled, settings.askBeforeDownload)
    invalidateMeasurement()
  }
  func height(at width: CGFloat) -> CGFloat { stack.contentSizeThatFits(width: width).height }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { stack.contentSizeThatFits(width: limit.width, height: limit.height) }
}
#if os(macOS)
  class MacSettingsHighlightView: NativeLayoutView {
    let stack: NativeStack
    private var highlightColor: NSColor?
    private let highlightRadius: CGFloat
    var highlightTarget: NSView? { nil }
    var settingsRow: AppKitSettingsRow? { nil }
    init(spacing: CGFloat, cornerRadius: CGFloat) {
      (stack, highlightRadius) = (NativeStack(.vertical, spacing: spacing), cornerRadius)
      super.init(frame: .zero)
      addSubview(stack)
    }
    func applyHighlight(in context: NativeViewContext) {
      let fill = settingsRow?.update(in: context)
      if fill != highlightColor { (highlightColor, needsDisplay) = (fill, true) }
      invalidateMeasurement()
    }
    func height(at width: CGFloat) -> CGFloat { stack.contentSizeThatFits(width: width).height }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      settingsRow?.revealIfMounted()
    }
    override func draw(_ dirtyRect: NSRect) {
      guard let highlightColor, let target = highlightTarget else { return }
      highlightColor.setFill()
      NSBezierPath(roundedRect: target.frame, xRadius: highlightRadius, yRadius: highlightRadius).fill()
    }
  }
  final class MacBrowsingForm: MacSettingsHighlightView {
    static let engineID = "settings.browser.searchEngine"
    private let profile = MacBrowserProfileRow(), popup = NativeChoicePicker(id: engineID), bookmarksSwitch = NativeToggle(id: "settings.browser.bookmarksBar"), agentsSwitch = NativeToggle(id: "settings.browser.agentDevTools"), advancedSwitch = NativeToggle(id: "settings.browser.advancedAgentTools"), templateField = NativeTextField(id: "settings.browser.searchTemplate"), templateWarning = NativeLabel.browser("", secondary: true, lines: 0, style: .caption1)
    private let engine, bookmarks, agents, advanced: BrowsingControlRow
    private lazy var reveal = AppKitSettingsRow(Self.engineID, row: engine, control: popup)
    private var settings: BrowserSettings?, labelsLocale: Locale?
    override var highlightTarget: NSView? { engine }
    override var settingsRow: AppKitSettingsRow? { reveal }
    init() {
      (engine, bookmarks, agents, advanced) = (BrowsingControlRow(control: popup), BrowsingControlRow(control: bookmarksSwitch), BrowsingControlRow(control: agentsSwitch), BrowsingControlRow(control: advancedSwitch))
      super.init(spacing: 10, cornerRadius: 5)
      popup.cell?.setAccessibilityIdentifier(Self.engineID)
      templateField.textField.cell?.setAccessibilityIdentifier("settings.browser.searchTemplate")
      (templateField.changed, templateField.isHidden, templateWarning.isHidden, bookmarksSwitch.onChange, agentsSwitch.onChange, advancedSwitch.onChange) = ({ [weak self] in self?.settings?.customSearchTemplate = $0 }, true, true, { [weak self] in self?.settings?.showsBookmarksBar = $0 }, { [weak self] in self?.settings?.agentDevTools = $0 }, { [weak self] in self?.settings?.advancedAgentTools = $0 })
      stack.setViews([engine, templateField, templateWarning, NativeRule(), bookmarks, NativeRule(), agents, NativeRule(), advanced, NativeRule(), profile])
    }
    func configure(_ browser: BrowserEnvironment, context environment: NativeViewContext) {
      let settings = browser.settings
      profile.update(browser, context: environment)
      self.settings = settings
      applyLayoutDirection(environment.layoutDirection)
      if labelsLocale != environment.locale { setLabels(locale: environment.locale) }
      let custom = settings.searchEngineID == "custom"
      (templateField.isHidden, templateWarning.isHidden, templateField.value, templateField.isEnabled, bookmarksSwitch.isOn, agentsSwitch.isOn, advancedSwitch.isOn) = (!custom, !custom || BrowserSearchEngine.isValidTemplate(settings.customSearchTemplate), settings.customSearchTemplate, environment.isEnabled, settings.showsBookmarksBar, settings.agentDevTools, settings.advancedAgentTools)
      if popup.selectedID != settings.searchEngineID { popup.selectedID = settings.searchEngineID }
      ([popup, bookmarksSwitch, agentsSwitch, advancedSwitch] as [NSControl]).forEach { $0.isEnabled = environment.isEnabled }
      [engine, bookmarks, agents, advanced].forEach { $0.place(rtl: environment.isRightToLeft) }
      applyHighlight(in: environment)
    }
    private func setLabels(locale: Locale) {
      labelsLocale = locale
      let (title, prompt, help) = (String(localized: "Search engine", locale: locale), String(localized: "Search URL with %s", locale: locale), String(localized: BrowserSettingsSections.advancedHelp, locale: locale))
      engine.label(title)
      popup.cell?.setAccessibilityLabel(title)
      popup.items = BrowserSettingsMenus.searchEngines(locale: locale) { [weak self] in self?.settings?.searchEngineID = $0 }
      (templateField.placeholder, templateWarning.value) = (prompt, String(localized: BrowserSettingsSections.invalidTemplate, locale: locale))
      templateField.textField.configureAccessibility(label: prompt)
      bookmarks.label(String(localized: "Show bookmarks bar", locale: locale))
      agents.label(String(localized: "Let agents use this browser", locale: locale), detail: String(localized: BrowserSettingsSections.agentDetail, locale: locale))
      advanced.label(String(localized: "Advanced browser tools for agents", locale: locale))
      advancedSwitch.setToolTip(help)
      advancedSwitch.configureAccessibility(help: help)
    }
  }
  class BrowsingControlRow: NativeLayoutView {
    let control: NSControl
    private let textLabel = NativeLabel("", lines: 0), row = NativeStack(.horizontal, spacing: 10)
    init(control: NSControl) {
      self.control = control
      super.init(frame: .zero)
      textLabel.configureAccessibility(isElement: false)
      addSubview(row.with(textLabel, share: 1).with(control))
    }
    func label(_ title: String, detail: String = "", font: NSFont = .preferredFont(forTextStyle: .body)) {
      let content = NSMutableAttributedString(attributedString: .styled(title, font: font))
      if !detail.isEmpty {
        content.append(.styled("\n" + detail, font: .preferredFont(forTextStyle: .subheadline), color: .secondaryLabel))
        control.configureAccessibility(help: detail)
      }
      textLabel.attributedText = content
      control.configureAccessibility(label: title)
      invalidateMeasurement()
    }
    func place(rtl: Bool) {
      applyLayoutDirection(rtl ? .rightToLeft : .leftToRight)
      textLabel.align(rtl ? .right : .left)
      requestLayout()
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? row.contentSizeThatFits().width
      return CGSize(width: width, height: max(control is NSSwitch ? 17 : 24, row.contentSizeThatFits(width: width).height))
    }
    override func mouseUp(with event: NSEvent) { if control.isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) { control.performClick(nil) } }
  }
  final class MacBrowserEngineControl: MacSettingsHighlightView {
    private let popup = NativeChoicePicker(id: "settings.browserEngine"), row: BrowsingControlRow, warning = NativeLabel.browser("", lines: 0, style: .caption1)
    private var choices: [BrowserEngineKind] = [], preferences: BrowserPreferences?, localizedLabel: String?
    private lazy var search = AppKitSettingsRow("settings.browserEngine", row: row, control: popup)
    override var highlightTarget: NSView? { row }
    override var settingsRow: AppKitSettingsRow? { search }
    init() {
      row = BrowsingControlRow(control: popup)
      super.init(spacing: 8, cornerRadius: 6)
      (warning.textColor, warning.isHidden) = (.systemRed, true)
      stack.setViews([row, warning])
    }
    func apply(_ preferences: BrowserPreferences, provider: any BrowserEngineProvider, in context: NativeViewContext) {
      self.preferences = preferences
      let title = String(localized: "Browser engine", locale: context.locale)
      if title != localizedLabel {
        localizedLabel = title
        row.label(title)
      }
      let engines = provider.offeredEngines
      if choices != engines {
        choices = engines
        popup.items = BrowserSettingsMenus.engines(engines) { [weak self] in self?.preferences?.engine = $0 }
      }
      (popup.selectedID, popup.isEnabled) = (preferences.engine.rawValue, context.isEnabled)
      row.place(rtl: context.isRightToLeft)
      if case .unavailable(let error) = provider.availability(of: preferences.engine) { (warning.value, warning.isHidden) = (error.localizedDescription, false) }
      else { warning.isHidden = true }
      applyHighlight(in: context)
    }
  }
  final class MacBrowserProfileRow: NativeLayoutView {
    private let label = NativeLabel.browser(), chip = BrowserProfileChip(profile: nil), manage = NativeButton.bordered("Manage…", id: "settings.browser.profiles"), row = NativeStack(.horizontal, spacing: 8)
    init() {
      super.init(frame: .zero)
      addSubview(row.with(label).withSpace().with([chip, manage]))
    }
    func update(_ browser: BrowserEnvironment, context: NativeViewContext) {
      label.value = String(localized: "Profiles", locale: context.locale)
      chip.setProfile(browser.profiles.defaultProfile)
      manage.setTitle(String(localized: "Manage…", locale: context.locale))
      manage.isEnabled = context.isEnabled
      manage.onPress = { [weak self] in if let self { BrowserSheets.present(BrowserProfileManagerView(environment: browser), from: self, width: 520, height: 420) } }
      applyLayoutDirection(context.layoutDirection)
      requestLayout()
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: limit.width ?? row.contentSizeThatFits().width, height: 28) }
  }
#endif
