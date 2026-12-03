#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  /// The controls above the profile manager in the Browsing settings group.
  struct MacBrowserPreferenceRows: NSViewRepresentable {
    static let engineID = "settings.browser.searchEngine"
    let settings: BrowserSettings

    func makeNSView(context: Context) -> MacBrowsingForm { MacBrowsingForm() }

    func updateNSView(_ view: MacBrowsingForm, context: Context) {
      view.configure(settings, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacBrowsingForm, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(at: width))
    }

  }
  final class MacBrowsingForm: NSView, NSTextFieldDelegate, NSMenuDelegate {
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
      MacBrowserPreferenceRows.engineID, row: engine, control: popup)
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
      for row in [engine, bookmarks, agents, advanced] { addSubview(row) }
      popup.setAccessibilityIdentifier(MacBrowserPreferenceRows.engineID)
      popup.cell?.setAccessibilityIdentifier(MacBrowserPreferenceRows.engineID)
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

    func configure(_ settings: BrowserSettings, environment: EnvironmentValues) {
      self.settings = settings
      let localeChanged = labelsLocale != environment.locale
      if localeChanged { setLabels(locale: environment.locale) }
      let custom = settings.searchEngineID == "custom"
      let invalid = custom && !BrowserSearchEngine.isValidTemplate(settings.customSearchTemplate)
      let rtl = environment.layoutDirection == .rightToLeft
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
        detail: String(localized: BrowserSettingsView.agentDetail, locale: locale))
      advanced.label(String(localized: "Advanced browser tools for agents", locale: locale))
      advanced.control.toolTip = String(
        localized: BrowserSettingsView.advancedHelp, locale: locale)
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
        localized: BrowserSettingsView.invalidTemplate, locale: locale)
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
      for row in [bookmarks, agents, advanced] {
        NSRect(x: 0, y: row.frame.minY - 10, width: bounds.width, height: 1).fill()
      }
    }
  }

  private final class BrowsingControlRow: NSView {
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

    func label(_ title: String, detail: String = "") {
      let content = NSMutableAttributedString(
        string: title,
        attributes: [
          .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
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
#endif
