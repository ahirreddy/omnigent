import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias NewTabLabel = NSTextField
#else
  typealias NewTabLabel = UILabel
#endif

struct NewTabPageStyle: Equatable {
  let title, body, label, caption: PlatformFont
  let primary, secondary, surface, border, hover: PlatformColor
  let borderWidth: CGFloat
  let rtl: Bool

  init(_ values: NativeViewContext) {
    #if os(macOS)
      let heading = NSFont.preferredFont(forTextStyle: .title2)
      let callout = NSFont.preferredFont(forTextStyle: .callout)
      body = .preferredFont(forTextStyle: .body)
      caption = .preferredFont(forTextStyle: .caption1)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      let heading = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: traits)
      let callout = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      body = .preferredFont(forTextStyle: .body, compatibleWith: traits)
      caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
    #endif
    title = .systemFont(ofSize: heading.pointSize, weight: .semibold)
    label = .systemFont(ofSize: callout.pointSize, weight: .medium)
    primary = ThemeColor.primary.resolve(in: values)
    secondary = Theme.secondary.resolve(in: values)
    surface = ThemeColor.surface.resolve(in: values)
    border = ThemeColor.border.resolve(in: values)
    borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
    hover = ThemeColor.hover.resolve(in: values)
    rtl = values.layoutDirection == .rightToLeft
  }
}

extension NewTabLabel {
  static func launcherLabel(lines: Int = 1) -> NewTabLabel {
    #if os(macOS)
      let label = NSTextField(labelWithString: "")
      label.maximumNumberOfLines = lines
    #else
      let label = UILabel()
      label.numberOfLines = lines
    #endif
    label.lineBreakMode = .byTruncatingTail
    return label
  }

  func showLauncherText(_ text: String, font: PlatformFont, color: PlatformColor, rtl: Bool) {
    self.font = font
    textColor = color
    #if os(macOS)
      stringValue = text
      alignment = rtl ? .right : .left
    #else
      self.text = text
      textAlignment = rtl ? .right : .left
    #endif
  }

  func launcherHeight(width: CGFloat) -> CGFloat {
    let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    #if os(macOS)
      return ceil(cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
    #else
      return ceil(sizeThatFits(size).height)
    #endif
  }
}

struct NativeNewTabPage {
  let title: String?
  let launchers: [NewTabLauncher]
  let actions: NewTabPageActions
  let compact: Bool
  let chooseTerminal: (String) -> Void
}

#if os(macOS)
  extension NativeNewTabPage: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = NewTabPageScroll
    func makeControl(context: Context) -> NewTabPageScroll { NewTabPageScroll() }
    func refresh(_ scroll: NewTabPageScroll, context: Context) {
      scroll.show(self, style: NewTabPageStyle(context.environment))
    }
  }

  final class NewTabPageScroll: NSScrollView {
    let grid = NewTabPageGrid()

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = grid
      setAccessibilityContents([grid])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func tile() {
      super.tile()
      grid.fit(width: contentSize.width)
    }

    func show(_ page: NativeNewTabPage, style: NewTabPageStyle) {
      grid.show(page, style: style)
      grid.fit(width: contentSize.width)
    }
  }
#else
  extension NativeNewTabPage: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = NewTabPageScroll
    func makeControl(context: Context) -> NewTabPageScroll { NewTabPageScroll() }
    func refresh(_ scroll: NewTabPageScroll, context: Context) {
      scroll.show(self, style: NewTabPageStyle(context.environment))
    }
  }

  final class NewTabPageScroll: UIScrollView {
    let grid = NewTabPageGrid()
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(grid)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
      super.layoutSubviews()
      reflow()
    }

    func show(_ page: NativeNewTabPage, style: NewTabPageStyle) {
      grid.show(page, style: style)
      reflow()
    }

    private func reflow() {
      grid.fit(width: max(0, bounds.width - adjustedContentInset.left - adjustedContentInset.right))
      if contentSize != grid.bounds.size { contentSize = grid.bounds.size }
    }
  }
#endif

final class NewTabPageGrid: LoopingPlatformView {
  private let heading = NewTabLabel.launcherLabel()
  private let subtitle = NewTabLabel.launcherLabel()
  private let empty = NewTabLabel.launcherLabel(lines: 0)
  private var cards: [String: NewTabLauncherCard] = [:]
  private var page: NativeNewTabPage?
  private var style: NewTabPageStyle?
  private var placedWidth: CGFloat?
  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for label in [heading, subtitle, empty] { addSubview(label) }
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      heading.setAccessibilityElement(true)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      heading.accessibilityTraits.insert(.header)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(_ next: NativeNewTabPage, style: NewTabPageStyle) {
    let changed =
      next.title != page?.title || next.launchers != page?.launchers
      || next.compact != page?.compact || self.style != style
    page = next
    guard changed else { return }
    self.style = style
    placedWidth = nil
    heading.showLauncherText(
      String(localized: "New Tab"), font: style.title, color: style.primary, rtl: style.rtl)
    subtitle.isHidden = next.title == nil
    subtitle.showLauncherText(
      next.title.map { String(localized: "Opens in \($0)") } ?? "",
      font: style.body, color: style.secondary, rtl: style.rtl)
    empty.isHidden = !next.launchers.isEmpty
    empty.showLauncherText(
      String(localized: "Nothing in this session opens in a tab."), font: style.body,
      color: style.secondary, rtl: style.rtl)
    let ids = Set(next.launchers.map(\.id))
    for key in cards.keys where !ids.contains(key) {
      cards.removeValue(forKey: key)?.removeFromSuperview()
    }
    for launcher in next.launchers {
      let existing = cards[launcher.id]
      let card = existing ?? NewTabLauncherCard()
      if existing == nil {
        cards[launcher.id] = card
        addSubview(card)
        card.open = { [weak self] launcher in
          if let page = self?.page { launcher.open(using: page.actions) }
        }
        card.choose = { [weak self] launcher, name in
          guard let page = self?.page else { return }
          if case .terminal = launcher {
            page.chooseTerminal(name)
          } else {
            page.actions.openRemoteBrowser?(name)
          }
        }
      }
      card.show(launcher, style: style)
    }
    let labels = [heading, subtitle, empty].filter { !$0.isHidden }
    let elements: [LoopingPlatformView] = labels + next.launchers.compactMap { cards[$0.id] }
    #if os(macOS)
      setAccessibilityChildren(elements)
      setAccessibilityChildrenInNavigationOrder(elements)
    #else
      accessibilityElements = elements
    #endif
  }

  func fit(width: CGFloat) {
    guard width > 0, placedWidth != width, let page, let style else { return }
    placedWidth = width
    let pad = page.compact ? Theme.Spacing.large : Theme.Spacing.section
    let room = min(640, max(0, width - 2 * pad))
    let left = (width - room) / 2
    var top = pad
    func place(_ label: NewTabLabel, spacing: CGFloat) {
      label.frame = CGRect(x: left, y: top, width: room, height: label.launcherHeight(width: room))
      top = label.frame.maxY + spacing
    }
    place(heading, spacing: subtitle.isHidden ? Theme.Spacing.section : Theme.Spacing.small)
    if !subtitle.isHidden { place(subtitle, spacing: Theme.Spacing.section) }
    if !empty.isHidden { place(empty, spacing: 0) }
    let gap = Theme.Spacing.medium
    let columns = max(1, Int((room + gap) / (170 + gap)))
    let cellWidth = max(0, (room - CGFloat(columns - 1) * gap) / CGFloat(columns))
    for start in stride(from: 0, to: page.launchers.count, by: columns) {
      let row = page.launchers[start..<min(start + columns, page.launchers.count)].compactMap {
        cards[$0.id]
      }
      let height = row.map { $0.height(width: cellWidth) }.max() ?? 0
      for (index, card) in row.enumerated() {
        let col = style.rtl ? columns - index - 1 : index
        card.frame = CGRect(
          x: left + CGFloat(col) * (cellWidth + gap), y: top, width: cellWidth, height: height)
        card.place()
      }
      top += height + (start + columns < page.launchers.count ? gap : 0)
    }
    frame.size = CGSize(width: width, height: ceil(top + pad))
  }
}

// MARK: - NewTabLauncherCard

#if os(macOS)
  private typealias LauncherButton = NSButton
  private typealias LauncherImage = NSImageView
  private typealias LauncherChoice = NSButton
#else
  private typealias LauncherButton = UIButton
  private typealias LauncherImage = UIImageView
  private typealias LauncherChoice = UIButton
#endif

final class NewTabLauncherCard: LoopingPlatformView {
  private let primary = LauncherButton()
  private let symbol = LauncherImage()
  private let title = NewTabLabel.launcherLabel(lines: 0)
  private let detail = NewTabLabel.launcherLabel(lines: 2)
  private var chooser: LauncherChoice?
  private var launcher: NewTabLauncher?
  private var style: NewTabPageStyle?
  private struct Measurement {
    let width, title, detail: CGFloat
  }
  private var measured: Measurement?
  var open: ((NewTabLauncher) -> Void)?
  var choose: ((NewTabLauncher, String) -> Void)?

  #if os(macOS)
    override var isFlipped: Bool { true }
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self)
      addTrackingArea(area)
      tracking = area
      super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) {
      if launcher?.enabled == true { layer?.backgroundColor = style?.hover.cgColor }
    }
    override func mouseExited(with event: NSEvent) {
      layer?.backgroundColor = style?.surface.cgColor
    }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [symbol, title, detail, primary] as [LoopingPlatformView] { addSubview(view) }
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      primary.setAccessibilityElement(true)
      primary.isBordered = false
      primary.title = ""
      primary.target = self
      primary.action = #selector(activate)
      for view in [symbol, title, detail] as [NSView] { view.setAccessibilityElement(false) }
    #else
      primary.isPointerInteractionEnabled = true
      primary.addAction(
        UIAction { [weak self] _ in self?.activate() }, for: .primaryActionTriggered)
      symbol.contentMode = .scaleAspectFit
      for view in [symbol, title, detail] as [UIView] { view.isAccessibilityElement = false }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func activate() {
    if let launcher, launcher.enabled { open?(launcher) }
  }

  func show(_ next: NewTabLauncher, style: NewTabPageStyle) {
    guard launcher != next || self.style != style else { return }
    measured = nil
    launcher = next
    self.style = style
    let identifier = "newtab-\(next.id)"
    let spoken = "\(next.title), \(next.detail)"
    title.showLauncherText(next.title, font: style.label, color: style.primary, rtl: style.rtl)
    detail.showLauncherText(
      next.detail, font: style.caption, color: style.secondary, rtl: style.rtl)
    primary.isEnabled = next.enabled
    #if os(macOS)
      symbol.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: style.title.pointSize, weight: .regular))
      symbol.contentTintColor = style.secondary
      primary.setAccessibilityIdentifier(identifier)
      primary.setAccessibilityLabel(spoken)
      alphaValue = next.enabled ? 1 : 0.5
      let backing = layer
    #else
      symbol.image = UIImage(
        systemName: next.symbol, withConfiguration: UIImage.SymbolConfiguration(font: style.title))
      symbol.tintColor = style.secondary
      primary.accessibilityIdentifier = identifier
      primary.accessibilityLabel = spoken
      alpha = next.enabled ? 1 : 0.5
      let backing: CALayer? = layer
    #endif
    backing?.backgroundColor = style.surface.cgColor
    backing?.borderColor = style.border.cgColor
    backing?.borderWidth = style.borderWidth
    backing?.cornerRadius = Theme.Radius.medium
    updateChooser(for: next)
    #if os(macOS)
      setAccessibilityChildren([primary, chooser].compactMap { $0 })
    #else
      accessibilityElements = [primary, chooser].compactMap { $0 }
    #endif
  }

  func height(width: CGFloat) -> CGFloat {
    let pad = Theme.Spacing.large
    let text = textHeights(width: max(0, width - 2 * pad))
    return 2 * pad + max(92, symbolHeight + text.title + text.detail + 2 * Theme.Spacing.small)
  }

  private func textHeights(width: CGFloat) -> Measurement {
    if let measured, measured.width == width { return measured }
    let result = Measurement(
      width: width, title: title.launcherHeight(width: width),
      detail: detail.launcherHeight(width: width))
    measured = result
    return result
  }

  private var symbolHeight: CGFloat { ceil(style?.title.pointSize ?? 22) + 4 }

  func place() {
    let pad = Theme.Spacing.large
    let width = max(0, bounds.width - 2 * pad)
    let text = textHeights(width: width)
    let rtl = style?.rtl == true
    let side = min(width, symbolHeight)
    symbol.frame = CGRect(
      x: rtl ? bounds.width - pad - side : pad, y: pad, width: side, height: symbolHeight)
    title.frame = CGRect(
      x: pad, y: symbol.frame.maxY + Theme.Spacing.small, width: width,
      height: text.title)
    detail.frame = CGRect(
      x: pad, y: title.frame.maxY + Theme.Spacing.small, width: width,
      height: text.detail)
    primary.frame = bounds
    guard let chooser else { return }
    let inset = Theme.Spacing.medium
    let available = max(0, bounds.width - inset - (pad + side + Theme.Spacing.small))
    let size = chooser.intrinsicContentSize
    let choiceWidth = min(available, max(36, size.width))
    #if os(macOS)
      let choiceHeight = max(22, size.height)
    #else
      let choiceHeight = max(44, size.height)
    #endif
    chooser.frame = CGRect(
      x: rtl ? inset : bounds.width - choiceWidth - inset,
      y: max(0, pad + (symbolHeight - choiceHeight) / 2), width: choiceWidth,
      height: choiceHeight)
  }

  private func updateChooser(for launcher: NewTabLauncher) {
    guard !launcher.choices.isEmpty else {
      chooser?.removeFromSuperview()
      chooser = nil
      return
    }
    let selected: String?
    if case .terminal(_, let name) = launcher { selected = name } else { selected = nil }
    let title = selected ?? String(localized: "Other Profiles")
    let label = selected == nil ? title : String(localized: "Terminal to open")
    let identifier = selected == nil ? "newtab-remote-browser-profiles" : "newtab-terminal-choice"
    #if os(macOS)
      let button = menuButton(names: launcher.choices, title: title, selected: selected)
      button.controlSize = .small
      button.setAccessibilityLabel(label)
      button.setAccessibilityIdentifier(identifier)
    #else
      let button = chooser ?? UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.titleLabel?.font = style?.caption
      button.titleLabel?.lineBreakMode = .byTruncatingTail
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(
        children: launcher.choices.map { name in
          UIAction(title: name, state: name == selected ? .on : .off) { [weak self] _ in
            self?.choose?(launcher, name)
          }
        })
      button.accessibilityLabel = label
      button.accessibilityIdentifier = identifier
    #endif
    if chooser == nil { addSubview(button) }
    chooser = button
  }

  #if os(macOS)
    private func menuButton(names: [String], title: String, selected: String?) -> NSButton {
      let button: NSButton
      if let selected {
        let popup = chooser as? NSPopUpButton ?? NSPopUpButton(frame: .zero, pullsDown: false)
        popup.removeAllItems()
        popup.addItems(withTitles: names)
        popup.selectItem(withTitle: selected)
        popup.toolTip = String(localized: "Choose the terminal that opens")
        for item in popup.itemArray {
          item.target = self
          item.action = #selector(chooseItem(_:))
        }
        button = popup
      } else {
        button =
          chooser ?? NSButton(title: title, target: self, action: #selector(openProfiles(_:)))
        let menu = NSMenu()
        for name in names {
          menu.addItem(withTitle: name, action: #selector(chooseItem(_:)), keyEquivalent: "")
            .target = self
        }
        button.menu = menu
        button.toolTip = title
      }
      return button
    }

    @objc private func openProfiles(_ sender: NSButton) {
      sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func chooseItem(_ item: NSMenuItem) {
      if let launcher { choose?(launcher, item.title) }
    }
  #endif
}
