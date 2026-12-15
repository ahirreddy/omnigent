import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias NewTabLabel = NSTextField
#else
  import UIKit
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
