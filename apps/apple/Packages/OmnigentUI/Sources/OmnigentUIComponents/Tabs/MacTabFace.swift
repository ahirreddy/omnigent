#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// The passive face of a strip tab. The enclosing tab owns clicks, focus, menus and dragging.
  struct MacTabFace: NativeControlConfiguration, Equatable {
    let tab: TabItemState
    let selected: Bool
    let shown: Bool
    let showsIcon: Bool
    let marks: TabFaceMarks

    typealias Coordinator = Void
    typealias Control = MacTabFaceView
    func makeControl(context: Context) -> MacTabFaceView { MacTabFaceView(frame: .zero) }

    func refresh(_ view: MacTabFaceView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacTabFaceView, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width ?? Theme.Control.icon, height: TabMetrics.height)
    }
  }

  final class MacTabFaceView: NativeLayoutView {
    private let title = NativeLabel(lines: 1)
    private let icon = TabFaceIcon(frame: .zero)
    private var audio: NativeIcon?
    private let mark = TabStatusMarkView(frame: .zero)
    private var statusWidth: CGFloat { mark.preferredWidth }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      title.usesSingleLineMode = true
      for child in [icon, title, mark] as [NativeView] {
        addSubview(child)
        child.setAccessibilityElement(false)
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ face: MacTabFace, environment: NativeViewContext) {
      icon.isHidden = !face.showsIcon
      if face.showsIcon { icon.show(face.tab, selected: face.selected, environment: environment) }
      title.isHidden = face.tab.isPinned
      if !face.tab.isPinned {
        title.value = face.tab.displayTitle
        let font = NSFont.systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
          weight: face.selected || face.shown ? .medium : .regular)
        if title.font != font { title.font = font }
        title.textColor = face.selected ? .labelColor : .secondaryLabelColor
      }
      if audio == nil, face.marks.audio {
        let speaker = NativeIcon(
          symbol: "speaker.wave.2.fill", pointSize: 10, tintColor: .secondaryLabelColor)
        addSubview(speaker)
        audio = speaker
      }
      audio?.isHidden = !face.marks.audio
      mark.show(face.marks.status, environment: environment)
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let spacing = Theme.Spacing.small - 2
      let rtl = isLayoutRightToLeft
      func slot(_ offset: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? rect.width - offset - width : offset,
          y: ((rect.height - height) / 2).rounded(),
          width: width, height: height)
      }
      var leading: CGFloat = 0
      var trailing = rect.width
      if !icon.isHidden {
        let size = Theme.Control.icon
        icon.place(in: slot(0, width: size, height: size))
        leading += size + spacing
      }
      if statusWidth > 0 {
        trailing -= statusWidth
        mark.place(in: slot(trailing, width: statusWidth, height: statusWidth))
      }
      if let audio, !audio.isHidden {
        if statusWidth > 0 { trailing -= Theme.Spacing.extraSmall }
        trailing -= 13
        audio.place(in: slot(trailing, width: 13, height: 13))
      }
      if !title.isHidden {
        if statusWidth > 0 || audio?.isHidden == false { trailing -= spacing }
        title.place(
          in: slot(
            leading, width: max(0, trailing - leading), height: title.intrinsicContentSize.height))
      }
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage?
    {
      NativeImage.symbol(name, pointSize: size, weight: weight)
    }
  }

  // MARK: - MacTabInlineControls

  @MainActor
  final class MacTabInlineControls: NSObject {
    private(set) var mode: TabModeSwitchView?
    private(set) var close: MacTabCloseButton?
    var setCloseHovered: ((Bool) -> Void)?
    private lazy var closeButton: MacTabCloseButton = {
      let button = MacTabCloseButton()
      button.target = self
      button.action = #selector(closeTab)
      button.hoverChanged = { [weak self] in self?.setCloseHovered?($0) }
      return button
    }()
    private var tabID = ""
    private var tabTitle = ""
    private var hoverColor = NSColor.clear
    private weak var strip: MacTabStripGroupView?

    init(strip: MacTabStripGroupView) {
      self.strip = strip
    }

    func update(tab: TabItemState, environment: NativeViewContext, in owner: NSView) {
      tabID = tab.id
      tabTitle = tab.displayTitle
      hoverColor = ThemeColor.hover.resolve(in: environment)
      close?.show(title: tabTitle, id: tabID, hoverColor: hoverColor)
      if !tab.isPinned, let value = tab.viewMode, strip?.actions?.setViewMode != nil {
        let buttons =
          mode
          ?? TabModeSwitchView { [weak self] side in
            guard let self else { return }
            self.strip?.actions?.setViewMode?(self.tabID, side)
          }
        if mode == nil {
          mode = buttons
          owner.addSubview(buttons)
          updateAccessibility(on: owner)
        }
        buttons.show(value, environment: environment, hoverColor: hoverColor)
      } else if let mode {
        mode.removeFromSuperview()
        self.mode = nil
        updateAccessibility(on: owner)
      }
    }

    func showClose(_ show: Bool, in owner: NSView) {
      guard (close != nil) != show else { return }
      if show {
        let button = closeButton
        button.show(title: tabTitle, id: tabID, hoverColor: hoverColor)
        close = button
        owner.addSubview(button)
      } else {
        close?.clearHover()
        close?.removeFromSuperview()
        close = nil
      }
      updateAccessibility(on: owner)
    }

    @objc private func closeTab() { strip?.actions?.close(tabID) }

    func hitTest(_ point: NSPoint) -> NSView? {
      close?.hitTest(point) ?? mode?.hitTest(point)
    }

    private func updateAccessibility(on owner: NSView) {
      owner.setAccessibilityChildren(([mode, close] as [NSView?]).compactMap { $0 })
    }
  }

  final class MacTabCloseButton: NSButton {
    var hoverChanged: ((Bool) -> Void)?
    private var displayedTitle: String?
    private var displayedID: String?
    private var hovered = false
    private var hoverColor = NSColor.clear
    private var hoverTracker: NativeHoverTracker?

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      image = NativeImage.symbol("xmark", pointSize: 10, weight: .bold)
      contentTintColor = .secondaryLabelColor
      toolTip = TabCloseButton.help
      setAccessibilityHelp(TabCloseButton.help)
      hoverTracker = onHover { [weak self] inside in self?.setHovered(inside) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(title: String, id: String, hoverColor: NSColor) {
      if displayedTitle != title {
        displayedTitle = title
        setAccessibilityLabel(TabCloseButton.label(title))
      }
      if displayedID != id {
        displayedID = id
        setAccessibilityIdentifier(TabCloseButton.identifier(id))
      }
      if self.hoverColor != hoverColor {
        self.hoverColor = hoverColor
        if hovered { needsDisplay = true }
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      let local = convert(point, from: unsafe superview)
      return hypot(local.x - bounds.midX, local.y - bounds.midY) <= bounds.width / 2 ? hit : nil
    }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        hoverColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
      super.draw(dirtyRect)
    }

    func clearHover() { setHovered(false) }

    private func setHovered(_ value: Bool) {
      guard value != hovered else { return }
      hovered = value
      needsDisplay = true
      hoverChanged?(value)
    }
  }

  // MARK: - TabHoverCard.Card & TitlebarMenuClickView

  extension TabHoverCard {
    /// A pointer preview. Its tab exposes the same information to VoiceOver.
    final class Card: NativeLayoutView {
      private let material = NativeBlurSurface(style: .popover, cornerRadius: 8)
      private let icon = NativeIcon()
      private let labels = MacTabHoverLabels()
      private var symbol: String?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override var acceptsFirstResponder: Bool { false }

      init(details: TabHoverDetails) {
        super.init(frame: .zero)
        material.effectView.layer?.borderWidth = 1
        addSubview(material)
        addSubview(icon)
        addSubview(labels)
        setAccessibilityChildren([])
        applyBorder()
        show(details)
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorder()
        labels.needsDisplay = true
      }

      private func applyBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          material.effectView.layer?.borderColor = NSColor.separatorColor.cgColor
        }
      }

      func show(_ details: TabHoverDetails) {
        if symbol != details.symbol {
          symbol = details.symbol
          icon.image = NSImage(systemSymbolName: details.symbol, accessibilityDescription: nil)
        }
        labels.show([details.title, details.context] + details.details)
      }

      func fit(in availableWidth: CGFloat) {
        let inset: CGFloat = 14
        let width = max(0, min(284, availableWidth))
        let textWidth = max(0, width - 2 * inset)
        let symbolWidth = min(16, textWidth)
        let rtl = isLayoutRightToLeft
        let size = labels.measure(width: textWidth, symbolWidth: symbolWidth, rtl: rtl)
        labels.place(x: inset, y: inset, width: size.width, height: size.height)
        icon.place(
          x: rtl ? width - inset - symbolWidth : inset, y: inset, width: symbolWidth,
          height: symbolWidth)
        let cardSize = CGSize(width: width, height: size.height + 2 * inset)
        if frame.size != cardSize { setFrameSize(cardSize) }
        material.place(in: bounds.insetBy(dx: 4, dy: 4))
      }

      override func arrange(in rect: CGRect) {}
    }
  }

  final class MacTabHoverLabels: NSView {
    private struct Line {
      var value: NSAttributedString
      var frame = CGRect.zero
      var measuredWidth: CGFloat?
      var height: CGFloat = 0
    }

    private var lines: [Line] = []
    private var paragraph = NSParagraphStyle.default
    private let styles: [NSFont.TextStyle] = [.headline, .subheadline, .caption1]

    override var isFlipped: Bool { true }
    @objc var drawnText: String { lines.map { $0.value.string }.joined(separator: "\n") }
    var titleFrame: CGRect { lines.first?.frame ?? .zero }

    func show(_ strings: [String]) {
      while lines.count > strings.count { setNeedsDisplay(lines.removeLast().frame) }
      for (index, string) in strings.enumerated() {
        if index < lines.count, lines[index].value.string == string { continue }
        let font = NSFont.preferredFont(forTextStyle: styles[min(index, styles.count - 1)])
        let color: NSColor = index < 2 ? .labelColor : .secondaryLabelColor
        let value = NSAttributedString(
          string: string,
          attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        if index == lines.count {
          lines.append(Line(value: value))
        } else {
          setNeedsDisplay(lines[index].frame)
          lines[index].value = value
          lines[index].measuredWidth = nil
        }
      }
    }

    func measure(width: CGFloat, symbolWidth: CGFloat, rtl: Bool) -> CGSize {
      let alignment: NSTextAlignment = rtl ? .right : .left
      if paragraph.alignment != alignment {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        paragraph = style
        for index in lines.indices {
          let text = NSMutableAttributedString(attributedString: lines[index].value)
          text.addAttribute(
            .paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
          lines[index].value = text
          lines[index].measuredWidth = nil
        }
        needsDisplay = true
      }
      var top: CGFloat = 0
      for index in lines.indices {
        let leading = index == 0 ? min(width, symbolWidth + 6) : 0
        let available = width - leading
        if lines[index].measuredWidth != available {
          let measured = lines[index].value.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
          lines[index].height = ceil(measured.height)
          lines[index].measuredWidth = available
        }
        let height = max(index == 0 ? symbolWidth : 0, lines[index].height)
        let rect = CGRect(x: rtl ? 0 : leading, y: top, width: available, height: height)
        if lines[index].frame != rect {
          setNeedsDisplay(lines[index].frame)
          lines[index].frame = rect
          setNeedsDisplay(rect)
        }
        top += height + 4
      }
      return CGSize(width: width, height: max(0, top - 4))
    }

    override func draw(_ dirtyRect: NSRect) {
      for line in lines where line.frame.intersects(dirtyRect) {
        line.value.draw(with: line.frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }
    }
  }

  /// Shows a menu for a secondary click inside its visible frame. It takes no clicks itself.
  final class TitlebarMenuClickView: NSView {
    var makeMenu: (@MainActor () -> NSMenu)?
    var menuAtPoint: ((NSPoint) -> (@MainActor () -> NSMenu)?)?
    /// Shows the menu at a point of this view. Replaced in tests, which have no menu tracking.
    var present: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
      menu.popUp(positioning: nil, at: point, in: view)
    }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard unsafe window != nil else { return }
      let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
      monitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        // coverage:off the monitor sees only real clicks; the tab menu flow
        self?.takes(event) == true ? nil : event
        // coverage:on
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    func menuBuilder(at point: NSPoint) -> (@MainActor () -> NSMenu)? {
      menuAtPoint?(point) ?? makeMenu
    }

    /// Shows the menu when `event` is a secondary click on this view.
    func takes(_ event: NSEvent) -> Bool {
      guard let window = unsafe window, event.window === window,
        !isHiddenOrHasHiddenAncestor
      else { return false }
      let point = convert(event.locationInWindow, from: nil)
      guard
        Self.isMenuClick(
          isRightButton: event.type == .rightMouseDown, modifiers: event.modifierFlags,
          isInside: visibleRect.contains(point)), let makeMenu = menuBuilder(at: point)
      else { return false }
      // After the monitor returns: the menu tracks the mouse in a loop of its own.
      Task { @MainActor [weak self] in
        guard let self else { return }
        present(makeMenu(), point, self)
      }
      return true
    }

    /// A right click, or a Control-click, inside the view.
    static func isMenuClick(
      isRightButton: Bool, modifiers: NSEvent.ModifierFlags, isInside: Bool
    ) -> Bool {
      isInside && (isRightButton || modifiers.contains(.control))
    }
  }
#endif
