#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  struct MacAgentGraph: NativeControlConfiguration {
    let state: AgentTreeState
    let zoom: CGFloat
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = AgentGraphScrollView
    func makeControl(context: Context) -> AgentGraphScrollView { AgentGraphScrollView() }

    func refresh(_ view: AgentGraphScrollView, context: Context) {
      view.graph.show(state, zoom: zoom, open: open, environment: context.environment)
    }
  }

  final class AgentGraphScrollView: NSScrollView {
    let graph = AgentGraphDocument()

    init() {
      super.init(frame: .zero)
      drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = graph
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      graph.updateVisibleActivity()
    }
  }

  final class AgentGraphDocument: NSView {
    private var nodes: [AgentTreeNode] = []
    private var cards: [String: AgentGraphButton] = [:]
    private var animating: [AgentGraphButton] = []
    private var geometry = AgentGraphGeometry([])
    private var zoom: CGFloat = 0
    private var currentID: String?
    private var style: AgentGraphCardStyle?
    private var open: (@MainActor (String) -> Void)?

    override var isFlipped: Bool { true }

    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      let nextStyle = AgentGraphCardStyle(environment)
      let canOpen = self.open != nil
      self.open = open
      let changed = nodes != state.nodes
      let topologyChanged = changed && !AgentGraphGeometry.sameTopology(nodes, state.nodes)
      if topologyChanged { placeCards(state.nodes) }
      if zoom != self.zoom || topologyChanged {
        self.zoom = zoom
        setFrameSize(NSSize(width: geometry.size.width * zoom, height: geometry.size.height * zoom))
        setBoundsSize(geometry.size)
      }
      if changed || currentID != state.currentID || style != nextStyle || canOpen != (open != nil) {
        let redrawEdges =
          topologyChanged
          || !nodes.elementsEqual(state.nodes) {
            ($0.activity == .working) == ($1.activity == .working)
          }
        nodes = state.nodes
        currentID = state.currentID
        style = nextStyle
        updateCards(state, style: nextStyle)
        if redrawEdges { needsDisplay = true }
      }
      updateVisibleActivity()
    }

    private func placeCards(_ nodes: [AgentTreeNode]) {
      geometry = AgentGraphGeometry(nodes)
      for (id, button) in cards where geometry.frames[id] == nil {
        button.removeFromSuperview()
        cards.removeValue(forKey: id)
      }
      for node in nodes {
        guard let frame = geometry.frames[node.id] else { continue }
        let button = cards[node.id] ?? AgentGraphButton()
        if cards[node.id] == nil {
          cards[node.id] = button
          button.target = self
          button.action = #selector(openAgent)
          addSubview(button)
        }
        button.frame = frame
      }
    }

    private func updateCards(_ state: AgentTreeState, style: AgentGraphCardStyle) {
      animating.removeAll(keepingCapacity: true)
      for node in state.nodes {
        guard let button = cards[node.id] else { continue }
        button.show(node, current: node.id == state.currentID, canOpen: open != nil, style: style)
        if button.showsActivity { animating.append(button) }
      }
    }

    func updateVisibleActivity() {
      let visible = visibleRect
      for button in animating { button.setSpinning(visible.intersects(button.frame)) }
    }

    @objc private func openAgent(_ sender: AgentGraphButton) {
      guard let id = sender.node?.id else { return }
      open?(id)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      geometry.drawEdges(
        in: context, dirtyRect: dirtyRect, nodes: nodes, color: NSColor.secondaryLabelColor.cgColor)
    }
  }

  // MARK: - AgentGraphButton

  final class AgentGraphButton: MacPressButton {
    private(set) var node: AgentTreeNode?
    private var current = false
    private var style: AgentGraphCardStyle?
    private var identity: NSImage?
    private var tile: NSImage?
    private var spinner: NSProgressIndicator?

    private static let caption = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize - 1)
    private static let nameFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let costFont = NSFont.monospacedDigitSystemFont(
      ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
    private static let textStyle: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return paragraph
    }()
    var showsActivity: Bool { node?.activity == .working || node?.activity == .launching }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ node: AgentTreeNode, current: Bool, canOpen: Bool, style: AgentGraphCardStyle) {
      guard
        self.node != node || self.current != current || isEnabled != canOpen || self.style != style
      else { return }
      if self.node?.role != node.role || self.node?.harness != node.harness || self.style != style {
        if let harness = node.knownHarness {
          identity = AgentHarnessImageKey(
            identifier: harness.identifier, scheme: style.cell.scheme, scale: style.cell.scale
          ).image()
        } else {
          identity = symbol(node.role.systemImage, color: .secondaryLabelColor)
        }
      }
      if self.node?.activity != node.activity || self.style != style {
        tile = symbol(node.activity.tileSymbol, color: style.cell.tint(node.activity))
      }
      self.node = node
      self.current = current
      self.style = style
      isEnabled = canOpen
      toolTip = "\(node.name): \(node.statusHelp)"
      setAccessibilityIdentifier("agent-graph.\(node.id)")
      setAccessibilityLabel(node.accessibilityLabel)
      setAccessibilityValue(node.rowAccessibilityValue)
      setAccessibilitySelected(current)
      if !showsActivity { setSpinning(false) }
      needsDisplay = true
    }

    private func symbol(_ name: String, color: NSColor) -> NSImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [color]))
    }

    private func directed(_ rect: NSRect) -> NSRect {
      guard userInterfaceLayoutDirection == .rightToLeft else { return rect }
      return NSRect(
        x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
    }

    private var tileFrame: NSRect {
      NSRect(x: bounds.maxX - Theme.Spacing.small - 18, y: titleY, width: 18, height: 18)
    }

    private var titleY: CGFloat {
      let lines = (node?.preview == nil ? 0 : 1) + (node?.isSettled == false ? 1 : 0)
      return ((bounds.height - 18 - CGFloat(lines) * 14) / 2).rounded(.down)
    }

    func setSpinning(_ active: Bool) {
      if active, spinner == nil {
        let view = NSProgressIndicator()
        view.style = .spinning
        view.controlSize = .mini
        view.setAccessibilityElement(false)
        addSubview(view)
        view.startAnimation(nil)
        spinner = view
      } else if !active, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
      if let spinner { spinner.frame = directed(tileFrame).insetBy(dx: 2, dy: 2) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      scrollToVisible(bounds)
      return true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let node, let style else { return }
      let borderWidth: CGFloat = current ? 2 : 1
      let rect = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
      let outline = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      (isHighlighted ? NSColor.controlBackgroundColor : NSColor.windowBackgroundColor).setFill()
      outline.fill()
      style.outline(node.activity).setStroke()
      outline.lineWidth = borderWidth
      outline.stroke()
      let tile = directed(tileFrame)
      style.cell.tint(node.activity).withAlphaComponent(0.15).setFill()
      NSBezierPath(roundedRect: tile, xRadius: 5, yRadius: 5).fill()
      if !showsActivity { draw(self.tile, in: tile.insetBy(dx: 4, dy: 4)) }
      draw(
        identity, in: directed(NSRect(x: Theme.Spacing.small, y: titleY + 1, width: 16, height: 16))
      )
      drawLabels(node)
    }

    private func drawLabels(_ node: AgentTreeNode) {
      let inset = Theme.Spacing.small
      let titleX = inset + 16 + Theme.Spacing.extraSmall
      var end = tileFrame.minX - Theme.Spacing.extraSmall
      if let cost = node.costLabel {
        let width = min(end - titleX, ceil(cost.size(withAttributes: [.font: Self.costFont]).width))
        text(
          cost, at: NSRect(x: end - width, y: titleY + 2, width: width, height: 16),
          font: Self.costFont)
        end -= width + Theme.Spacing.extraSmall
      }
      text(
        node.name, at: NSRect(x: titleX, y: titleY, width: max(0, end - titleX), height: 18),
        font: Self.nameFont, color: .labelColor)
      var line = NSRect(x: inset, y: titleY + 19, width: bounds.width - 2 * inset, height: 14)
      if let preview = node.preview {
        text(preview, at: line, font: Self.caption)
        line.origin.y += 14
      }
      if !node.isSettled { text(node.statusLabel, at: line, font: Self.caption) }
    }

    private func text(
      _ string: String, at frame: NSRect, font: NSFont, color: NSColor = .secondaryLabelColor
    ) {
      string.draw(
        in: directed(frame),
        withAttributes: [
          .font: font, .foregroundColor: isEnabled ? color : NSColor.disabledControlTextColor,
          .paragraphStyle: Self.textStyle,
        ])
    }

    private func draw(_ image: NSImage?, in rect: NSRect) {
      image?.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5,
        respectFlipped: true, hints: nil)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }
  }

  // MARK: - AgentTreeTableCell

  private final class AgentOpenButton: NSButton {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }

  final class AgentTreeTableCell: NSTableCellView {
    private let fold = NSButton()
    private let button = AgentOpenButton()
    private let status = NSImageView()
    private let identity = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "")
    private let model = NSTextField(labelWithString: "")
    private let cost = NSTextField(labelWithString: "")
    private var spinner: NSProgressIndicator?
    var open: ((String) -> Void)?
    var toggle: ((String) -> Void)?

    private struct Presentation: Equatable {
      let node: AgentTreeNode
      let current: Bool
      let collapsed: Bool
      let canOpen: Bool
      let style: AgentTreeCellStyle
    }
    private var displayed: Presentation?

    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      for control in [fold, button] {
        control.title = ""
        control.isBordered = false
        control.target = self
        addSubview(control)
      }
      fold.action = #selector(toggleChildren)
      fold.imagePosition = .imageOnly
      fold.contentTintColor = .secondaryLabelColor
      button.action = #selector(openChat)
      for element in [identity, status, title, preview, model, cost] {
        element.setAccessibilityElement(false)
        button.addSubview(element)
      }
      status.wantsLayer = true
      status.layer?.cornerRadius = 6
      status.imageScaling = .scaleNone
      for text in [title, preview, model, cost] {
        text.lineBreakMode = .byTruncatingTail
        text.maximumNumberOfLines = 1
      }
      for text in [preview, model, cost] { text.textColor = .secondaryLabelColor }
      preview.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      model.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
      cost.font = .monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
      style: AgentTreeCellStyle
    ) {
      let next = Presentation(
        node: node, current: current, collapsed: collapsed, canOpen: canOpen, style: style)
      guard displayed != next else { return }
      displayed = next
      let root = node.depth == 0
      title.stringValue = node.name
      title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: root ? .semibold : .regular)
      preview.stringValue = node.preview ?? ""
      preview.isHidden = node.preview == nil
      model.stringValue = node.routedModel ?? ""
      model.toolTip = node.routedModelHelp
      cost.stringValue = node.costLabel ?? ""
      cost.toolTip = node.costHelp
      updateIcons(node, style: style)
      fold.isHidden = !node.canFold
      fold.image = NSImage(
        systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
        accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
      fold.setAccessibilityLabel(node.foldLabel(collapsed: collapsed))
      fold.setAccessibilityIdentifier("agents.fold-\(node.id)")
      button.isEnabled = canOpen
      button.setAccessibilityIdentifier(node.rowIdentifier)
      button.setAccessibilityLabel(node.accessibilityLabel)
      button.setAccessibilityValue(node.rowAccessibilityValue)
      button.setAccessibilitySelected(current)
      button.toolTip = [
        current ? "This chat" : "Open \(node.name)", node.statusHelp, model.toolTip,
        node.accessibleCost,
      ].compactMap { $0 }.joined(separator: "\n")
      alphaValue = node.isSettled && !current ? 0.6 : 1
      needsDisplay = true
      needsLayout = true
    }

    private func updateIcons(_ node: AgentTreeNode, style: AgentTreeCellStyle) {
      let root = node.depth == 0
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.scheme, scale: style.scale
        ).image()
        identity.contentTintColor = nil
      } else {
        identity.image = NSImage(
          systemSymbolName: node.role.systemImage, accessibilityDescription: nil)
        identity.contentTintColor = .secondaryLabelColor
      }
      status.isHidden = root
      let tint = style.tint(node.activity)
      status.contentTintColor = tint
      status.layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
      let spins = node.showsActivitySpinner
      status.image =
        spins
        ? nil
        : NSImage(systemSymbolName: node.activity.tileSymbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
      status.toolTip = node.statusHelp
      setSpinning(spins)
    }

    private func setSpinning(_ spins: Bool) {
      if spins, spinner == nil {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.setAccessibilityElement(false)
        button.addSubview(indicator)
        indicator.startAnimation(nil)
        spinner = indicator
      } else if !spins, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    override func layout() {
      super.layout()
      guard let displayed else { return }
      let node = displayed.node
      let root = node.depth == 0
      let indent = min(bounds.width / 2, 8 + CGFloat(max(0, node.depth - 1)) * Theme.Spacing.large)
      let start = indent + (root ? 0 : 18)
      fold.frame = NSRect(x: indent, y: 3, width: 14, height: 22)
      button.frame = NSRect(
        x: start, y: 0, width: max(0, bounds.width - start - 6), height: bounds.height)
      let nameStart: CGFloat = root ? 20 : 48
      let width = button.bounds.width
      let hasPreview = !preview.isHidden
      let top = hasPreview ? 5 : max(0, (bounds.height - 20) / 2)
      status.frame = NSRect(x: 0, y: top, width: 22, height: 22)
      identity.frame = NSRect(x: nameStart - 20, y: top + 2, width: 16, height: 16)
      let costWidth = min(cost.intrinsicContentSize.width, width * 0.25)
      let costX = width - (node.costLabel == nil ? 0 : costWidth)
      cost.frame = NSRect(x: costX, y: top + 2, width: width - costX, height: 16)
      let modelEnd = max(0, costX - (node.costLabel == nil ? 0 : 4))
      let modelWidth =
        node.routedModel == nil ? 0 : min(model.intrinsicContentSize.width, width * 0.36)
      let modelX = max(0, modelEnd - modelWidth)
      model.frame = NSRect(x: modelX, y: top + 2, width: modelWidth, height: 16)
      let titleWidth = max(0, modelX - nameStart - (modelWidth == 0 ? 0 : 4))
      let spinnerWidth: CGFloat = root && spinner != nil ? 16 : 0
      title.frame = NSRect(
        x: nameStart, y: top, width: max(0, titleWidth - spinnerWidth), height: 20)
      let spinnerX =
        root ? nameStart + min(title.frame.width, title.intrinsicContentSize.width) + 2 : 5
      spinner?.frame = NSRect(x: spinnerX, y: top + 5, width: 12, height: 12)
      let previewX: CGFloat = root ? 0 : 28
      preview.frame = NSRect(x: previewX, y: top + 20, width: max(0, width - previewX), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if displayed?.current == true {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 5, yRadius: 5).fill()
      }
    }

    @objc private func openChat() {
      if let displayed, !displayed.current { open?(displayed.node.id) }
    }
    @objc private func toggleChildren() {
      if let displayed { toggle?(displayed.node.id) }
    }
  }
#endif
