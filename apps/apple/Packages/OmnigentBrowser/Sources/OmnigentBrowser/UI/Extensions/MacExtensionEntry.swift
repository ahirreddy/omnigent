#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacExtensionEntry: NSView, NSMenuDelegate {
    private var item: BrowserExtension?
    weak var owner: MacInstalledExtensions.Controls?
    private let icon = NSImageView()
    private let labels = NSTextField(wrappingLabelWithString: "")
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let toggle = NSSwitch()
    private lazy var moreSize = more.intrinsicContentSize
    private lazy var toggleSize = toggle.intrinsicContentSize
    private var measured: (width: CGFloat, height: CGFloat)?
    private var locale = Locale.current
    private var detailsTitle = ""
    private var removeTitle = ""

    init() {
      super.init(frame: .zero)
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
      icon.imageScaling = .scaleProportionallyUpOrDown
      icon.setAccessibilityElement(false)
      labels.lineBreakMode = .byWordWrapping
      addSubview(icon)
      addSubview(labels)
      more.isBordered = false
      (more.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      more.imagePosition = .imageOnly
      more.addItem(withTitle: "")
      let icon = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.item(at: 0)?.image = icon
      more.image = icon
      more.menu?.autoenablesItems = false
      more.menu?.delegate = self
      toggle.target = self
      toggle.action = #selector(toggleEnabled)
      addSubview(more)
      addSubview(toggle)
      setAccessibilityChildren([labels, more, toggle])
    }
    required init?(coder: NSCoder) { nil }

    func apply(_ value: BrowserExtension, in environment: EnvironmentValues) {
      let rtl = environment.layoutDirection == .rightToLeft
      if item?.iconURL != value.iconURL || item?.manifest?.version != value.manifest?.version
        || item == nil
      {
        icon.image =
          BrowserExtensionIcon.image(at: value.iconURL)
          ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
      }
      if item?.name != value.name || item?.manifest?.version != value.manifest?.version
        || item?.record.source != value.record.source || item?.problem != value.problem
        || (labels.alignment == .right) != rtl
      {
        configureLabel(value, rtl: rtl)
      }
      if item?.id != value.id {
        let prefix = "settings.extensions." + value.id
        setAccessibilityIdentifier(prefix)
        more.setAccessibilityIdentifier(prefix + ".more")
        more.cell?.setAccessibilityIdentifier(prefix + ".more")
        toggle.setAccessibilityIdentifier(prefix + ".enabled")
        toggle.cell?.setAccessibilityIdentifier(prefix + ".enabled")
      }
      if item?.name != value.name || locale != environment.locale {
        locale = environment.locale
        let title = String(localized: "More", locale: locale)
        more.setAccessibilityLabel(title)
        more.cell?.setAccessibilityLabel(title)
        more.toolTip = title
        let enabledTitle = String(localized: "Enabled", locale: locale)
        toggle.setAccessibilityLabel(enabledTitle)
        toggle.setAccessibilityHelp(value.name)
        more.setAccessibilityHelp(value.name)
        more.cell?.setAccessibilityHelp(value.name)
        detailsTitle = String(localized: "Details…", locale: locale)
        removeTitle = String(localized: "Remove…", locale: locale)
      }
      item = value
      let direction: NSUserInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      let enabled = environment.isEnabled && (value.manifest != nil)
      if toggle.isEnabled != enabled { toggle.isEnabled = enabled }
      if (toggle.state == .on) != value.record.enabled {
        toggle.state = value.record.enabled ? .on : .off
      }
      if more.isEnabled != environment.isEnabled { more.isEnabled = environment.isEnabled }
    }

    private func configureLabel(_ value: BrowserExtension, rtl: Bool) {
      let text = NSMutableAttributedString(
        string: value.name,
        attributes: [
          .font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.labelColor,
        ])
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      text.append(
        NSAttributedString(
          string: "\n" + Self.subtitle(value),
          attributes: [.font: caption, .foregroundColor: NSColor.secondaryLabelColor]))
      if let problem = value.problem {
        text.append(
          NSAttributedString(
            string: "\n" + problem,
            attributes: [.font: caption, .foregroundColor: NSColor.systemRed]))
      }
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = rtl ? .right : .left
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.paragraphSpacing = 2
      text.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
      labels.attributedStringValue = text
      labels.alignment = paragraph.alignment
      measured = nil
      needsLayout = true
    }

    private func labelWidth(at width: CGFloat) -> CGFloat {
      max(1, width - 24 - 30 - moreSize.width - toggleSize.width)
    }

    func height(at width: CGFloat) -> CGFloat {
      if let measured, measured.width == width { return measured.height }
      let labelSize = labels.cell?.cellSize(
        forBounds: NSRect(
          x: 0, y: 0, width: labelWidth(at: width), height: .greatestFiniteMagnitude))
      let height = max(24, ceil(labelSize?.height ?? 0), toggleSize.height)
      measured = (width, height)
      return height
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = NSRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: width, height: height)
      }
      let width = labelWidth(at: bounds.width)
      place(icon, leading: 0, width: 24, height: 24)
      place(labels, leading: 34, width: width, height: bounds.height)
      place(
        more, leading: bounds.width - toggleSize.width - 10 - moreSize.width, width: moreSize.width,
        height: moreSize.height)
      place(
        toggle, leading: bounds.width - toggleSize.width, width: toggleSize.width,
        height: toggleSize.height)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      if menu.numberOfItems == 1 {
        let details = menu.addItem(
          withTitle: detailsTitle, action: #selector(openDetails), keyEquivalent: "")
        let remove = menu.addItem(
          withTitle: removeTitle, action: #selector(removeExtension), keyEquivalent: "")
        details.target = self
        remove.target = self
      }
      menu.item(at: 1)?.title = detailsTitle
      menu.item(at: 1)?.isEnabled = item?.manifest != nil
      menu.item(at: 2)?.title = removeTitle
      menu.item(at: 2)?.attributedTitle = NSAttributedString(
        string: removeTitle, attributes: [.foregroundColor: NSColor.systemRed])
    }

    @objc private func toggleEnabled() {
      if let item { owner?.settings?.setEnabled(item.id, toggle.state == .on) }
    }
    @objc private func openDetails() { if let item { owner?.settings?.showDetails(item) } }
    @objc private func removeExtension() { if let item { owner?.settings?.remove(item) } }

    private static func subtitle(_ item: BrowserExtension) -> String {
      let version = item.manifest.map { "Version \($0.version)" } ?? "Unavailable"
      switch item.record.source {
      case .unpacked: return "\(version) · Unpacked"
      case .chrome(let profile): return "\(version) · From Google Chrome (\(profile))"
      }
    }
  }

#endif
