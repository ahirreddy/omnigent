import CoreGraphics
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

nonisolated struct CanvasScroll: Equatable {
  var offset: CGPoint
  var content: CGSize
  var container: CGSize
  var visible: CGRect
}
nonisolated struct CanvasGeometry: Equatable {
  static let cardWidth: CGFloat = 280
  static let cardHeight: CGFloat = 132
  static let gridStep: CGFloat = 32
  static let margin: CGFloat = 64
  static let minZoom: CGFloat = 0.05
  static let maxZoom: CGFloat = 2.5
  static let zoomStep: CGFloat = 1.25
  static let maxDots: CGFloat = 60_000
  static let drawMargin: CGFloat = 400
  static let maxCoordinate = 1_000_000
  let origin: CGPoint
  let size: CGSize
  init(cards: [CanvasCard]) {
    guard let first = cards.first else {
      origin = CGPoint(x: -Self.margin, y: -Self.margin)
      size = CGSize(width: 2 * Self.margin, height: 2 * Self.margin)
      return
    }
    var (minX, minY, maxX, maxY) = (first.left, first.top, first.left, first.top)
    for card in cards {
      (minX, minY) = (min(minX, card.left), min(minY, card.top))
      (maxX, maxY) = (max(maxX, card.left), max(maxY, card.top))
    }
    origin = CGPoint(x: CGFloat(minX) - Self.margin, y: CGFloat(minY) - Self.margin)
    size = CGSize(
      width: CGFloat(maxX - minX) + Self.cardWidth + 2 * Self.margin,
      height: CGFloat(maxY - minY) + Self.cardHeight + 2 * Self.margin)
  }
  func offset(of card: CanvasCard) -> CGSize {
    CGSize(width: CGFloat(card.left) - origin.x, height: CGFloat(card.top) - origin.y)
  }
  func fitZoom(_ viewport: CGSize) -> CGFloat {
    guard viewport.width > 0, viewport.height > 0 else { return 1 }
    return Self.clamp(min(viewport.width / size.width, viewport.height / size.height, 1))
  }
  func isVisible(_ card: CanvasCard, zoom: CGFloat, in visible: CGRect) -> Bool {
    guard visible.width > 0, visible.height > 0 else { return true }
    let offset = offset(of: card)
    let frame = CGRect(
      x: offset.width * zoom, y: offset.height * zoom, width: Self.cardWidth * zoom,
      height: Self.cardHeight * zoom)
    return frame.intersects(visible.insetBy(dx: -Self.drawMargin, dy: -Self.drawMargin))
  }
  static func scrolled(_ visible: CGRect, from old: CGFloat, to new: CGFloat) -> CGPoint {
    let scale = old > 0 ? new / old : 1
    return CGPoint(
      x: max(0, visible.midX * scale - visible.width / 2),
      y: max(0, visible.midY * scale - visible.height / 2))
  }
  static func clamp(_ zoom: CGFloat) -> CGFloat { min(max(zoom, minZoom), maxZoom) }
  static func recentered(_ origin: CGPoint, from old: CGSize, to new: CGSize) -> CGPoint {
    CGPoint(
      x: max(0, origin.x - (new.width - old.width) / 2),
      y: max(0, origin.y - (new.height - old.height) / 2))
  }
  static func isUserScroll(from old: CanvasScroll, to new: CanvasScroll) -> Bool {
    guard old.content == new.content, old.container == new.container else { return false }
    let clamped = CGPoint(
      x: min(max(old.offset.x, 0), max(0, new.content.width - new.container.width)),
      y: min(max(old.offset.y, 0), max(0, new.content.height - new.container.height)))
    return abs(clamped.x - new.offset.x) > 0.5 || abs(clamped.y - new.offset.y) > 0.5
  }
  static func snapped(_ position: Int, by translation: CGFloat) -> Int {
    let bounded = min(max(moved(position, by: translation), -maxCoordinate), maxCoordinate)
    let step = Int(gridStep)
    return Int((Double(bounded) / Double(step) + 0.5).rounded(.down)) * step
  }
  static func snappedOffset(left: Int, top: Int, by translation: CGSize) -> CGSize {
    CGSize(
      width: CGFloat(snapped(left, by: translation.width)) - CGFloat(left),
      height: CGFloat(snapped(top, by: translation.height)) - CGFloat(top))
  }
  static func moved(_ position: Int, by translation: CGFloat) -> Int {
    guard translation.isFinite else { return position }
    let distance = Int(exactly: translation.rounded()) ?? (translation < 0 ? .min : .max)
    let (sum, overflowed) = position.addingReportingOverflow(distance)
    return overflowed ? (distance < 0 ? .min : .max) : sum
  }
  static func dotLattice(in size: CGSize) -> (columns: Int, rows: Int)? {
    let columns = (size.width / gridStep).rounded(.down) + 1
    let rows = (size.height / gridStep).rounded(.down) + 1
    guard columns >= 1, rows >= 1, columns * rows <= maxDots else { return nil }
    return (Int(columns), Int(rows))
  }
}
/// Spatial canvas displaying top-level sessions as draggable cards grouped by project board.
public struct CanvasView {
  let state: CanvasViewState
  let actions: CanvasActions
  let quickView: ((String) -> NativeView)?
  let projectActions: SidebarActions?
  /// Creates the canvas page with board tabs, interactive session cards, and optional quick view.
  public init(
    state: CanvasViewState, actions: CanvasActions, quickView: ((String) -> NativeView)? = nil,
    projectActions: SidebarActions? = nil
  ) {
    (self.state, self.actions, self.quickView, self.projectActions) = (
      state, actions, quickView, projectActions
    )
  }
  /// Creates the native board, including the optional session panel.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = CanvasPane(frame: .zero)
    update(page, in: context)
    return page
  }
  /// Applies a session update without recreating the user's view of each board.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? CanvasPane)?.show(self, in: context)
  }
}
private final class CanvasPane: NativeLayoutView {
  private let header = NativeSlot()
  private let tabs = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.gutter, vertical: Theme.Spacing.small),
    alignment: .center)
  private let (failure, board, main) = (NativeSlot(), NativeSlot(), NativeStack())
  private let panel = ProjectBoardQuickView()
  private var width = ProjectBoardQuickView.storedWidth()
  private var (panelID, awaitedProject): (String?, String?) = (nil, nil)
  private var previous: CanvasViewState?
  private var (hasProjectButton, context) = (false, NativeViewContext())
  private var model: CanvasView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let strip = NativeScrollPane(content: tabs, axis: .horizontal)
    strip.describeContent("Canvases")
    main.setViews([header, strip, failure, contentDivider()])
    main.append(board, share: 1)
    addSubview(main)
    addSubview(panel)
    panel.resize = { [weak self] delta in
      guard let self else { return }
      self.width = ProjectBoardQuickView.resizeWidth(
        self.width, delta: delta, rtl: self.context.isRightToLeft,
        containerWidth: self.bounds.width)
      self.requestLayout()
    }
  }
  func show(_ input: CanvasView, in context: NativeViewContext) {
    let styleChanged =
      self.context.isDark != context.isDark
      || self.context.dynamicTypeSize != context.dynamicTypeSize
      || self.context.isEnabled != context.isEnabled
    (self.context, model) = (context, input)
    let state = input.state
    if previous == nil || styleChanged { main.backdrop = ThemeBackdrop(.canvas, in: context) }
    if styleChanged || previous?.cards.count != state.cards.count
      || previous?.isRefreshing != state.isRefreshing
    {
      header.content = makeHeader(state)
    }
    let canCreate = input.projectActions?.createProject != nil
    let changed = previous?.boards != state.boards
    if changed || styleChanged || previous?.activeBoard != state.activeBoard
      || hasProjectButton != canCreate
    {
      hasProjectButton = canCreate
      refreshTabs(state)
    }
    if styleChanged || previous?.refreshError != state.refreshError {
      failure.content = state.refreshError.map { message in
        let warning = contentCaption(
          "Refresh failed: \(message)", symbol: "exclamationmark.triangle", in: context)
        return NativeStack(
          insets: .init(
            leading: Theme.Spacing.gutter, bottom: Theme.Spacing.small,
            trailing: Theme.Spacing.gutter), views: [warning]
        ).named("canvas-refresh-error")
      }
    }
    refreshBoard(input)
    refreshPanel(input)
    previous = state
    requestLayout()
    if changed, let name = awaitedProject, let board = state.boards.last(where: { $0.name == name })
    {
      awaitedProject = nil
      input.actions.selectBoard?(board.id)
    }
  }
  override func arrange(in rect: CGRect) {
    let split = rect.divided(
      atDistance: panel.isHidden ? 0 : min(width, max(0, rect.width - 120)),
      from: context.isRightToLeft ? .minXEdge : .maxXEdge)
    if !panel.isHidden { panel.place(in: split.slice) }
    main.place(in: split.remainder)
  }
  private func makeHeader(_ state: CanvasViewState) -> NativeView {
    let title = contentLabel("Canvas", font: context.font(.title2, weight: .semibold))
    title.configureAccessibility(role: .header)
    let count = state.cards.count == 1 ? "1 session" : "\(state.cards.count) sessions"
    let row = hRow(
      Theme.Spacing.small, [context.muted(count, style: .callout).named("canvas-count")])
    if state.isRefreshing {
      let spinner = inspectorSpinner(compact: true)
      spinner.describeContent("Loading sessions")
      row.append(spinner)
    }
    return vCol(
      Theme.Spacing.tiny,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.gutter, trailing: Theme.Spacing.gutter),
      [title, row])
  }
  private func refreshTabs(_ state: CanvasViewState) {
    tabs.reset()
    for item in state.boards {
      let selected = item.id == state.activeBoard
      let text = [item.icon, item.name].compactMap(\.self).joined(separator: " ")
      let label = contentLabel(
        text, font: context.font(.body), color: selected ? .primaryText : .secondaryText, lines: 1)
      let tab = vCol(
        0, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.tiny), [label])
      if selected {
        tab.backdrop = ThemeBackdrop(
          .card(tint: Theme.selection), in: context, radius: Theme.Radius.small)
      }
      let button = PressableContent(tab, label: item.name, in: context) { [weak self] in
        self?.model?.actions.selectBoard?(item.id)
      }
      button.button.explain(item.name)
      button.button.configureAccessibility(id: "canvas-board-\(item.id)", selected: selected)
      button.button.setSelectedState(selected)
      tabs.append(button, fixed: min(200, button.contentSizeThatFits().width))
    }
    if hasProjectButton {
      tabs.append(
        ContentAction("New project", symbol: "plus", iconOnly: true, in: context) { [weak self] in
          self?.makeProject()
        }.named("canvas-new-project"))
    }
  }
  private func makeProject() {
    guard var actions = model?.projectActions, let create = actions.createProject else { return }
    actions.createProject = { [weak self] name, icon, session in
      self?.awaitedProject = name
      create(name, icon, session)
    }
    let dialogs = ProjectDialogs(
      prompt: .local(.create(moving: nil)), name: .local(""), confirmingDelete: .local(nil),
      actions: actions)
    dialogs.present(in: context.setting(\.presentationAnchor, self))
  }
  private func refreshBoard(_ input: CanvasView) {
    if let error = input.state.loadError {
      board.content = contentErrorState(
        symbol: "exclamationmark.triangle", title: "Canvas could not load", message: error,
        in: context, retry: input.actions.retry
      ).named("canvas-load-error")
    } else if input.state.isLoading {
      let spinner = inspectorSpinner()
      spinner.describeContent("Loading Canvas")
      board.content = inspectorCentered(spinner)
    } else {
      board.reuse(
        { CanvasBoardSurface() }, { $0.show(input.state, actions: input.actions, in: context) })
    }
  }
  private func refreshPanel(_ input: CanvasView) {
    let id =
      input.actions.quickView == nil || input.quickView == nil ? nil : input.state.quickViewID
    if panelID != id {
      panelID = id
      panel.content.content = id.flatMap { input.quickView?($0) }
    }
    panel.isHidden = id == nil
    if let id {
      panel.show(
        title: input.state.cards.first { $0.id == id }?.title ?? "Session", in: context,
        open: { input.actions.open?(id) }, close: { input.actions.quickView?(nil) })
    }
  }
}
private final class CanvasCardView: NativeLayoutView {
  weak var board: CanvasBoardSurface?
  private(set) var card: CanvasCard?
  private let column = NativeStack(
    spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium))
  private var (link, style): (ContentAction?, Style?) = (nil, nil)
  private struct Style: Equatable {
    let selected: Bool
    let enabled: Bool
    let dark: Bool
    let accent: NativeColor
    let font: NativeFont
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(column)
    configureAccessibility(role: .button, isElement: true)
    installPlatformCard()
  }
  func show(_ card: CanvasCard, selected: Bool, in ctx: NativeViewContext) {
    let next = Style(
      selected: selected, enabled: ctx.isEnabled, dark: ctx.isDark, accent: ctx.controlAccent,
      font: ctx.font(.headline))
    guard self.card != card || style != next else { return }
    (self.card, style) = (card, next)
    column.backdrop = ThemeBackdrop(
      .card(stroke: selected ? .accent : .border), in: ctx, radius: Theme.Radius.medium)
    let label = contentLabel(card.title, font: next.font, lines: 1)
    label.explain(card.title)
    let title = NativeStack.iconRow(
      badge(card, in: ctx), label, spacing: Theme.Spacing.small, alignment: .center)
    var rows: [NativeView] = [
      title, ctx.muted(card.state.label), detail(card.workspace, symbol: "folder", in: ctx),
    ]
    if let branch = card.branch {
      rows.append(detail(branch, symbol: "arrow.triangle.branch", in: ctx))
    }
    link = card.pullRequest.map { makeLink($0, in: ctx) }
    if let link, let request = card.pullRequest {
      rows.append(link)
      setCustomAccessibilityActions([
        (
          request.accessibilityLabel,
          { @MainActor @Sendable [weak link] in
            guard let link else { return false }
            link.invoke()
            return true
          }
        )
      ])
    } else {
      setCustomAccessibilityActions([])
    }
    column.setViews(rows)
    configureAccessibility(
      id: "canvas-card-\(card.id)", label: "\(card.title). \(card.state.label). \(card.workspace)",
      role: .button, isElement: true, selected: selected)
    setSurface(
      border: selected ? next.accent : nil, borderWidth: selected ? 2 : 0,
      cornerRadius: Theme.Radius.medium)
  }
  private func makeLink(_ request: CanvasPullRequest, in ctx: NativeViewContext) -> ContentAction {
    let button = ContentAction(request.text, symbol: "arrow.triangle.pull", in: ctx) {
      [weak self] in
      if let url = self?.card?.pullRequest?.url { self?.board?.openLink(url) }
    }
    button.identify("canvas-card-pull-request")
    button.explain(request.tooltip)
    button.describeContent(request.accessibilityLabel)
    button.applyLinkStyle(
      title: request.text, font: ctx.font(.caption1, weight: .medium),
      color: Theme.link.resolve(in: ctx))
    return button
  }
  private func badge(_ card: CanvasCard, in ctx: NativeViewContext) -> NativeView {
    switch card.state {
    case .needsYou: NeedsYouCapsule(requests: card.requests).makeView(in: ctx)
    case .running: inspectorSpinner(compact: true)
    case .failed: contentIcon("exclamationmark.circle", color: Theme.failure.resolve(in: ctx))
    case .unread, .idle:
      SizedContent(
        ThemeBackdrop(
          .card(tint: card.state == .unread ? Theme.unread : Theme.secondary), in: ctx, radius: 4),
        width: 8, height: 8)
    }
  }
  private func detail(_ text: String, symbol: String, in ctx: NativeViewContext) -> NativeView {
    let size = ctx.font(.caption1).pointSize
    let label = contentLabel(text, font: .monospaced(size: size), color: .secondaryText, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    let row = NativeStack.iconRow(
      contentIcon(symbol, size: size), label, spacing: Theme.Spacing.extraSmall, alignment: .center)
    row.explain(text)
    return row
  }
  @objc private func selectCard() { if let card { board?.select(card.id) } }
  #if os(macOS)
    private var start: CGPoint?
    private func installPlatformCard() { focusRingType = .exterior }
    func position(at frame: CGRect, zoom: CGFloat) {
      let size = CGSize(width: CanvasGeometry.cardWidth, height: CanvasGeometry.cardHeight)
      place(in: frame)
      if bounds.size != size { setBoundsSize(size) }
    }
    override var acceptsFirstResponder: Bool { true }
    override func accessibilityPerformPress() -> Bool {
      selectCard()
      return true
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return if let link, hit === link || hit.isDescendant(of: link) { hit } else { self }
    }
    override func keyDown(with event: NSEvent) {
      if [36, 49, 76].contains(event.keyCode) { selectCard() } else { super.keyDown(with: event) }
    }
    override func mouseDown(with event: NSEvent) {
      focusKeyboard()
      start = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
      if let delta = movement(event), let card { board?.drag(card, delta: delta, ended: false) }
    }
    override func mouseUp(with event: NSEvent) {
      defer { start = nil }
      guard start != nil, let card else { return }
      if let delta = movement(event) {
        board?.drag(card, delta: delta, ended: true)
      } else if board?.dragging == card.id {
        board?.drag(card, delta: .zero, ended: true)
      } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
        selectCard()
      }
    }
    private func movement(_ event: NSEvent) -> CGSize? {
      guard let start else { return nil }
      let point = event.locationInWindow
      let delta = CGSize(width: point.x - start.x, height: start.y - point.y)
      return hypot(delta.width, delta.height) >= 3 ? delta : nil
    }
  #else
    private func installPlatformCard() {
      let tap = UITapGestureRecognizer(target: self, action: #selector(selectCard))
      tap.delegate = self
      addGestureRecognizer(tap)
    }
    func position(at frame: CGRect, zoom: CGFloat) {
      let size = CGSize(width: CanvasGeometry.cardWidth, height: CanvasGeometry.cardHeight)
      if bounds.size != size { bounds.size = size }
      let scale = CGAffineTransform(scaleX: zoom, y: zoom)
      if transform != scale { transform = scale }
      center = CGPoint(x: frame.midX, y: frame.midY)
    }
    override var canBecomeFocused: Bool { true }
    override func accessibilityActivate() -> Bool {
      selectCard()
      return true
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if presses.contains(where: {
        $0.type == .select || $0.key?.keyCode == .keyboardReturnOrEnter
          || $0.key?.keyCode == .keyboardSpacebar
      }) {
        selectCard()
      } else {
        super.pressesEnded(presses, with: event)
      }
    }
  #endif
}
#if os(iOS)
  extension CanvasCardView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    { link.map { touch.view?.isDescendant(of: $0) != true } ?? true }
  }
#endif
private final class CanvasBoardSurface: NativeLayoutView {
  private struct Viewport {
    let zoom: CGFloat
    let origin: CGPoint
  }
  private let grid = CanvasDotGrid(frame: .zero)
  private let scroll = CanvasScrollView(frame: .zero)
  private let (controls, create, empty) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var state: CanvasViewState?
  private var (actions, context) = (CanvasActions(), NativeViewContext())
  private var geometry = CanvasGeometry(cards: [])
  private var zoom: CGFloat = 1
  private var (followsFit, refit, updating) = (true, false, false)
  private var previous: CanvasScroll?
  private var viewports: [String: Viewport] = [:]
  private var destination: CGPoint?
  private var cards: [String: CanvasCardView] = [:]
  private var dragOffset = CGSize.zero
  private(set) var dragging: String?
  private var margin = CGPoint.zero
  override init(frame: CGRect) {
    super.init(frame: frame)
    scroll.board = self
    for child in [grid, scroll, empty, controls, create] as [NativeView] { addSubview(child) }
    identify("canvas")
  }
  func show(_ state: CanvasViewState, actions: CanvasActions, in context: NativeViewContext) {
    if let current = self.state?.activeBoard, state.activeBoard != current {
      switchBoard(from: current, to: state.activeBoard)
    }
    if self.state?.cards.map(\.id) != state.cards.map(\.id) { refit = true }
    if self.state?.cards != state.cards { geometry = CanvasGeometry(cards: state.cards) }
    let refreshControls =
      self.state == nil
      || (self.actions.resetLayout == nil) != (actions.resetLayout == nil)
      || (self.actions.newSession == nil) != (actions.newSession == nil)
      || self.context.isEnabled != context.isEnabled || self.context.isDark != context.isDark
    (self.state, self.actions, self.context) = (state, actions, context)
    empty.isHidden = !state.cards.isEmpty
    if !empty.isHidden {
      empty.content = contentLabel(
        state.emptyTitle, font: context.font(.headline), color: .secondaryText
      ).named("canvas-empty")
    }
    if refreshControls { setupActions() }
    requestLayout()
  }
  private func switchBoard(from previous: String, to board: String) {
    viewports[previous] = followsFit ? nil : Viewport(zoom: zoom, origin: scroll.visible.origin)
    (dragging, dragOffset) = (nil, .zero)
    let saved = viewports[board]
    (followsFit, refit) = (saved == nil, saved == nil)
    if let saved { zoom = saved.zoom }
    destination = saved?.origin ?? .zero
  }
  override func arrange(in rect: CGRect) {
    guard rect.width > 0, rect.height > 0 else { return }
    updating = true
    defer { updating = false }
    grid.place(in: rect)
    scroll.place(in: rect)
    let size = scroll.visible.size
    guard size.width > 0, size.height > 0 else { return }
    let resized = previous?.container != size
    if followsFit && (resized || refit) { zoom = geometry.fitZoom(size) }
    refit = false
    let scaled = CGSize(width: geometry.size.width * zoom, height: geometry.size.height * zoom)
    margin = CGPoint(
      x: max(0, (size.width - scaled.width) / 2), y: max(0, (size.height - scaled.height) / 2))
    let limit =
      (CGFloat(CanvasGeometry.maxCoordinate) * 2 + CanvasGeometry.cardWidth
        + CanvasGeometry.margin * 2) * CanvasGeometry.maxZoom
    scroll.resize(
      CGSize(
        width: min(limit, max(size.width, scaled.width)),
        height: min(limit, max(size.height, scaled.height))))
    if let destination {
      scroll.go(to: destination)
      self.destination = nil
    } else if !followsFit, resized, let previous {
      scroll.go(to: CanvasGeometry.recentered(previous.offset, from: previous.container, to: size))
    }
    previous = report
    updateVisible(refresh: true)
    layoutControls(in: rect)
  }
  private var report: CanvasScroll {
    let visible = scroll.visible
    return CanvasScroll(
      offset: visible.origin, content: scroll.canvas.frame.size, container: visible.size,
      visible: visible)
  }
  func didScroll() {
    guard !updating, let previous, previous.container == scroll.visible.size else { return }
    let current = report
    guard current != previous else { return }
    if CanvasGeometry.isUserScroll(from: previous, to: current) { followsFit = false }
    self.previous = current
    updateVisible()
  }
  private func updateVisible(refresh: Bool = false) {
    guard let state else { return }
    let visible = scroll.visible.offsetBy(dx: -margin.x, dy: -margin.y)
    grid.draw(
      geometry, zoom: zoom, offset: CGPoint(x: -visible.minX, y: -visible.minY),
      empty: state.cards.isEmpty)
    var displayed = Set<String>()
    for card in state.cards
    where dragging == card.id || geometry.isVisible(card, zoom: zoom, in: visible) {
      displayed.insert(card.id)
      let view: CanvasCardView
      if let current = cards[card.id] {
        if !refresh { continue }
        view = current
      } else {
        view = CanvasCardView(frame: .zero)
        view.board = self
        scroll.canvas.addSubview(view)
        cards[card.id] = view
      }
      view.show(card, selected: card.id == state.quickViewID, in: context)
      position(view, card: card)
    }
    if displayed.count < cards.count {
      for id in cards.keys where !displayed.contains(id) {
        cards.removeValue(forKey: id)?.removeFromSuperview()
      }
    }
  }
  private func position(_ view: CanvasCardView, card: CanvasCard) {
    let (delta, base) = (card.id == dragging ? dragOffset : .zero, geometry.offset(of: card))
    view.position(
      at: CGRect(
        x: margin.x + (base.width + delta.width) * zoom,
        y: margin.y + (base.height + delta.height) * zoom,
        width: CanvasGeometry.cardWidth * zoom, height: CanvasGeometry.cardHeight * zoom),
      zoom: zoom)
  }
  func select(_ id: String) {
    guard context.isEnabled else { return }
    if let quickView = actions.quickView { quickView(id) } else { actions.open?(id) }
  }
  func openLink(_ url: URL) { context.openURL(url) }
  func drag(_ card: CanvasCard, delta: CGSize, ended: Bool) {
    guard context.isEnabled, let view = cards[card.id] else { return }
    let movement = CGSize(width: delta.width / zoom, height: delta.height / zoom)
    if ended {
      cancelDrag()
      actions.move?(
        card.id, CanvasGeometry.moved(card.left, by: movement.width),
        CanvasGeometry.moved(card.top, by: movement.height))
    } else {
      dragging = card.id
      dragOffset = CanvasGeometry.snappedOffset(left: card.left, top: card.top, by: movement)
      position(view, card: card)
      view.setLayerZPosition(1)
    }
  }
  func cancelDrag() {
    guard let dragging, let view = cards[dragging], let card = view.card else { return }
    (self.dragging, dragOffset) = (nil, .zero)
    position(view, card: card)
    view.setLayerZPosition(0)
  }
  func magnify(by factor: CGFloat) {
    guard factor.isFinite, factor > 0 else { return }
    followsFit = false
    let next = CanvasGeometry.clamp(zoom * factor)
    destination = CanvasGeometry.scrolled(scroll.visible, from: zoom, to: next)
    zoom = next
    requestLayout()
  }
  private func fit() {
    (followsFit, refit, destination) = (true, true, .zero)
    requestLayout()
  }
  private func layoutControls(in rect: CGRect) {
    let rtl = context.isRightToLeft
    let area = ContentInsets(Theme.Spacing.medium).inset(rect, rtl: rtl)
    let size = controls.contentSizeThatFits(width: area.width, height: area.height)
    controls.place(
      x: rtl ? area.maxX - size.width : area.minX, y: area.maxY - size.height,
      width: size.width, height: size.height)
    let corner = ContentInsets(Theme.Spacing.large).inset(rect, rtl: rtl)
    if !create.isHidden {
      create.place(
        x: rtl ? corner.minX : corner.maxX - 40, y: corner.maxY - 40, width: 40, height: 40)
    }
    if !empty.isHidden {
      let label = empty.contentSizeThatFits(width: area.width)
      empty.place(
        x: area.midX - label.width / 2, y: area.midY - label.height / 2,
        width: label.width, height: label.height)
    }
  }
  private func setupActions() {
    let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
    func add(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) {
      let button = ContentAction(title, symbol: symbol, iconOnly: true, in: context, action: action)
      button.identify("canvas-\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
      stack.append(wrapControlButton(button))
    }
    add("Zoom in", symbol: "plus.magnifyingglass") { [weak self] in
      self?.magnify(by: CanvasGeometry.zoomStep)
    }
    add("Zoom out", symbol: "minus.magnifyingglass") { [weak self] in
      self?.magnify(by: 1 / CanvasGeometry.zoomStep)
    }
    add("Fit view", symbol: "arrow.up.left.and.arrow.down.right") { [weak self] in self?.fit() }
    if actions.resetLayout != nil {
      add("Reset layout", symbol: "arrow.counterclockwise") { [weak self] in
        self?.fit()
        self?.actions.resetLayout?()
      }
    }
    controls.content = stack
    create.isHidden = actions.newSession == nil
    guard !create.isHidden else { return }
    let button = ContentAction("New session", symbol: "plus", iconOnly: true, in: context) {
      [weak self] in self?.actions.newSession?()
    }
    button.identify("canvas-new-session")
    styleCreateButton(button)
    create.content = button
  }
  #if os(macOS)
    private func wrapControlButton(_ button: ContentAction) -> NativeView {
      (button.isBordered, button.bezelStyle) = (true, .regularSquare)
      return SizedContent(button, width: 30, height: 28)
    }
    private func styleCreateButton(_ button: ContentAction) {
      (button.isBordered, button.bezelStyle, button.bezelColor, button.controlSize) = (
        true, .circular, context.controlAccent, .large
      )
    }
  #else
    private func wrapControlButton(_ button: ContentAction) -> NativeView {
      button.configuration?.background.backgroundColor = .secondarySystemBackground
      return SizedContent(button, width: 40, height: 40)
    }
    private func styleCreateButton(_ button: ContentAction) {
      button.configuration?.cornerStyle = .capsule
      button.configuration?.background.backgroundColor = context.controlAccent
      button.configuration?.baseForegroundColor = .white
    }
  #endif
}
private final class CanvasScrollView: NativeScrollView {
  weak var board: CanvasBoardSurface?
  let canvas = CanvasDocument(frame: .zero)
  override init(frame: CGRect) {
    super.init(frame: frame)
    installPlatformScroll()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func go(to point: CGPoint) {
    let next = CGPoint(
      x: min(max(0, canvas.frame.width - visible.width), max(0, point.x)),
      y: min(max(0, canvas.frame.height - visible.height), max(0, point.y)))
    guard next != visible.origin else { return }
    scrollToOrigin(next)
  }
  #if os(macOS)
    var visible: CGRect { contentView.bounds }
    private func installPlatformScroll() {
      (drawsBackground, hasHorizontalScroller, hasVerticalScroller) = (false, true, true)
      (autohidesScrollers, scrollerStyle, documentView, canvas.scroll) = (
        true, .overlay, canvas, self
      )
    }
    func resize(_ size: CGSize) { canvas.place(in: CGRect(origin: .zero, size: size)) }
    private func scrollToOrigin(_ next: CGPoint) {
      contentView.scroll(to: next)
      reflectScrolledClipView(contentView)
    }
    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      board?.didScroll()
    }
    override func magnify(with event: NSEvent) {
      if event.magnification != 0 { board?.magnify(by: 1 + event.magnification) }
    }
  #else
    private weak var moving: CanvasCardView?
    private let drag = UIPanGestureRecognizer()
    var visible: CGRect { bounds }
    private func installPlatformScroll() {
      (contentInsetAdjustmentBehavior, delegate) = (.never, self)
      addSubview(canvas)
      addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
      (drag.maximumNumberOfTouches, drag.delegate) = (1, self)
      drag.addTarget(self, action: #selector(dragged))
      addGestureRecognizer(drag)
      panGestureRecognizer.require(toFail: drag)
    }
    func resize(_ size: CGSize) {
      canvas.place(in: CGRect(origin: .zero, size: size))
      if contentSize != size { contentSize = size }
    }
    private func scrollToOrigin(_ next: CGPoint) { contentOffset = next }
    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
      guard recognizer.state == .changed else { return }
      board?.magnify(by: recognizer.scale)
      recognizer.scale = 1
    }
    @objc private func dragged(_ recognizer: UIPanGestureRecognizer) {
      if recognizer.state == .failed || recognizer.state == .cancelled {
        moving = nil
        board?.cancelDrag()
        return
      }
      guard let card = moving?.card else { return }
      let (delta, done) = (recognizer.translation(in: self), recognizer.state == .ended)
      board?.drag(card, delta: CGSize(width: delta.x, height: delta.y), ended: done)
      if done { moving = nil }
    }
  #endif
}
#if os(iOS)
  extension CanvasScrollView: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { board?.didScroll() }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch)
      -> Bool
    {
      guard gestureRecognizer === drag else { return true }
      var view = touch.view
      while let current = view {
        if current is UIControl { return false }
        if let card = current as? CanvasCardView {
          moving = card
          return true
        }
        view = current.superview
      }
      return false
    }
  }
#endif
private final class CanvasDocument: NativeLayoutView {
  #if os(macOS)
    weak var scroll: CanvasScrollView?
    private var start: CGPoint?
    private var origin = CGPoint.zero
    override func mouseDown(with event: NSEvent) {
      (start, origin) = (event.locationInWindow, scroll?.visible.origin ?? .zero)
    }
    override func mouseDragged(with event: NSEvent) {
      guard let start else { return }
      let point = event.locationInWindow
      let delta = CGPoint(x: point.x - start.x, y: start.y - point.y)
      guard hypot(delta.x, delta.y) >= 3 else { return }
      scroll?.go(to: CGPoint(x: origin.x - delta.x, y: origin.y - delta.y))
    }
    override func mouseUp(with event: NSEvent) { start = nil }
  #endif
}
private final class CanvasDotGrid: NativeLayoutView {
  private let dots = CAShapeLayer()
  private var drawn: Grid?
  private struct Grid: Equatable {
    let columns: Int
    let rows: Int
    let zoom: CGFloat
    var path: CGPath {
      let (distance, result) = (CanvasGeometry.gridStep * zoom, CGMutablePath())
      for column in 0..<columns {
        for row in 0..<rows {
          result.addEllipse(
            in: CGRect(
              x: CGFloat(column) * distance - zoom, y: CGFloat(row) * distance - zoom,
              width: 2 * zoom, height: 2 * zoom))
        }
      }
      return result
    }
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    hitTestBehavior = .ignoreAll
    addSublayer(dots, masksToBounds: true)
  }
  func draw(_ geometry: CanvasGeometry, zoom: CGFloat, offset: CGPoint, empty: Bool) {
    guard !empty, let lattice = CanvasGeometry.dotLattice(in: geometry.size) else {
      (drawn, dots.path) = (nil, nil)
      return
    }
    let (step, distance) = (CanvasGeometry.gridStep, CanvasGeometry.gridStep * zoom)
    let left =
      ((geometry.origin.x / step).rounded(.up) * step - geometry.origin.x) * zoom + offset.x
    let top = ((geometry.origin.y / step).rounded(.up) * step - geometry.origin.y) * zoom + offset.y
    func indices(_ first: CGFloat, extent: CGFloat, count: Int) -> Range<Int> {
      let lower = max(0, Int((-first / distance).rounded(.down)))
      return lower..<max(lower, min(count, Int(((extent - first) / distance).rounded(.up)) + 1))
    }
    let rows = indices(top, extent: bounds.height, count: lattice.rows)
    let columns = indices(left, extent: bounds.width, count: lattice.columns)
    let grid = Grid(columns: columns.count, rows: rows.count, zoom: zoom)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    dots.frame = CGRect(
      origin: CGPoint(
        x: left + CGFloat(columns.lowerBound) * distance,
        y: top + CGFloat(rows.lowerBound) * distance), size: bounds.size)
    dots.fillColor = NativeColor.secondaryText.withAlphaComponent(0.3).cgColor
    if drawn != grid { (drawn, dots.path) = (grid, grid.path) }
    CATransaction.commit()
  }
}
