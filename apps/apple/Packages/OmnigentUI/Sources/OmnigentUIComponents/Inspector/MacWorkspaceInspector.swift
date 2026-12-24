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

  // MARK: - MacWorkspaceInspectorHeader

  final class MacWorkspaceInspectorHeader: NSView {
    static let controlSize: CGFloat = 24
    private let tabs = MacInspectorTabControl()
    private let commands = MacInspectorCommandBar()
    private var documents: MacInspectorDocumentsScrollView?
    private let divider = NSBox()
    private let separator = NSBox()
    private var rightToLeft = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("inspector-tabs")
      setAccessibilityLabel(String(localized: "Workspace tabs"))
      addSubview(tabs)
      addSubview(commands)
      for line in [divider, separator] {
        line.boxType = .separator
        addSubview(line)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: Self.controlSize + 2 * Theme.Spacing.medium + 1)
    }

    private struct LayoutMetrics: Equatable {
      let tabWidth: CGFloat
      let commandWidth: CGFloat
      let hasOpenButton: Bool
      let minimumLabelWidth: CGFloat?
      let rightToLeft: Bool
    }

    private var layoutMetrics: LayoutMetrics {
      LayoutMetrics(
        tabWidth: tabs.preferredWidth, commandWidth: commands.intrinsicContentSize.width,
        hasOpenButton: commands.hasOpenButton, minimumLabelWidth: documents?.minimumLabelWidth,
        rightToLeft: rightToLeft)
    }

    func show(_ model: InspectorHeader, environment: NativeViewContext) {
      let previousMetrics = layoutMetrics
      rightToLeft = environment.isRightToLeft
      tabs.update(
        tabs: model.commands.panels, selected: model.selection, label: model.commands.label,
        select: model.commands.select, environment: environment)
      commands.show(
        model.commands, selection: model.selection, sections: model.sections,
        isMaximized: model.isMaximized, environment: environment)
      if let next = model.commands.documents, !next.tabs.isEmpty {
        let strip = documents ?? MacInspectorDocumentsScrollView()
        if documents == nil {
          addSubview(strip, positioned: .below, relativeTo: commands)
          documents = strip
        }
        strip.show(next, environment: environment)
      } else if let strip = documents {
        strip.removeFromSuperview()
        documents = nil
      }
      let files = model.commands.documents
      let label = model.heading ?? files?.tabs.first { $0.id == files?.selected }?.title
      if accessibilityValue() as? String != label { setAccessibilityValue(label) }
      if previousMetrics != layoutMetrics { needsLayout = true }
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small
      let gap = Theme.Spacing.extraSmall
      let width = max(0, bounds.width - 2 * inset)
      let commandWidth = commands.intrinsicContentSize.width
      let separatorWidth = documents != nil || commands.hasOpenButton ? 2 * inset + 1 : 0
      // With files open, narrow panels keep the file strip and put the tools in the picker.
      let compact = documents != nil && bounds.width < 400
      let fileSpace = documents.map { $0.minimumLabelWidth + gap } ?? 0
      let tabWidth =
        compact ? 0 : tabs.width(fitting: width - commandWidth - separatorWidth - fileSpace)
      let middle = tabWidth > 0 ? tabWidth + separatorWidth : 0
      let center = floor((bounds.height - 1) / 2)
      func slot(_ leading: CGFloat, _ span: CGFloat, height: CGFloat = Self.controlSize) -> NSRect {
        NSRect(
          x: inset + (rightToLeft ? width - leading - span : leading),
          y: center - height / 2, width: span, height: height)
      }

      if tabWidth == 0, !tabs.isHidden, let focused = unsafe window?.firstResponder as? NSView,
        focused.isDescendant(of: tabs)
      {
        commands.focusPicker()
      }
      tabs.isHidden = tabWidth == 0
      tabs.place(in: slot(0, tabWidth))
      separator.isHidden = tabWidth == 0 || separatorWidth == 0
      separator.place(in: slot(tabWidth + inset, 1, height: 14))
      let actionStart = documents == nil ? middle : max(0, width - commandWidth)
      documents?.place(in: slot(middle, max(0, actionStart - middle - gap)))
      commands.place(in: slot(actionStart, max(0, width - actionStart)))
      divider.place(in: NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
  }

  // MARK: - MacInspectorTabBar

  final class MacInspectorTabControl: NSView {
    private static let side = MacWorkspaceInspectorHeader.controlSize
    private static let compactSide: CGFloat = 22
    private var tabs: [InspectorTab] = []
    private var buttons: [InspectorTab: MacInspectorTabButton] = [:]
    private var selection: InspectorTab?
    private var select: ((InspectorTab) -> Void)?
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Right panel tab")
      setAccessibilityHelp("Switches the right panel")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var preferredWidth: CGFloat {
      max(
        0, CGFloat(tabs.count) * (Self.side + Theme.Spacing.extraSmall) - Theme.Spacing.extraSmall)
    }

    private func capacity(_ width: CGFloat) -> Int {
      let gap = Theme.Spacing.tiny
      return min(tabs.count, Int((max(0, width) + gap) / (Self.compactSide + gap)))
    }

    func width(fitting available: CGFloat) -> CGFloat {
      if available >= preferredWidth { return preferredWidth }
      let gap = Theme.Spacing.tiny
      return max(0, CGFloat(capacity(available)) * (Self.compactSide + gap) - gap)
    }

    func update(
      tabs next: [InspectorTab], selected: InspectorTab?, label: (InspectorTab) -> String,
      select: @escaping (InspectorTab) -> Void, environment: NativeViewContext
    ) {
      self.select = select
      let changedTabs = tabs != next
      let restoreFocus = changedTabs && replaceTabs(next)
      if changedTabs || selection != selected || rightToLeft != environment.isRightToLeft {
        rightToLeft = environment.isRightToLeft
        selection = selected
        needsLayout = true
      }
      let primary = ThemeColor.primary.resolve(in: environment)
      let secondary = ThemeColor.mutedText.resolve(in: environment)
      let fill = primary.applyingOpacity(
        environment.colorSchemeContrast == .increased ? 0.22 : 0.11)
      for tab in tabs {
        guard let button = buttons[tab] else { continue }
        let title = label(tab)
        if button.toolTip != title {
          button.toolTip = title
          button.setAccessibilityLabel(title)
        }
        button.show(selected: selected == tab, primary: primary, secondary: secondary, fill: fill)
      }
      if restoreFocus, let tab = selected ?? tabs.first, let replacement = buttons[tab] {
        _ = unsafe window?.makeFirstResponder(replacement)
      }
    }

    private func replaceTabs(_ next: [InspectorTab]) -> Bool {
      var restoreFocus = false
      let focused = unsafe window?.firstResponder
      for old in tabs where !next.contains(old) {
        if let button = buttons.removeValue(forKey: old) {
          if focused === button { restoreFocus = true }
          button.removeFromSuperview()
        }
      }
      tabs = next
      for tab in next where buttons[tab] == nil {
        let button = MacInspectorTabButton(frame: .zero)
        button.target = self
        button.action = #selector(activate(_:))
        button.isBordered = false
        button.title = tab.shortTitle
        button.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .regular)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityChildren([])
        button.setAccessibilityIdentifier("inspector-tab-\(tab.rawValue)")
        buttons[tab] = button
        addSubview(button)
      }
      return restoreFocus
    }

    @objc private func activate(_ sender: NSButton) {
      if let tab = tabs.first(where: { buttons[$0] === sender }) { select?(tab) }
    }

    override func layout() {
      super.layout()
      let compact = bounds.width < preferredWidth
      let side = compact ? Self.compactSide : Self.side
      let gap = compact ? Theme.Spacing.tiny : Theme.Spacing.extraSmall
      // Keep the active panel in the last slot when the others move into Select panel.
      var visible = Array(tabs.prefix(capacity(bounds.width)))
      if let selection, !visible.isEmpty, !visible.contains(selection) {
        visible[visible.count - 1] = selection
      }
      let focused = unsafe window?.firstResponder
      for (tab, button) in buttons {
        guard let index = visible.firstIndex(of: tab) else {
          if focused === button, let selection, let replacement = buttons[selection] {
            replacement.isHidden = false
            _ = unsafe window?.makeFirstResponder(replacement)
          }
          button.isHidden = true
          continue
        }
        button.isHidden = false
        let leading = CGFloat(index) * (side + gap)
        button.place(
          in: NSRect(
            x: rightToLeft ? bounds.width - side - leading : leading,
            y: (bounds.height - side) / 2, width: side, height: side))
      }
      setAccessibilityChildren(visible.compactMap { buttons[$0] })
    }
  }

  private final class MacInspectorTabButton: MacPressButton {
    private var primary = NSColor.labelColor
    private var secondary = NSColor.secondaryLabelColor
    private var fill = NSColor.clear
    private var selected = false
    private var hovered = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(selected: Bool, primary: NSColor, secondary: NSColor, fill: NSColor) {
      guard
        self.selected != selected || self.primary != primary || self.secondary != secondary
          || self.fill != fill
      else { return }
      self.selected = selected
      self.primary = primary
      self.secondary = secondary
      self.fill = fill
      setAccessibilitySelected(selected)
      updateFace()
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      updateFace()
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      updateFace()
    }

    private func updateFace() {
      contentTintColor = selected || hovered ? primary : secondary
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      if selected || hovered {
        (selected ? fill : fill.applyingOpacity(0.55)).setFill()
        drawFocusRingMask()
      }
      super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
  }

  // MARK: - MacInspectorTrailingControls

  final class MacInspectorCommandBar: NSView {
    private var open: MacInspectorPullDown.Button?
    private var picker: MacInspectorPullDown.Button?
    private var zoom: MacInspectorFullScreen.Button?
    private var rightToLeft = false
    private static let side = MacWorkspaceInspectorHeader.controlSize

    var hasOpenButton: Bool { open != nil }

    func focusPicker() {
      if let picker { _ = unsafe window?.makeFirstResponder(picker) }
    }

    private var controls: [NSButton] { [open, picker, zoom].compactMap { $0 } }

    func show(
      _ model: InspectorTrailingControls, selection: InspectorTab?,
      sections: [InspectorMenuSection],
      isMaximized: Bool,
      environment: NativeViewContext
    ) {
      let prior = controls
      let newDirection = environment.layoutDirection == .rightToLeft
      let opener =
        sections.isEmpty
        ? nil
        : MacInspectorPullDown(
          title: "Open new", symbol: "plus", id: "inspector-open-new",
          populate: { menu, _ in Self.append(sections, to: menu) })
      install(&open, face: opener, environment: environment)
      install(
        &picker, face: Self.picker(for: model, selection: selection), environment: environment)
      let fullscreen = model.maximized.map { binding in
        MacInspectorFullScreen(
          isMaximized: isMaximized, escapesDocument: model.documents?.selected != nil,
          toggle: { binding.wrappedValue.toggle() })
      }
      install(&zoom, face: fullscreen, environment: environment)
      if prior != controls || newDirection != rightToLeft {
        rightToLeft = newDirection
        invalidateIntrinsicContentSize()
        needsLayout = true
      }
    }

    private func install<Face: MacInspectorCommand>(
      _ button: inout Face.Button?, face: Face?, environment: NativeViewContext
    ) {
      guard let face else {
        button?.removeFromSuperview()
        button = nil
        return
      }
      let control = button ?? face.makeButton()
      if button == nil {
        addSubview(control)
        button = control
      }
      face.update(control, in: environment)
    }

    override var intrinsicContentSize: NSSize {
      let count = CGFloat(controls.count)
      return NSSize(
        width: count * Self.side + max(0, count - 1) * Theme.Spacing.extraSmall, height: Self.side)
    }

    override func layout() {
      super.layout()
      let trailingInset = max(0, bounds.width - intrinsicContentSize.width)
      for (index, button) in controls.enumerated() {
        let offset = CGFloat(index) * (Self.side + Theme.Spacing.extraSmall)
        let leading = button === open ? 0 : trailingInset + offset
        button.place(
          in: NSRect(
            x: rightToLeft ? bounds.width - Self.side - leading : leading, y: 0,
            width: Self.side, height: Self.side))
      }
    }

    private static func picker(for model: InspectorTrailingControls, selection: InspectorTab?)
      -> MacInspectorPullDown
    {
      MacInspectorPullDown(
        title: "Select panel", symbol: "chevron.down", id: "inspector-select-panel"
      ) { menu, locale in
        menu.addItem(.sectionHeader(title: String(localized: "Panels", locale: locale)))
        let firstPanel = menu.numberOfItems
        MacTabMenu.append(
          model.panels.map { panel in
            .action(
              .init(title: model.label(panel), symbol: panel.systemImage) { model.select(panel) })
          }, to: menu)
        if let selection, let index = model.panels.firstIndex(of: selection) {
          menu.item(at: firstPanel + index)?.state = .on
        }
        guard let documents = model.documents, !documents.tabs.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Open Files", locale: locale)))
        let start = menu.numberOfItems
        let select = documents.select
        MacTabMenu.append(
          documents.tabs.map { tab in .action(.init(title: tab.detail) { select(tab.id) }) },
          to: menu)
        if let index = documents.tabs.firstIndex(where: { $0.id == documents.selected }) {
          menu.item(at: start + index)?.state = .on
        }
      }
    }

    private static func append(_ sections: [InspectorMenuSection], to menu: NSMenu) {
      for (index, section) in sections.enumerated() {
        if index > 0 { menu.addItem(.separator()) }
        if let title = section.title { menu.addItem(.sectionHeader(title: title)) }
        MacTabMenu.append(
          section.items.map { item in
            .action(
              .init(
                title: item.title, symbol: item.systemImage, enabled: item.isEnabled,
                run: item.action))
          }, to: menu)
      }
    }

  }

  @MainActor private protocol MacInspectorCommand {
    associatedtype Button: NSButton
    func makeButton() -> Button
    func update(_ button: Button, in environment: NativeViewContext)
  }

  private struct MacInspectorPullDown: MacInspectorCommand {
    let title: String.LocalizationValue
    let symbol: String
    let id: String
    let populate: (NSMenu, Locale) -> Void

    func makeButton() -> Button {
      let button = Button(frame: .zero, pullsDown: true)
      button.configureTabMenuFace(symbol, size: NSFont.systemFontSize, weight: .regular, id: id)
      button.menu?.delegate = button
      return button
    }

    func update(_ button: Button, in environment: NativeViewContext) {
      let label = String(localized: title, locale: environment.locale)
      if button.toolTip != label {
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.cell?.setAccessibilityLabel(label)
      }
      button.contentTintColor = ThemeColor.mutedText.resolve(in: environment)
      let locale = environment.locale
      button.populate = { populate($0, locale) }
    }

    final class Button: NSPopUpButton, NSMenuDelegate {
      var populate: ((NSMenu) -> Void)? { didSet { needsItems = true } }
      private var needsItems = true

      func menuNeedsUpdate(_ menu: NSMenu) {
        guard needsItems, let populate else { return }
        needsItems = false
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        populate(menu)
      }
    }
  }

  private struct MacInspectorFullScreen: MacInspectorCommand {
    let isMaximized: Bool
    let escapesDocument: Bool
    let toggle: () -> Void

    func makeButton() -> Button {
      let button = Button()
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .regular)
      button.setAccessibilityIdentifier("inspector-full-screen")
      button.cell?.setAccessibilityIdentifier("inspector-full-screen")
      button.target = button
      button.action = #selector(Button.activate)
      return button
    }

    func update(_ button: Button, in environment: NativeViewContext) {
      button.toggle = toggle
      let title = String(
        localized: isMaximized ? "Exit full screen" : "Full screen",
        locale: environment.locale)
      let help =
        isMaximized && escapesDocument
        ? String(localized: "Exit full screen (Esc)", locale: environment.locale) : title
      if button.accessibilityLabel() != title {
        button.image = NSImage(
          systemSymbolName: isMaximized
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          accessibilityDescription: nil)
        button.setAccessibilityLabel(title)
        button.cell?.setAccessibilityLabel(title)
      }
      if button.toolTip != help {
        button.toolTip = help
        button.setAccessibilityHelp(help)
        button.cell?.setAccessibilityHelp(help)
      }
      button.contentTintColor = ThemeColor.mutedText.resolve(in: environment)
    }

    final class Button: NSButton {
      var toggle: (() -> Void)?
      @objc func activate() { toggle?() }
      override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return sendAction(action, to: target)
      }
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

  // MARK: - InspectorMenuButton

  final class InspectorMenuButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
  }
#endif
