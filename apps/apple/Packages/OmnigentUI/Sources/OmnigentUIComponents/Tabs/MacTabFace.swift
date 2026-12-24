#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  /// The passive face of a strip tab. The enclosing tab owns clicks, focus, menus and dragging.
  struct MacTabFace: NativeControlConfiguration, Equatable {
    let tab: TabItemState
    let selected: Bool
    let shown: Bool
    let showsIcon: Bool
    let marks: TabFaceMarks

    typealias Coordinator = Void
    typealias Control = MacTabFaceView
    func makeControl(context: Context) -> MacTabFaceView { MacTabFaceView() }

    func refresh(_ view: MacTabFaceView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacTabFaceView, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width ?? Theme.Control.icon, height: TabMetrics.height)
    }
  }

  final class MacTabFaceView: NSView {
    private let title = NSTextField(labelWithString: "")
    private let icon = MacTabFaceIcon()
    private var audio: NSImageView?
    private let mark = MacTabStatusViews()
    private var statusWidth: CGFloat { mark.width }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      title.lineBreakMode = .byTruncatingTail
      title.usesSingleLineMode = true
      title.maximumNumberOfLines = 1
      for child in [icon, title, mark.image] {
        addSubview(child)
        child.setAccessibilityElement(false)
      }
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ face: MacTabFace, environment: NativeViewContext) {
      icon.isHidden = !face.showsIcon
      if face.showsIcon { icon.show(face.tab, selected: face.selected, environment: environment) }
      title.isHidden = face.tab.isPinned
      if !face.tab.isPinned {
        if title.stringValue != face.tab.displayTitle { title.stringValue = face.tab.displayTitle }
        let font = NSFont.systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
          weight: face.selected || face.shown ? .medium : .regular)
        if title.font != font { title.font = font }
        title.textColor = face.selected ? .labelColor : .secondaryLabelColor
      }
      if audio == nil, face.marks.audio {
        let speaker = NSImageView()
        speaker.image = Self.symbol("speaker.wave.2.fill", size: 10)
        speaker.contentTintColor = .secondaryLabelColor
        speaker.setAccessibilityElement(false)
        addSubview(speaker)
        audio = speaker
      }
      audio?.isHidden = !face.marks.audio
      mark.show(face.marks.status, in: self, environment: environment)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let spacing = Theme.Spacing.small - 2
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ offset: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? bounds.width - offset - width : offset,
          y: ((bounds.height - height) / 2).rounded(),
          width: width, height: height)
      }
      var leading: CGFloat = 0
      var trailing = bounds.width
      if !icon.isHidden {
        let size = Theme.Control.icon
        icon.frame = slot(0, width: size, height: size)
        leading += size + spacing
      }
      if statusWidth > 0 {
        trailing -= statusWidth
        let statusSlot = slot(trailing, width: statusWidth, height: statusWidth)
        mark.layout(in: statusSlot)
      }
      if let audio, !audio.isHidden {
        if statusWidth > 0 { trailing -= Theme.Spacing.extraSmall }
        trailing -= 13
        audio.frame = slot(trailing, width: 13, height: 13)
      }
      if !title.isHidden {
        if statusWidth > 0 || audio?.isHidden == false { trailing -= spacing }
        title.frame = slot(
          leading, width: max(0, trailing - leading),
          height: title.intrinsicContentSize.height)
      }
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage?
    {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

  }

  // MARK: - MacTabFaceIcon

  /// Keeps the decoded favicon when a tab changes its status, focus, or hover state.
  final class MacTabFaceIcon: NSView {
    private let symbol = NSImageView()
    private struct Marks {
      let pinned = NSView()
      let profile = NSView()
      let agent = NSImageView()

      init(in icon: NSView) {
        for child in [pinned, agent, profile] {
          icon.addSubview(child)
          child.setAccessibilityElement(false)
          child.wantsLayer = true
        }
        pinned.layer?.cornerRadius = 3
        profile.layer?.cornerRadius = 3
        profile.layer?.borderWidth = 1
        agent.layer?.cornerRadius = 5.5
        agent.layer?.borderWidth = 0.5
      }
    }

    private var marks: Marks?
    private var data: Data?
    private var favicon: NSImage?
    private var lastKind: TabKind?
    private var lastControl: TabAgentControl?

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      symbol.imageScaling = .scaleProportionallyUpOrDown
      addSubview(symbol)
      symbol.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ tab: TabItemState, selected: Bool, environment: NativeViewContext) {
      let newIcon = data != tab.favicon
      if newIcon {
        data = tab.favicon
        favicon = data.flatMap(NSImage.init(data:))
      }
      if newIcon || lastKind != tab.kind {
        symbol.image =
          favicon ?? MacTabFaceView.symbol(tab.kind.systemImage, size: 12, weight: .medium)
        lastKind = tab.kind
      }
      symbol.contentTintColor =
        favicon == nil ? (selected ? .labelColor : .secondaryLabelColor) : nil
      let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
      if marks == nil, dot != nil || tab.profileColor != nil || tab.agentControl != nil {
        marks = Marks(in: self)
        needsLayout = true
      }
      guard let marks else { return }
      let surface = ThemeColor.surface.resolve(in: environment).cgColor
      marks.pinned.isHidden = dot == nil
      marks.pinned.layer?.backgroundColor =
        dot?.resolve(in: environment).cgColor
      marks.profile.isHidden = tab.profileColor == nil
      marks.profile.layer?.backgroundColor = tab.profileColor?.resolved(in: environment).cgColor
      marks.profile.layer?.borderColor = surface
      marks.agent.isHidden = tab.agentControl == nil
      if let control = tab.agentControl {
        if control != lastControl {
          marks.agent.image = MacTabFaceView.symbol(control.badgeSymbol, size: 7, weight: .bold)
        }
        marks.agent.contentTintColor = control == .active ? .white : .secondaryLabelColor
        marks.agent.layer?.backgroundColor =
          control == .active
          ? NativeColor.systemAccent.resolved(in: environment).cgColor : surface
        marks.agent.layer?.borderColor = NSColor.separatorColor.cgColor
      }
      lastControl = tab.agentControl
    }

    override func layout() {
      super.layout()
      symbol.frame = bounds
      guard let marks else { return }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      marks.pinned.frame = NSRect(
        x: rtl ? -3 : bounds.maxX - 3, y: bounds.maxY - 4, width: 6, height: 6)
      marks.profile.frame = NSRect(x: rtl ? -3 : bounds.maxX - 3, y: -2, width: 6, height: 6)
      marks.agent.frame = NSRect(
        x: rtl ? bounds.maxX - 7 : -4, y: bounds.maxY - 8, width: 11, height: 11)
    }
  }

  // MARK: - MacTabInlineControls

  @MainActor
  final class MacTabInlineControls: NSObject {
    private(set) var mode: MacTabModeButtons?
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

    func update(
      tab: TabItemState, environment: NativeViewContext, in owner: NSView
    ) {
      tabID = tab.id
      tabTitle = tab.displayTitle
      hoverColor = ThemeColor.hover.resolve(in: environment)
      close?.show(title: tabTitle, id: tabID, hoverColor: hoverColor)
      if !tab.isPinned, let value = tab.viewMode, strip?.actions?.setViewMode != nil {
        let buttons: MacTabModeButtons
        if let mode {
          buttons = mode
        } else {
          buttons = MacTabModeButtons { [weak self] side in
            guard let self else { return }
            self.strip?.actions?.setViewMode?(self.tabID, side)
          }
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

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      image = MacTabFaceView.symbol("xmark", size: 10, weight: .bold)
      contentTintColor = .secondaryLabelColor
      toolTip = TabCloseButton.help
      setAccessibilityHelp(TabCloseButton.help)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self
        ))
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
      let radius = bounds.width / 2
      return hypot(local.x - bounds.midX, local.y - bounds.midY) <= radius ? hit : nil
    }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        hoverColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
      super.draw(dirtyRect)
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      clearHover()
    }

    func clearHover() { setHovered(false) }

    private func setHovered(_ value: Bool) {
      guard value != hovered else { return }
      hovered = value
      needsDisplay = true
      hoverChanged?(value)
    }
  }

  // MARK: - MacTabModeButtons

  final class MacTabModeButtons: NSView {
    private let chat = NSButton()
    private let terminal = NSButton()
    private let pill = CALayer()
    private var selected: SessionViewMode?
    private var accent = NSColor.clear
    private var background = NSColor.clear
    private let choose: (SessionViewMode) -> Void

    init(choose: @escaping (SessionViewMode) -> Void) {
      self.choose = choose
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = TabViewModeSwitch.radius + 1
      layer?.cornerCurve = .continuous
      pill.cornerCurve = .continuous
      pill.cornerRadius = TabViewModeSwitch.radius
      pill.borderWidth = 1
      layer?.addSublayer(pill)
      configure(chat, side: .chat)
      configure(terminal, side: .terminal)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel(TabViewModeSwitch.label)
      setAccessibilityIdentifier(TabViewModeSwitch.groupIdentifier)
      setAccessibilityChildren([chat, terminal])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure(_ button: NSButton, side: SessionViewMode) {
      button.title = ""
      button.isBordered = false
      button.wantsLayer = true
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(chooseSide(_:))
      button.toolTip = TabViewModeSwitch.help(side)
      button.setAccessibilityHelp(button.toolTip)
      button.setAccessibilityLabel(side.title)
      button.setAccessibilityIdentifier(TabViewModeSwitch.identifier(side))
      addSubview(button)
    }

    func show(_ mode: SessionViewMode, environment: NativeViewContext, hoverColor: NSColor) {
      let tint = environment.controlAccent
      let selectionChanged = selected != mode
      let tintChanged = tint != accent
      if hoverColor != background {
        background = hoverColor
        layer?.backgroundColor = hoverColor.cgColor
      }
      guard selectionChanged || tintChanged else { return }
      let animated =
        selected != nil && selectionChanged && Theme.Motion.isEnabled
        && !environment.accessibilityReduceMotion
      selected = mode
      accent = tint
      for (button, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
        let chosen = mode == side
        if selectionChanged {
          button.image = MacTabFaceView.symbol(
            side.systemImage, size: 12, weight: chosen ? .semibold : .regular)
          button.setAccessibilitySelected(chosen)
          button.setAccessibilityValue(chosen ? TabViewModeSwitch.shown : "")
        }
        button.contentTintColor = chosen ? .labelColor : .secondaryLabelColor
      }
      if tintChanged {
        pill.backgroundColor = tint.withAlphaComponent(0.24).cgColor
        pill.borderColor = tint.withAlphaComponent(0.40).cgColor
      }
      if selectionChanged { positionPill(animated: animated) }
    }

    @objc private func chooseSide(_ sender: NSButton) {
      choose(sender === chat ? .chat : .terminal)
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      chat.frame = Self.frame(for: .chat, in: bounds, rightToLeft: rtl)
      terminal.frame = Self.frame(for: .terminal, in: bounds, rightToLeft: rtl)
      positionPill(animated: false)
    }

    static func frame(for side: SessionViewMode, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
      let size = TabViewModeSwitch.side
      let leading = (side == .chat) != rightToLeft
      return CGRect(
        x: leading ? bounds.minX + 1 : bounds.maxX - size.width - 1,
        y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func positionPill(animated: Bool) {
      guard let selected else { return }
      let frame = selected == .chat ? chat.frame : terminal.frame
      guard !frame.isEmpty && pill.frame != frame else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(!animated)
      CATransaction.setAnimationDuration(0.16)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
      pill.frame = frame
      CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }

  // MARK: - MacTabStatusViews

  /// Native tab activity marks shared by strip faces and overview items.
  final class MacTabStatusViews {
    let image = NSImageView()
    private var spinner: NSProgressIndicator?
    private var live: LoopingLayerHost?
    private(set) var width: CGFloat = 0
    private var lastMark: TabStatus?

    private func showActivity(_ mark: TabStatus, in parent: NSView, environment: NativeViewContext)
    {
      if mark == .terminalActivity {
        let host = live ?? LoopingLayerHost()
        if live == nil {
          parent.addSubview(host)
          live = host
        }
        let shape = LoopingShape.dot(diameter: 7)
        host.configure(
          shape: shape, motion: .fade(low: 0.3, duration: 0.7),
          colors: LoopingColors(Theme.running, for: shape, in: environment),
          isAnimating: !environment.accessibilityReduceMotion && environment.appearsActive
            && environment.windowIsActive)
      } else if let live {
        live.removeFromSuperview()
        self.live = nil
      }
      let spinning = mark == .running || mark == .loading
      if spinning && spinner == nil {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.isDisplayedWhenStopped = false
        parent.addSubview(indicator)
        indicator.startAnimation(nil)
        spinner = indicator
      } else if !spinning, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    func show(_ mark: TabStatus, in parent: NSView, environment: NativeViewContext) {
      showActivity(mark, in: parent, environment: environment)
      image.isHidden = spinner != nil || mark == .terminalActivity || mark == .none
      switch mark {
      case .needsYou:
        if lastMark != mark {
          image.image = MacTabFaceView.symbol("hand.raised.fill", size: 11)
        }
        image.contentTintColor = Theme.attention.resolve(in: environment)
        width = 12
      case .unread:
        if lastMark != mark { image.image = Self.dot }
        image.contentTintColor = Theme.unread.resolve(in: environment)
        width = 12
      case .failed, .exited:
        if lastMark != mark {
          image.image = MacTabFaceView.symbol(
            mark == .failed ? "exclamationmark.triangle.fill" : "stop.circle", size: 10)
        }
        image.contentTintColor =
          mark == .failed ? Theme.failure.resolve(in: environment) : .secondaryLabelColor
        width = 12
      case .running, .loading: width = 12
      case .terminalActivity: width = 12
      case .none: width = 0
      }
      lastMark = mark
    }

    func layout(in frame: NSRect) {
      image.frame = frame
      spinner?.frame = frame
      live?.frame = CGRect(x: frame.midX - 3.5, y: frame.midY - 3.5, width: 7, height: 7)
    }

    private static let dot: NSImage = {
      let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
      }
      image.isTemplate = true
      return image
    }()
  }
#endif
