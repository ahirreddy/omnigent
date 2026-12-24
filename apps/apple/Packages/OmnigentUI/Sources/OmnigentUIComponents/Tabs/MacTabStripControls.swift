#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  /// Native controls for the trailing edge of the workspace tab strip.
  struct MacTabStripControls {
    let overview: MacTabOverviewMenu
    let entries: (() -> [TabMenuEntry])?
    let arrange: (() -> Void)?

    private struct Item: Equatable {
      let view: NSView
      var width: CGFloat = WorkspaceToolbarIcon.side
      var height: CGFloat = WorkspaceToolbarIcon.side
    }

    final class Controls: NSView {
      private let overview = MacTabOverviewMenu.Button(frame: .zero, pullsDown: true)
      private lazy var newTab = Button()
      private lazy var launchers = MacNewTabMenu.makeButton()
      private lazy var pane = Button()
      private lazy var warning: NSImageView = {
        let view = NSImageView()
        view.image = NSImage(
          systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        view.setAccessibilityElement(true)
        view.setAccessibilityIdentifier("tab-issue")
        return view
      }()
      private var items: [Item] = []
      private var width: CGFloat = 0
      private var rightToLeft = false
      private var hoverColor = NSColor.clear
      private var hoverFrame = CGRect.zero

      override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        addTrackingArea(
          NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self))
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      override var intrinsicContentSize: NSSize {
        CGSize(width: width, height: WorkspaceToolbarIcon.side)
      }

      func show(_ controls: MacTabStripControls, in environment: NativeViewContext) {
        let model = controls.overview
        let locale = environment.locale
        overview.configure(model, locale: locale)
        var next: [Item] = []
        if let entries = controls.entries {
          MacNewTabMenu.update(launchers, entries: entries, locale: locale)
          next.append(Item(view: launchers))
        } else {
          newTab.show(
            symbol: "plus", label: String(localized: "New tab", locale: locale),
            help: String(localized: "New tab (Command-T)", locale: locale),
            id: "tab-new", run: model.actions.newTab)
          next.append(Item(view: newTab))
        }
        if let arrange = controls.arrange {
          pane.show(
            symbol: "rectangle.3.group", label: String(localized: "Layout", locale: locale),
            help: String(localized: "Arrange Panes", locale: locale), id: "arrange-panes",
            run: arrange)
          next.append(Item(view: pane))
        } else if let toggle = model.actions.toggleSplit {
          let label =
            model.state.split == nil
            ? String(localized: "Show Split View", locale: locale)
            : String(localized: "Hide Split View", locale: locale)
          pane.show(
            symbol: "rectangle.split.2x1", label: label, help: label, id: "tab-toggle-split",
            run: toggle)
          next.append(Item(view: pane))
        }
        next.append(Item(view: overview))
        if let issue = model.state.issue {
          warning.toolTip = issue
          warning.setAccessibilityLabel(issue)
          warning.contentTintColor = Theme.warning.resolve(in: environment)
          next.append(Item(view: warning, width: 16))
        }
        let rtl = environment.layoutDirection == .rightToLeft
        if rtl != rightToLeft {
          rightToLeft = rtl
          needsLayout = true
        }
        hoverColor = ThemeColor.hover.resolve(in: environment)
        install(next)
      }

      private func install(_ next: [Item]) {
        let views = next.map(\.view)
        guard items != next else { return }
        for item in items where !views.contains(item.view) { item.view.removeFromSuperview() }
        for view in views where unsafe view.superview !== self { addSubview(view) }
        items = next
        setAccessibilityChildren(views)
        width =
          next.reduce(0) { $0 + $1.width } + CGFloat(next.count - 1) * WorkspaceToolbarIcon.gap
        invalidateIntrinsicContentSize()
        needsLayout = true
        updateHover(.zero)
      }

      override func layout() {
        super.layout()
        var leading: CGFloat = 0
        for item in items {
          let width = item.width
          let height = item.height
          let rect = NSRect(
            x: rightToLeft ? bounds.width - leading - width : leading,
            y: (bounds.height - height) / 2,
            width: width, height: height)
          item.view.frame = item.view.frame(forAlignmentRect: rect)
          leading += width + WorkspaceToolbarIcon.gap
        }
      }

      override func mouseMoved(with event: NSEvent) { hover(at: event) }
      override func mouseEntered(with event: NSEvent) { hover(at: event) }
      override func mouseExited(with event: NSEvent) { updateHover(.zero) }

      private func hover(at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let active = items.first { item in
          let view = item.view
          return
            view !== overview && view is NSButton
            && view.alignmentRect(forFrame: view.frame).contains(point)
        }
        updateHover(active.map { $0.view.alignmentRect(forFrame: $0.view.frame) } ?? .zero)
      }

      private func updateHover(_ rect: CGRect) {
        if rect != hoverFrame {
          hoverFrame = rect
          needsDisplay = true
        }
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hoverFrame.isEmpty else { return }
        hoverColor.setFill()
        NSBezierPath(
          roundedRect: hoverFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
        ).fill()
      }
    }

    private final class Button: MacPressButton {
      private var run: (() -> Void)?
      private var symbol: String?

      override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

      override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AccessibleCell(textCell: "")
        isBordered = false
        imagePosition = .imageOnly
        WorkspaceToolbarIcon.style(self)
        target = self
        action = #selector(activate)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(symbol: String, label: String, help: String, id: String, run: @escaping () -> Void)
      {
        self.run = run
        if self.symbol != symbol {
          self.symbol = symbol
          image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        toolTip = help
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        setAccessibilityIdentifier(id)
        cell?.setAccessibilityIdentifier(id)
      }

      @objc private func activate() { run?() }
    }
  }

  // MARK: - MacTabScrollViewport

  /// Owns scrolling, sizing and active-tab reveal. Scroll events only update the clip's fade.
  final class MacTabScrollViewport: NSView {
    private let document = MacTabStripGroupView()
    private let scroll: NSScrollView?
    private let fade = MacTabOverflowFade(width: TabOverflowFade.width)
    private var activeID: String?
    private var reveal = true
    private var firstLayout = true
    private var reduceMotion = false

    override var isFlipped: Bool { true }

    init(pinned: Bool) {
      scroll = pinned ? nil : NSScrollView()
      super.init(frame: .zero)
      clipsToBounds = false
      document.viewport = self
      if let scroll {
        let clip = scroll.contentView
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
          self, selector: #selector(updateFade),
          name: NSView.boundsDidChangeNotification, object: clip)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        scroll.wantsLayer = true
        addSubview(scroll)
      } else {
        addSubview(document)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) {
      let selected = strip.tabs.first { $0.id == strip.activeID }?.id
      if selected != activeID { reveal = true }
      activeID = selected
      reduceMotion = environment.accessibilityReduceMotion
      if document.update(strip, environment: environment) || reveal { needsLayout = true }
    }

    override func layout() {
      super.layout()
      if let scroll, scroll.frame != bounds {
        if let active = document.buttons.first(where: { $0.tabID == activeID }),
          scroll.contentView.bounds.intersects(active.frame)
        {
          reveal = true
        }
        scroll.frame = bounds
      }
      let width = scroll?.contentSize.width ?? bounds.width
      guard width > 0 else { return }
      let frame = NSRect(
        x: 0, y: 0, width: document.measure(viewportWidth: width), height: bounds.height)
      if document.frame != frame { document.frame = frame }
      document.positionButtons()
      if let scroll, reveal {
        let clip = scroll.contentView
        let button = document.buttons.first { $0.tabID == activeID }
        let initial =
          document.userInterfaceLayoutDirection == .rightToLeft ? document.bounds.maxX - width : 0
        let current = firstLayout ? initial : clip.bounds.minX
        let target = Self.revealOrigin(
          current: current, viewport: width, content: document.bounds.width, button: button?.frame)
        let origin = NSPoint(x: target, y: clip.bounds.minY)
        if !firstLayout && !reduceMotion && windowIsVisible && clip.bounds.origin != origin {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            clip.animator().setBoundsOrigin(origin)
          }
        } else {
          clip.scroll(to: origin)
        }
      }
      firstLayout = false
      reveal = false
      updateFade()
    }

    private var windowIsVisible: Bool {
      guard let owner = unsafe window else { return false }
      return owner.isVisible
    }

    static func revealOrigin(current: CGFloat, viewport: CGFloat, content: CGFloat, button: NSRect?)
      -> CGFloat
    {
      let maximum = max(0, content - viewport)
      guard let button else { return min(max(0, current), maximum) }
      let origin = min(button.minX, max(current, button.maxX - viewport))
      return min(max(0, origin), maximum)
    }

    @objc private func updateFade() {
      if let scroll { fade.update(scroll) }
    }
  }

  /// Fades the scrollable edges without changing tab placement or hit testing.
  final class MacTabOverflowFade {
    private let width: CGFloat
    private let gradient = CAGradientLayer()
    private var shownEdges = TabOverflow()

    init(width: CGFloat) {
      self.width = width
      gradient.startPoint = CGPoint(x: 0, y: 0.5)
      gradient.endPoint = CGPoint(x: 1, y: 0.5)
    }

    func update(_ scroll: NSScrollView) {
      guard scroll.bounds.width > 0, let layer = scroll.layer, let document = scroll.documentView
      else { return }
      let visible = scroll.contentView.bounds
      let left = visible.minX > 1
      let right = visible.maxX < document.bounds.maxX - 1
      let edges = TabOverflow(leading: left, trailing: right)
      guard edges != shownEdges || gradient.frame != scroll.bounds else { return }
      shownEdges = edges
      guard left || right else {
        if layer.mask != nil { layer.mask = nil }
        return
      }
      let edge = min(0.5, width / scroll.bounds.width)
      let opaque = NSColor.black.cgColor
      let clear = NSColor.clear.cgColor
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      gradient.frame = scroll.bounds
      gradient.colors = [left ? clear : opaque, opaque, opaque, right ? clear : opaque]
      gradient.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
      if layer.mask !== gradient { layer.mask = gradient }
      CATransaction.commit()
    }
  }
#endif
