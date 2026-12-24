import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - AgentGraphView

/// Cross-platform agent spawn graph with shared card drawing, connectors, and zoom controls.
final class AgentGraphView: NativeLayoutView {
  private let zoomHost: AgentGraphScrollHost
  private let zoomSurface = NativeBlurSurface(style: .popover, cornerRadius: Theme.Radius.small)
  private let zoomStack = NativeStack()
  private var zoomButtons: [ContentAction] = []
  private var state: AgentTreeState
  private var open: (@MainActor (String) -> Void)?
  private var zoom: CGFloat = 1
  private var context: NativeViewContext

  init(_ source: AgentTreeGraph, in context: NativeViewContext) {
    state = source.state
    open = source.openOtherAgent
    self.context = context
    zoomHost = AgentGraphScrollHost()
    super.init(frame: .zero)
    addSubview(zoomHost)
    zoomSurface.content = zoomStack
    addSubview(zoomSurface)
    configureAccessibility(label: "Agents graph", role: .group, isElement: true)
    #if os(iOS)
      accessibilityContainerType = .semanticGroup
    #endif
    addZoom("Zoom in", "plus.magnifyingglass", AgentGraphGeometry.Zoom.larger)
    addZoom("Zoom out", "minus.magnifyingglass", AgentGraphGeometry.Zoom.smaller)
    addZoom("Actual size", "1.magnifyingglass") { _ in 1 }
    show(source, in: context)
  }

  private func addZoom(
    _ title: String, _ symbol: String, _ adjust: @escaping (CGFloat) -> CGFloat
  ) {
    let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context) { [weak self] in
      guard let self else { return }
      self.zoom = adjust(self.zoomHost.currentZoom)
      self.zoomHost.setZoom(self.zoom, state: self.state, open: self.open, environment: self.context)
    }
    #if os(macOS)
      button.contentTintColor = .secondaryLabelColor
    #else
      button.tintColor = .secondaryLabel
    #endif
    zoomButtons.append(button)
    #if os(macOS)
      let side: CGFloat = 28
    #else
      let side: CGFloat = 44
    #endif
    zoomStack.append(button, fixed: side)
  }

  func show(_ source: AgentTreeGraph, in context: NativeViewContext) {
    state = source.state
    open = source.openOtherAgent
    self.context = context
    for button in zoomButtons { button.isEnabled = context.isEnabled }
    zoomHost.show(state, zoom: zoom, open: open, environment: context)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    zoomHost.place(in: rect)
    let inset = Theme.Spacing.small
    #if os(macOS)
      let side: CGFloat = 28
      let safe = rect
      let left = context.isRightToLeft
    #else
      let side: CGFloat = 44
      let safe = rect.inset(by: safeAreaInsets)
      let left = effectiveUserInterfaceLayoutDirection == .rightToLeft
    #endif
    let height = side * 3
    zoomSurface.place(
      x: left ? safe.minX + inset : safe.maxX - side - inset,
      y: safe.maxY - height - inset, width: side, height: height)
  }
}

// MARK: - Platform Scroll Host

#if os(macOS)
  private final class AgentGraphScrollHost: NSScrollView {
    let canvas = AgentGraphCanvasView()
    var currentZoom: CGFloat { canvas.zoom }

    init() {
      super.init(frame: .zero)
      drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = canvas
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      canvas.show(state, zoom: zoom, open: open, environment: environment)
      canvas.updateVisibleActivity(in: documentVisibleRect)
    }

    func setZoom(
      _ zoom: CGFloat, state: AgentTreeState, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      show(state, zoom: zoom, open: open, environment: environment)
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      canvas.updateVisibleActivity(in: documentVisibleRect)
    }
  }
#else
  private final class AgentGraphScrollHost: NativeLayoutView, UIScrollViewDelegate {
    let scroll = UIScrollView()
    let canvas = AgentGraphCanvasView()
    var currentZoom: CGFloat { scroll.zoomScale }

    override init(frame: CGRect) {
      super.init(frame: frame)
      scroll.delegate = self
      scroll.minimumZoomScale = AgentGraphGeometry.Zoom.minimum
      scroll.maximumZoomScale = AgentGraphGeometry.Zoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(canvas)
      addSubview(scroll)
      canvas.revealCard = { [weak self] card in
        guard let self else { return }
        scroll.scrollRectToVisible(card.convert(card.bounds, to: scroll), animated: false)
      }
    }

    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      canvas.show(state, zoom: scroll.zoomScale, open: open, environment: environment)
      syncCanvasSize()
      updateVisible()
    }

    func setZoom(
      _ zoom: CGFloat, state: AgentTreeState, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      scroll.setZoomScale(zoom, animated: false)
      syncCanvasSize()
      updateVisible()
    }

    override func arrange(in rect: CGRect) {
      scroll.place(in: rect)
      updateVisible()
    }

    private func syncCanvasSize() {
      let base = canvas.geometry.size
      canvas.bounds.size = base
      let scaled = CGSize(width: base.width * scroll.zoomScale, height: base.height * scroll.zoomScale)
      canvas.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
      scroll.contentSize = scaled
    }

    private func updateVisible() {
      let viewport = scroll.convert(scroll.bounds, to: canvas).intersection(canvas.bounds)
      if !viewport.isNull { canvas.updateVisibleActivity(in: viewport) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { updateVisible() }
  }
#endif

// MARK: - AgentGraphCanvasView

/// Renders connector edges over `CGContext` and hosts reusable ``AgentGraphButton`` cards.
final class AgentGraphCanvasView: NativeLayoutView {
  private var nodes: [AgentTreeNode] = []
  private var cards: [String: AgentGraphButton] = [:]
  private var animating: [AgentGraphButton] = []
  private(set) var geometry = AgentGraphGeometry([])
  private(set) var zoom: CGFloat = 0
  private var currentID: String?
  private var style: AgentGraphCardStyle?
  private var open: (@MainActor (String) -> Void)?
  #if os(iOS)
    var revealCard: ((AgentGraphButton) -> Void)?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
    #endif
  }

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
    #if os(macOS)
      if zoom != self.zoom || topologyChanged {
        self.zoom = zoom
        setFrameSize(NSSize(width: geometry.size.width * zoom, height: geometry.size.height * zoom))
        setBoundsSize(geometry.size)
      }
    #else
      self.zoom = zoom
    #endif
    if changed || currentID != state.currentID || style != nextStyle || canOpen != (open != nil) {
      let redrawEdges =
        topologyChanged
        || !nodes.elementsEqual(state.nodes) { ($0.activity == .working) == ($1.activity == .working) }
      nodes = state.nodes
      currentID = state.currentID
      style = nextStyle
      updateCards(state, style: nextStyle)
      if redrawEdges { setNeedsRedraw() }
    }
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
        button.onActivate = { [weak self] id in self?.open?(id) }
        #if os(iOS)
          button.reveal = { [weak self, weak button] in
            if let button { self?.revealCard?(button) }
          }
        #endif
        addSubview(button)
      }
      button.place(in: frame)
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

  func updateVisibleActivity(in visible: CGRect) {
    for button in animating { button.setSpinning(visible.intersects(button.frame)) }
  }

  override func arrange(in rect: CGRect) {
    // Card frames are laid out in unscaled canvas coordinates by `placeCards(_:)`.
  }

  override func draw(_ dirtyRect: CGRect) {
    #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
    #endif
    geometry.drawEdges(
      in: context, dirtyRect: dirtyRect, nodes: nodes, color: NativeColor.secondaryLabel.cgColor)
  }
}

// MARK: - AgentGraphButton

/// Reusable graph node card drawn over `CGContext` on both macOS and iOS.
final class AgentGraphButton: ContentButton {
  private(set) var node: AgentTreeNode?
  private var current = false
  private var style: AgentGraphCardStyle?
  private var identity: NativeImage?
  private var tile: NativeImage?
  private var spinner: NativeSpinner?
  var onActivate: ((String) -> Void)?
  #if os(iOS)
    var reveal: (() -> Void)?
  #endif

  private static var captionFont: NativeFont { .systemFont(ofSize: 10) }
  private static var nameFont: NativeFont { .systemFont(ofSize: 13, weight: .medium) }
  private static var costFont: NativeFont { .monospacedDigit(size: 10, weight: .regular) }
  private static let textStyle: NSParagraphStyle = {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    return paragraph
  }()

  var showsActivity: Bool { node?.activity == .working || node?.activity == .launching }

  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      title = ""
      isBordered = false
      setButtonType(.momentaryPushIn)
      target = self
      action = #selector(activate)
    #else
      isOpaque = false
      backgroundColor = .clear
      addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
    #endif
    configureAccessibility(role: .button, isElement: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
        identity = NativeImage.symbol(node.role.systemImage, pointSize: 14, tint: .secondaryLabel)
      }
    }
    if self.node?.activity != node.activity || self.style != style {
      tile = NativeImage.symbol(
        node.activity.tileSymbol, pointSize: 10, weight: .bold, tint: style.cell.tint(node.activity))
    }
    self.node = node
    self.current = current
    self.style = style
    isEnabled = canOpen
    setToolTip("\(node.name): \(node.statusHelp)")
    configureAccessibility(
      id: "agent-graph.\(node.id)", label: node.accessibilityLabel,
      value: node.rowAccessibilityValue, help: node.statusHelp, selected: current)
    if !showsActivity { setSpinning(false) }
    setNeedsRedraw()
  }

  private func directed(_ rect: CGRect) -> CGRect {
    guard isLayoutRightToLeft else { return rect }
    return CGRect(
      x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
  }

  private var tileFrame: CGRect {
    CGRect(x: bounds.maxX - Theme.Spacing.small - 18, y: titleY, width: 18, height: 18)
  }

  private var titleY: CGFloat {
    let lines = (node?.preview == nil ? 0 : 1) + (node?.isSettled == false ? 1 : 0)
    return ((bounds.height - 18 - CGFloat(lines) * 14) / 2).rounded(.down)
  }

  func setSpinning(_ active: Bool) {
    if active, spinner == nil {
      let view = NativeSpinner(size: .mini, spinning: true)
      view.configureAccessibility(isElement: false)
      #if os(iOS)
        view.isUserInteractionEnabled = false
      #endif
      addSubview(view)
      spinner = view
    } else if !active, let spinner {
      spinner.isSpinning = false
      spinner.removeFromSuperview()
      self.spinner = nil
    }
    if let spinner { spinner.place(in: directed(tileFrame).insetBy(dx: 2, dy: 2)) }
  }

  @objc private func activate() {
    if !current, let id = node?.id { onActivate?(id) }
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { isEnabled }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      scrollToVisible(bounds)
      return true
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }
  #else
    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      reveal?()
    }
  #endif

  override func draw(_ dirtyRect: CGRect) {
    #if os(macOS)
      guard let node, let style, let context = NSGraphicsContext.current?.cgContext else { return }
      let fill: NativeColor = isHighlighted ? .controlBackgroundColor : .windowBackgroundColor
    #else
      guard let node, let style, let context = UIGraphicsGetCurrentContext() else { return }
      let fill: NativeColor = isHighlighted ? .secondarySystemBackground : .systemBackground
    #endif
    let borderWidth: CGFloat = current ? 2 : 1
    let rect = bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2)
    let outline = unsafe CGPath(
      roundedRect: rect, cornerWidth: Theme.Radius.small, cornerHeight: Theme.Radius.small,
      transform: nil)
    context.addPath(outline)
    context.setFillColor(fill.cgColor)
    context.setStrokeColor(style.outline(node.activity).cgColor)
    context.setLineWidth(borderWidth)
    context.drawPath(using: .fillStroke)

    let tileRect = directed(tileFrame)
    let tilePath = unsafe CGPath(roundedRect: tileRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
    context.addPath(tilePath)
    context.setFillColor(style.cell.tint(node.activity).withAlphaComponent(0.15).cgColor)
    context.fillPath()
    if !showsActivity { drawImage(tile, in: tileRect.insetBy(dx: 4, dy: 4)) }
    drawImage(
      identity, in: directed(CGRect(x: Theme.Spacing.small, y: titleY + 1, width: 16, height: 16)))
    drawLabels(node)
  }

  private func drawLabels(_ node: AgentTreeNode) {
    let inset = Theme.Spacing.small
    let titleX = inset + 16 + Theme.Spacing.extraSmall
    var end = tileFrame.minX - Theme.Spacing.extraSmall
    if let cost = node.costLabel {
      let width = min(end - titleX, ceil(cost.size(withAttributes: [.font: Self.costFont]).width))
      drawText(
        cost, at: CGRect(x: end - width, y: titleY + 2, width: width, height: 16),
        font: Self.costFont)
      end -= width + Theme.Spacing.extraSmall
    }
    drawText(
      node.name, at: CGRect(x: titleX, y: titleY, width: max(0, end - titleX), height: 18),
      font: Self.nameFont, color: .primaryLabel)
    var line = CGRect(x: inset, y: titleY + 19, width: bounds.width - 2 * inset, height: 14)
    if let preview = node.preview {
      drawText(preview, at: line, font: Self.captionFont)
      line.origin.y += 14
    }
    if !node.isSettled { drawText(node.statusLabel, at: line, font: Self.captionFont) }
  }

  private func drawText(
    _ string: String, at frame: CGRect, font: NativeFont, color: NativeColor = .secondaryLabel
  ) {
    #if os(macOS)
      let ink: NativeColor = isEnabled ? color : .disabledControlTextColor
    #else
      let ink: NativeColor = isEnabled ? color : .tertiaryLabel
    #endif
    string.draw(
      in: directed(frame),
      withAttributes: [.font: font, .foregroundColor: ink, .paragraphStyle: Self.textStyle])
  }

  private func drawImage(_ image: NativeImage?, in rect: CGRect) {
    guard let image else { return }
    #if os(macOS)
      image.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5,
        respectFlipped: true, hints: nil)
    #else
      image.draw(in: rect, blendMode: .normal, alpha: isEnabled ? 1 : 0.5)
    #endif
  }
}

// MARK: - AgentTreeRowView

private final class AgentOpenButton: ContentButton {
  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  #endif
}

/// Cross-platform row cell for the Agents tree list.
final class AgentTreeRowView: NativeLayoutView {
  private let highlight = NativeView(frame: .zero)
  private let fold = ContentButton(frame: .zero)
  private let button = AgentOpenButton(frame: .zero)
  private let statusTile = NativeView(frame: .zero)
  private let statusIcon = NativeIcon()
  private let identity = NativeIcon()
  private let title = NativeLabel(lines: 1)
  private let preview = NativeLabel(secondary: true, lines: 1)
  private let model = NativeLabel(secondary: true, lines: 1)
  private let cost = NativeLabel(secondary: true, lines: 1)
  private let spinner = NativeSpinner(size: .mini, spinning: false)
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

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(highlight)
    #if os(macOS)
      for control in [fold, button] as [NSButton] {
        control.title = ""
        control.isBordered = false
        control.target = self
      }
      fold.action = #selector(toggleChildren)
      fold.imagePosition = .imageOnly
      fold.contentTintColor = .secondaryLabelColor
      button.action = #selector(openChat)
    #else
      highlight.isUserInteractionEnabled = false
      fold.tintColor = .secondaryLabel
      fold.addTarget(self, action: #selector(toggleChildren), for: .primaryActionTriggered)
      button.addTarget(self, action: #selector(openChat), for: .primaryActionTriggered)
    #endif
    addSubview(fold)
    addSubview(button)
    statusTile.addSubview(statusIcon)
    for element in [identity, statusTile, statusIcon, spinner, title, preview, model, cost]
      as [NativeView]
    {
      element.configureAccessibility(isElement: false)
      #if os(iOS)
        element.isUserInteractionEnabled = false
      #endif
    }
    for element in [identity, statusTile, title, preview, model, cost, spinner] as [NativeView] {
      button.addSubview(element)
    }
    preview.font = .systemFont(ofSize: 11)
    model.font = .monospaced(size: 10, weight: .regular)
    cost.font = .monospacedDigit(size: 10, weight: .regular)
  }

  func show(
    _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
    style: AgentTreeCellStyle
  ) {
    let next = Presentation(
      node: node, current: current, collapsed: collapsed, canOpen: canOpen, style: style)
    guard displayed != next else { return }
    displayed = next
    let root = node.depth == 0
    title.value = node.name
    #if os(macOS)
      let nameSize = NSFont.systemFontSize
    #else
      let nameSize: CGFloat = 15
    #endif
    title.font = .systemFont(ofSize: nameSize, weight: root ? .semibold : .regular)
    preview.value = node.preview ?? ""
    preview.isHidden = node.preview == nil
    model.value = node.routedModel ?? ""
    model.setToolTip(node.routedModelHelp)
    cost.value = node.costLabel ?? ""
    cost.setToolTip(node.costHelp)
    updateIcons(node, style: style)
    fold.isHidden = !node.canFold
    let foldSymbol = NativeImage.symbol(
      collapsed ? "chevron.right" : "chevron.down", pointSize: 9, weight: .semibold,
      tint: .secondaryLabel)
    #if os(macOS)
      fold.image = foldSymbol
    #else
      fold.setImage(foldSymbol, for: .normal)
    #endif
    fold.configureAccessibility(
      id: "agents.fold-\(node.id)", label: node.foldLabel(collapsed: collapsed))
    button.isEnabled = canOpen
    button.configureAccessibility(
      id: node.rowIdentifier, label: node.accessibilityLabel, value: node.rowAccessibilityValue,
      selected: current)
    button.setToolTip(
      [current ? "This chat" : "Open \(node.name)", node.statusHelp, node.routedModelHelp,
       node.accessibleCost].compactMap { $0 }.joined(separator: "\n"))
    highlight.isHidden = !current
    if current { highlight.setSurface(background: .quaternaryFill, cornerRadius: 5) }
    setOpacity(node.isSettled && !current ? 0.6 : 1)
    requestLayout()
  }

  private func updateIcons(_ node: AgentTreeNode, style: AgentTreeCellStyle) {
    let root = node.depth == 0
    if let harness = node.knownHarness {
      identity.image = AgentHarnessImageKey(
        identifier: harness.identifier, scheme: style.scheme, scale: style.scale
      ).image()
      #if os(macOS)
        identity.contentTintColor = nil
      #else
        identity.tintColor = nil
      #endif
    } else {
      identity.show(symbol: node.role.systemImage, pointSize: 14, tintColor: .secondaryLabel)
    }
    statusTile.isHidden = root
    let tint = style.tint(node.activity)
    statusTile.setSurface(background: tint.withAlphaComponent(0.15), cornerRadius: 6)
    let spins = node.showsActivitySpinner
    statusIcon.isHidden = spins
    if !spins {
      statusIcon.image = NativeImage.symbol(
        node.activity.tileSymbol, pointSize: 10, weight: .bold, tint: tint)
    }
    statusTile.setToolTip(node.statusHelp)
    spinner.isHidden = !spins
    spinner.isSpinning = spins
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let hasPreview = displayed?.node.preview != nil
    #if os(macOS)
      let height: CGFloat = hasPreview ? 46 : 30
    #else
      let height: CGFloat = hasPreview ? 56 : 44
    #endif
    return CGSize(width: limit.width ?? bounds.width, height: height)
  }

  override func arrange(in rect: CGRect) {
    guard let displayed else { return }
    highlight.place(in: rect.insetBy(dx: 2, dy: 1))
    let node = displayed.node
    let root = node.depth == 0
    #if os(macOS)
      let foldWidth: CGFloat = 14
      let foldGap: CGFloat = 18
    #else
      let foldWidth: CGFloat = 32
      let foldGap: CGFloat = 34
    #endif
    let indent = min(rect.width / 2, 8 + CGFloat(max(0, node.depth - 1)) * Theme.Spacing.large)
    let start = indent + (root ? 0 : foldGap)
    fold.place(x: indent, y: floor((rect.height - 22) / 2), width: foldWidth, height: 22)
    button.place(x: start, y: 0, width: max(0, rect.width - start - 6), height: rect.height)
    let nameStart: CGFloat = root ? 20 : 48
    let width = button.bounds.width
    let hasPreview = !preview.isHidden
    let top = hasPreview ? 5 : max(0, floor((rect.height - 20) / 2))
    statusTile.place(x: 0, y: top, width: 22, height: 22)
    statusIcon.place(x: 4, y: 4, width: 14, height: 14)
    identity.place(x: nameStart - 20, y: top + 2, width: 16, height: 16)
    let costWidth = min(cost.lineWidth, width * 0.25)
    let costX = width - (node.costLabel == nil ? 0 : costWidth)
    cost.place(x: costX, y: top + 2, width: width - costX, height: 16)
    let modelEnd = max(0, costX - (node.costLabel == nil ? 0 : 4))
    let modelWidth = node.routedModel == nil ? 0 : min(model.lineWidth, width * 0.36)
    let modelX = max(0, modelEnd - modelWidth)
    model.place(x: modelX, y: top + 2, width: modelWidth, height: 16)
    let titleWidth = max(0, modelX - nameStart - (modelWidth == 0 ? 0 : 4))
    let spinnerWidth: CGFloat = root && !spinner.isHidden ? 16 : 0
    title.place(x: nameStart, y: top, width: max(0, titleWidth - spinnerWidth), height: 20)
    let spinnerX = root ? nameStart + min(title.frame.width, title.lineWidth) + 2 : 5
    spinner.place(x: spinnerX, y: top + 5, width: 12, height: 12)
    let previewX: CGFloat = root ? 0 : 28
    preview.place(x: previewX, y: top + 20, width: max(0, width - previewX), height: 16)
  }

  @objc private func openChat() {
    if let displayed, !displayed.current { open?(displayed.node.id) }
  }

  @objc private func toggleChildren() {
    if let displayed { toggle?(displayed.node.id) }
  }
}

// MARK: - AgentTreeNoticeRowView

final class AgentTreeNoticeRowView: NativeLayoutView {
  private let icon = NativeIcon(symbol: "exclamationmark.triangle", pointSize: 13)
  let label = NativeLabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .preferredFont(forTextStyle: .caption1)
    addSubview(icon)
    addSubview(label)
  }

  func show(_ message: String, isError: Bool, color: NativeColor) {
    icon.isHidden = !isError
    if isError { icon.show(symbol: "exclamationmark.triangle", pointSize: 13, tintColor: color) }
    label.value = message
    label.textColor = color
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let leading: CGFloat = icon.isHidden ? 10 : 30
    let height = max(28, label.height(for: max(1, width - leading - 10)) + 12)
    return CGSize(width: width, height: ceil(height))
  }

  override func arrange(in rect: CGRect) {
    let leading: CGFloat = icon.isHidden ? 10 : 30
    if !icon.isHidden {
      icon.place(x: 10, y: floor((rect.height - 14) / 2), width: 14, height: 14)
    }
    let available = max(1, rect.width - leading - 10)
    let height = label.height(for: available)
    label.place(x: leading, y: floor((rect.height - height) / 2), width: available, height: height)
  }
}
