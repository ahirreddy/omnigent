#if os(macOS)
  import OmnigentCoreFFI
  import AppKit
  import OmnigentPlatform

  struct MacSidebarPlaceholder {
    enum Message: Equatable {
      case pagesFailure(String)
      case filteredOut(String)
      case loading
      case noMatches(String)
      case empty(String)
    }

    let message: Message
    var action: (@MainActor () -> Void)?

    init(failure: String, retry: (@MainActor () -> Void)?) {
      message = .pagesFailure(failure)
      action = retry
    }

    init?(
      _ empty: SidebarEmptyState.Content,
      setQuickFilter: (@MainActor (SessionFilter?) -> Void)?
    ) {
      switch empty {
      case .filteredOut(let title):
        message = .filteredOut(title)
        if let setQuickFilter { action = { setQuickFilter(nil) } }
      case .loading: message = .loading
      case .noMatches(let query): message = .noMatches(query)
      case .empty(let title): message = .empty(title)
      case .nothing: return nil
      }
    }
  }

  /// Nonselectable rows with their own optional action, independent of the table selection.
  final class MacSidebarPlaceholderCell: NSTableCellView {
    private struct Appearance: Equatable {
      let message: MacSidebarPlaceholder.Message
      let hasAction: Bool
      let enabled: Bool
      let rtl: Bool
      let locale: Locale
      let size: InterfaceTextSize
      let weight: InterfaceTextWeight?
    }

    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let spinner = NSProgressIndicator()
    private var rendered: Appearance?
    private var action: (@MainActor () -> Void)?

    static func reusing(in table: NSTableView) -> MacSidebarPlaceholderCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-placeholder")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarPlaceholderCell
        ?? MacSidebarPlaceholderCell()
      cell.identifier = id
      return cell
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      // A compact filter message can replace a tall search result in the same automatic row.
      setContentHuggingPriority(.defaultHigh, for: .vertical)
      icon.setAccessibilityElement(false)
      icon.contentTintColor = .secondaryLabelColor
      detail.textColor = .secondaryLabelColor
      detail.alignment = .center
      button.target = self
      button.action = #selector(press)
      button.bezelStyle = .rounded
      spinner.style = .spinning
      spinner.isDisplayedWhenStopped = false
      spinner.sizeToFit()
      for view in [icon, title, detail, button, spinner] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    func show(_ source: MacSidebarPlaceholder, environment: NativeViewContext) -> Bool {
      action = source.action
      let next = Appearance(
        message: source.message, hasAction: action != nil, enabled: environment.isEnabled,
        rtl: environment.layoutDirection == .rightToLeft, locale: environment.locale,
        size: environment.dynamicTypeSize, weight: environment.legibilityWeight)
      guard rendered != next else { return false }
      rendered = next
      userInterfaceLayoutDirection = next.rtl ? .rightToLeft : .leftToRight
      button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
      button.isEnabled = next.enabled && next.hasAction
      button.isHidden = !next.hasAction
      title.textColor = .secondaryLabelColor
      title.maximumNumberOfLines = 0
      title.alignment = next.rtl ? .right : .left
      icon.isHidden = true
      detail.isHidden = true
      spinner.isHidden = next.message != .loading
      title.setAccessibilityElement(spinner.isHidden)
      toolTip = nil
      setAccessibilityIdentifier("")
      configure(next, in: environment)
      setAccessibilityElement(toolTip != nil)
      setAccessibilityRole(.group)
      setAccessibilityHelp(toolTip)
      let children: [NSView] = spinner.isHidden ? [title, detail, button] : [spinner]
      setAccessibilityChildren(children.filter { !$0.isHidden })
      updateSpinner()
      invalidateIntrinsicContentSize()
      needsLayout = true
      return bounds.height != intrinsicContentSize.height
    }

    private func configure(_ next: Appearance, in environment: NativeViewContext) {
      func font(_ style: NSFont.TextStyle) -> NSFont {
        environment.font(style)
      }
      switch next.message {
      case .pagesFailure(let failure):
        setAccessibilityIdentifier("sidebar-pages-failure")
        toolTip = failure
        symbol("exclamationmark.circle", size: font(.body).pointSize)
        title.stringValue = SidebarNavigationItem.pagesFailureText
        title.font = font(.caption1)
        title.maximumNumberOfLines = 2
        button.isBordered = true
        button.contentTintColor = nil
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        button.title = String(localized: "Retry", locale: next.locale)
        button.setAccessibilityIdentifier("sidebar-pages-retry")
      case .filteredOut(let text):
        title.stringValue = text
        title.font = font(.callout)
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.controlSize = .regular
        button.font = title.font
        button.title = String(localized: "Show All Sessions", locale: next.locale)
        button.setAccessibilityIdentifier("sidebar-clear-filter")
      case .loading:
        title.stringValue = String(localized: "Loading sessions…", locale: next.locale)
        title.font = font(.body)
        spinner.setAccessibilityLabel(title.stringValue)
      case .noMatches, .empty:
        title.font = environment.font(.title2, weight: .bold)
        title.alignment = .center
        title.textColor = .labelColor
        if case .noMatches(let query) = next.message {
          title.stringValue = String(localized: "No Results for “\(query)”", locale: next.locale)
          detail.stringValue = String(
            localized: "Check the spelling or try a new search.", locale: next.locale)
          detail.font = font(.body)
          detail.isHidden = false
        } else if case .empty(let text) = next.message {
          title.stringValue = text
        }
        symbol(
          detail.isHidden ? "bubble.left.and.bubble.right" : "magnifyingglass",
          size: font(.largeTitle).pointSize * 1.5)
      }
    }

    private func symbol(_ name: String, size: CGFloat) {
      icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      icon.symbolConfiguration = .init(pointSize: size, weight: .regular)
      icon.isHidden = false
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      if unsafe window != nil && rendered?.message == .loading {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      action = nil
      rendered = nil
      updateSpinner()
    }

    @objc private func press() {
      if button.isEnabled { action?() }
    }
  }

  extension MacSidebarPlaceholderCell {
    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
      let changed = newSize.width != bounds.width
      super.setFrameSize(newSize)
      if changed { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: measure(place: false))
    }

    override func layout() {
      super.layout()
      _ = measure(place: true)
    }

    private func size(_ label: NSTextField, _ width: CGFloat) -> NSSize {
      let rect = NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      let height = label.cell?.cellSize(forBounds: rect).height ?? 0
      return NSSize(width: max(0, width), height: ceil(height))
    }

    private func measure(place: Bool) -> CGFloat {
      guard let rendered else { return Theme.Control.sidebarRow }
      let gap = Theme.Spacing.small
      let inset = Theme.Spacing.medium
      let width = max(0, bounds.width - 2 * inset)
      func placeView(_ view: NSView, _ leading: CGFloat, _ top: CGFloat, _ size: NSSize) {
        guard place else { return }
        let left = rendered.rtl ? bounds.width - leading - size.width : leading
        view.frame = NSRect(origin: NSPoint(x: floor(left), y: floor(top)), size: size)
      }
      var buttonSize = button.isHidden ? .zero : button.intrinsicContentSize
      let image = icon.intrinsicContentSize
      switch rendered.message {
      case .pagesFailure:
        let available = width - image.width - gap
        buttonSize.width = min(buttonSize.width, max(0, available - gap))
        let text = size(title, available - (button.isHidden ? 0 : buttonSize.width + gap))
        let height = max(Theme.Control.sidebarRow, text.height, image.height, buttonSize.height)
        placeView(icon, inset, (height - image.height) / 2, image)
        placeView(title, inset + image.width + gap, (height - text.height) / 2, text)
        placeView(
          button, inset + width - buttonSize.width, (height - buttonSize.height) / 2, buttonSize)
        return height
      case .filteredOut:
        let text = size(title, width - 2 * gap)
        buttonSize.width = min(buttonSize.width, text.width)
        let height = text.height + (button.isHidden ? 0 : gap + buttonSize.height)
        let top = max(0, (Theme.Control.sidebarRow - height) / 2)
        placeView(title, inset + gap, top, text)
        placeView(button, inset + gap, top + text.height + gap, buttonSize)
        return max(Theme.Control.sidebarRow, height)
      case .loading:
        let text = size(title, width)
        let caption = min(width, title.intrinsicContentSize.width)
        placeView(spinner, inset + (caption - spinner.frame.width) / 2, 0, spinner.frame.size)
        let top = spinner.frame.height + Theme.Spacing.extraSmall
        placeView(title, inset, top, text)
        return top + text.height
      case .noMatches, .empty:
        let text = size(title, width)
        let hint = detail.isHidden ? .zero : size(detail, width)
        let total = image.height + gap + text.height + (detail.isHidden ? 0 : gap + hint.height)
        // Match the system unavailable view at standard type sizes, allowing longer text to grow.
        let height = max(detail.isHidden ? 150 : 173, total + 2 * inset)
        let top = (height - total) / 2
        placeView(icon, (bounds.width - image.width) / 2, top, image)
        placeView(title, inset, top + image.height + gap, text)
        placeView(detail, inset, top + image.height + gap * 2 + text.height, hint)
        return height
      }
    }
  }
#endif
