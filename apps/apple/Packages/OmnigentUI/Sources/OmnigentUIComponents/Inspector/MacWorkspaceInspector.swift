#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  struct MacInspectorSplit: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = InspectorSplitController
    let content: NSView

    func makeControl(context: Context) -> InspectorSplitController {
      let controller = InspectorSplitController()
      controller.install(content)
      return controller
    }

    func refresh(_ control: InspectorSplitController, context: Context) {
      control.main.content = content
    }
  }

  /// Hidden conversations keep the viewport used for their latest text layout.
  final class ConversationColumn: NativeSlot {
    // The split controller sets the column width, independently of its last viewport.
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    var hiddenTab = false {
      didSet { if oldValue != hiddenTab { requestLayout() } }
    }

    override func arrange(in rect: CGRect) {
      if !hiddenTab || content?.frame.isEmpty != false { super.arrange(in: rect) }
    }
  }

  /// AppKit also posts divider notifications during ordinary layout. Save only a user drag.
  private final class InspectorSplitView: NSSplitView {
    var didDrag: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
      let commit = didDrag
      let before = arrangedSubviews.last?.frame.width
      super.mouseDown(with: event)
      if before != arrangedSubviews.last?.frame.width { commit?() }
    }
  }

  final class InspectorSplitController: NSSplitViewController {
    let main = ConversationColumn(frame: .zero)
    let inspector = NativeLayoutView(frame: .zero)
    let sizing = InspectorWindowSize.Probe()
    private let relay = InspectorColumnRelay()
    private let divider = InspectorSplitView()
    private lazy var slide = SidebarSlide(
      self, mode: SidebarSlideMode.launchValue == .instant ? .instant : .prerendered,
      inspector: column)
    private static let initialWidth: CGFloat = 360
    private lazy var width = inspector.widthAnchor.constraint(equalToConstant: Self.initialWidth)
    private var session: String?
    private var collapse: NSKeyValueObservation?
    private var defaults: NativeDefaultsObservation?
    private var enabled = false
    private var column: NSSplitViewItem { splitViewItems[1] }

    func install(_ content: NSView) {
      splitView = divider
      splitView.isVertical = true
      splitView.dividerStyle = .thin
      splitView.wantsLayer = true
      main.wantsLayer = true
      inspector.wantsLayer = true
      let primary = NSViewController()
      primary.view = main
      main.content = content
      let mainItem = NSSplitViewItem(viewController: primary)
      mainItem.minimumThickness = 1
      let readable = main.widthAnchor.constraint(
        greaterThanOrEqualToConstant: UnmeasuredMinimum.column.width)
      readable.priority = .init(NSLayoutConstraint.Priority.required.rawValue - 1)
      readable.isActive = true
      addSplitViewItem(mainItem)
      let secondary = NSViewController()
      secondary.view = inspector
      // A standard split item lets the panel's own surface travel with its controls.
      let item = NSSplitViewItem(viewController: secondary)
      item.minimumThickness = 180
      item.maximumThickness = NSSplitViewItem.unspecifiedDimension
      item.canCollapse = true
      item.canCollapseFromWindowResize = false
      // The workspace owns window growth. This nested split stays inside the chat column.
      item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
      // Keep the preferred width through window resizes, below AppKit's divider drag priority.
      inspector.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      width.priority = .init(item.holdingPriority.rawValue + 1)
      width.isActive = true
      addSplitViewItem(item)
      collapse = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, change in
        guard let collapsed = change.newValue else { return }
        MainActor.assumeIsolated { self?.relay.report(!collapsed) }
      }
      readPreference()
      defaults = NativeDefaultsObservation(.standard) { [weak self] in
        self?.readPreference()
      }
    }

    override func splitView(
      _ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
      forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int
    ) -> NSRect {
      let area = super.splitView(
        splitView, effectiveRect: proposedEffectiveRect, forDrawnRect: drawnRect,
        ofDividerAt: dividerIndex)
      guard !area.isEmpty else { return area }
      return area.union(drawnRect.insetBy(dx: -5, dy: 0))
    }

    private func readPreference() {
      let next = UserDefaults.standard.bool(forKey: InterfacePreferences.widenWindowForInspectorKey)
      guard enabled != next else { return }
      enabled = next
      updateWindowSize()
    }

    var outgoingPanel: NSView? { slide.outgoingInspector }

    func stopSlide() { slide.finish() }

    private func centeredWidth(in context: NativeViewContext) -> CGFloat {
      let appearance = context.transcriptAppearance
      guard context.layoutWidth != .compact, appearance.contentWidth != .edgeToEdge else {
        return .infinity
      }
      let sides = TranscriptColumnInsets(
        layoutWidth: context.layoutWidth, hasHinge: context.hasDeviceHinge,
        cliPoints: appearance.isCLI ? CLIFontSize(context).points : nil)
      return appearance.contentWidth.maxWidth + sides.leading + sides.trailing
    }

    func setColumn(in host: InspectorChrome, visible: Bool, allowsSlide: Bool) {
      let model = host.model
      let id = model.state.header.id
      let choice = model.preferredWidth
      if choice != nil || session != id {
        let requested = choice?.value ?? Self.initialWidth
        if width.constant != requested { width.constant = requested }
      }
      divider.didDrag = { [weak self] in
        guard let self, session == id, !column.isCollapsed else { return }
        width.constant = inspector.frame.width
        choice?.value = width.constant
        updateWindowSize()
      }
      let presented = model.isPresented
      relay.hand(NativeValue(get: { visible }, set: { presented.value = $0 }))
      slide.setInspectorCollapsed(
        !relay.isPresented, animated: allowsSlide && session == id,
        centeredWidth: centeredWidth(in: host.context), panel: host.panel, in: host)
      session = allowsSlide ? id : nil
      relay.report(!column.isCollapsed)
      updateWindowSize()
    }

    private func updateWindowSize() {
      sizing.update(
        InspectorWindowSize(
          isPresented: !column.isCollapsed, width: width.constant, enabled: enabled))
    }
  }

  // MARK: - InspectorWindowSize

  /// Keeps a chat's width when its workspace opens, up to the screen's usable width.
  struct InspectorWindowSize: NativeControlConfiguration {
    var isPresented: Bool
    var width: CGFloat
    var enabled: Bool

    typealias Coordinator = Void
    typealias Control = Probe
    func makeControl(context: Context) -> Probe { Probe() }

    func refresh(_ view: Probe, context: Context) {
      view.update(self)
    }

    final class Probe: NSView {
      private var presentation: InspectorWindowSize?
      private var growth: (width: CGFloat, shift: CGFloat)?
      private var pending: Task<Void, Never>?

      override func viewWillMove(toWindow next: NSWindow?) {
        if let window = unsafe self.window, next !== window {
          NotificationCenter.default.removeObserver(self, name: nil, object: window)
          restore(window)
          growth = nil
        }
        super.viewWillMove(toWindow: next)
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = unsafe self.window else { return }
        for name in [NSWindow.didExitFullScreenNotification, NSWindow.didResizeNotification] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(windowRestored), name: name, object: window)
        }
        schedule()
      }

      func update(_ next: InspectorWindowSize) {
        presentation = next
        schedule()
      }

      @objc private func windowRestored() {
        if growth != nil, presentation?.isPresented == false { schedule() }
      }

      private var needsResize: Bool {
        guard let presentation else { return false }
        if !presentation.isPresented { return growth != nil }
        return presentation.enabled && presentation.width > 0 && growth == nil
      }

      private func schedule() {
        guard pending == nil, needsResize else { return }
        pending = Task { @MainActor [weak self] in
          guard let self else { return }
          self.pending = nil
          self.apply()
        }
      }

      private func apply() {
        guard needsResize, let window = unsafe self.window, let presentation else { return }
        guard presentation.isPresented else {
          restore(window)
          return
        }
        guard let area = window.screen?.visibleFrame, canResize(window) else { return }
        var frame = window.frame
        let extra = min(presentation.width.rounded(), area.width - frame.width)
        guard extra > 0 else { return }
        frame.size.width += extra
        let moved = frame.maxX > area.maxX ? max(area.minX, area.maxX - frame.width) : frame.minX
        growth = (extra, moved - frame.minX)
        frame.origin.x = moved
        window.setFrame(frame, display: true)
      }

      private func restore(_ window: NSWindow) {
        guard let growth, let area = window.screen?.visibleFrame, canResize(window) else { return }
        self.growth = nil
        var frame = window.frame
        let minWidth = max(
          window.minSize.width,
          window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).width
        )
        frame.size.width = max(minWidth, frame.width - growth.width)
        if growth.shift != 0 {
          frame.origin.x = max(area.minX, min(frame.minX - growth.shift, area.maxX - frame.width))
        }
        window.setFrame(frame, display: true)
      }

      private func canResize(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.resizable) && !window.styleMask.contains(.fullScreen)
          && !window.isZoomed
      }
    }
  }

  // MARK: - FullScreenEscape

  /// Takes Escape in this window while `isActive` (a file fills the window in full screen), so
  /// it leaves full screen wherever the user clicked last, as the web's file viewer does. An
  /// editable text view keeps its own Escape.
  enum FullScreenEscapeWatcher {
    final class WatcherView: NSView {
      /// The Escape key's virtual key code.
      static let escapeKeyCode: UInt16 = 53

      var isActive = false
      var exit: (@MainActor () -> Void)?
      private var monitor: Any?

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
        guard unsafe window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self, unsafe event.window === self.window,
            self.handle(
              keyCode: event.keyCode, modifiers: event.modifierFlags,
              responder: unsafe self.window?.firstResponder)
          else { return event }
          return nil
        }
      }

      func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }

      /// Leaves full screen for a bare Escape while active, unless an editable text view has
      /// the keyboard (a find field or an editor, whose Escape is its own).
      /// - Returns: Whether the key was used.
      func handle(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, responder: NSResponder?)
        -> Bool
      {
        guard isActive, let exit, Self.isBareEscape(keyCode: keyCode, modifiers: modifiers),
          !Self.isEditing(responder)
        else { return false }
        exit()
        return true
      }

      /// Escape with no modifier.
      static func isBareEscape(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == escapeKeyCode
          && modifiers.isDisjoint(with: [.shift, .command, .control, .option])
      }

      /// The keyboard is in editable text: a text view or a field's editor.
      static func isEditing(_ responder: NSResponder?) -> Bool {
        guard let textView = responder as? NSTextView else { return false }
        return textView.isEditable
      }
    }
  }
#endif
