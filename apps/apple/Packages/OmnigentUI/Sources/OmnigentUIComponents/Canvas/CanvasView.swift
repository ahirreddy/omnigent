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
    var minX = first.left
    var minY = first.top
    var maxX = first.left
    var maxY = first.top
    for card in cards {
      minX = min(minX, card.left)
      minY = min(minY, card.top)
      maxX = max(maxX, card.left)
      maxY = max(maxY, card.top)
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

final class CanvasCardView: NativeLayoutView {
  weak var board: CanvasBoardSurface?
  private(set) var card: CanvasCard?
  private let column = NativeStack(
    spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium))
  private var link: ContentAction?
  private var style: Style?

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

  func show(_ card: CanvasCard, selected: Bool, in context: NativeViewContext) {
    let next = Style(
      selected: selected, enabled: context.isEnabled, dark: context.isDark,
      accent: context.controlAccent, font: context.font(.headline))
    guard self.card != card || style != next else { return }
    self.card = card
    style = next
    column.backdrop = ThemeBackdrop(
      .card(stroke: selected ? .accent : .border), in: context, radius: Theme.Radius.medium)
    let title = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    title.append(badge(card, in: context))
    let label = contentLabel(card.title, font: next.font, lines: 1)
    label.explain(card.title)
    title.append(label, share: 1)
    var rows: [NativeView] = [
      title,
      contentLabel(card.state.label, font: context.font(.caption1), color: .secondaryText),
      detail(card.workspace, symbol: "folder", in: context),
    ]
    if let branch = card.branch {
      rows.append(detail(branch, symbol: "arrow.triangle.branch", in: context))
    }
    link = card.pullRequest.map { makeLink($0, in: context) }
    if let link, let request = card.pullRequest {
      rows.append(link)
      setCustomAccessibilityActions([
        (
          request.accessibilityLabel,
          { @MainActor [weak link] in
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
      id: "canvas-card-\(card.id)",
      label: "\(card.title). \(card.state.label). \(card.workspace)",
      role: .button, isElement: true, selected: selected)
    setSurface(
      border: selected ? next.accent : nil, borderWidth: selected ? 2 : 0,
      cornerRadius: Theme.Radius.medium)
  }

  private func makeLink(_ request: CanvasPullRequest, in context: NativeViewContext)
    -> ContentAction
  {
    let button = ContentAction(request.text, symbol: "arrow.triangle.pull", in: context) {
      [weak self] in
      if let url = self?.card?.pullRequest?.url { self?.board?.openLink(url) }
    }
    button.identify("canvas-card-pull-request")
    button.explain(request.tooltip)
    button.describeContent(request.accessibilityLabel)
    button.applyLinkStyle(
      title: request.text, font: context.font(.caption1, weight: .medium),
      color: Theme.link.resolve(in: context))
    return button
  }

  private func badge(_ card: CanvasCard, in context: NativeViewContext) -> NativeView {
    switch card.state {
    case .needsYou: return NeedsYouCapsule(requests: card.requests).makeView(in: context)
    case .running: return inspectorSpinner(compact: true)
    case .failed:
      return contentIcon("exclamationmark.circle", color: Theme.failure.resolve(in: context))
    case .unread, .idle:
      let tint = card.state == .unread ? Theme.unread : Theme.secondary
      return SizedContent(
        ThemeBackdrop(.card(tint: tint), in: context, radius: 4), width: 8, height: 8)
    }
  }

  private func detail(_ text: String, symbol: String, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let size = context.font(.caption1).pointSize
    row.append(contentIcon(symbol, size: size))
    let label = contentLabel(text, font: .monospaced(size: size), color: .secondaryText, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    row.append(label, share: 1)
    row.explain(text)
    return row
  }

  @objc private func selectCard() {
    if let card { board?.select(card.id) }
  }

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
      switch event.keyCode {
      case 36, 49, 76: selectCard()
      default: super.keyDown(with: event)
      }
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
    {
      link.map { touch.view?.isDescendant(of: $0) != true } ?? true
    }
  }
#endif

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
    self.state = state
    self.actions = actions
    self.quickView = quickView
    self.projectActions = projectActions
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
  private let failure = NativeSlot()
  private let board = NativeSlot()
  private let main = NativeStack()
  private let panel = ProjectBoardQuickView()
  private var width = ProjectBoardQuickView.storedWidth()
  private var panelID: String?
  private var awaitedProject: String?
  private var previous: CanvasViewState?
  private var hasProjectButton = false
  private var context = NativeViewContext()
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
    self.context = context
    model = input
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
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(
      contentLabel(count, font: context.font(.callout), color: .secondaryText).named("canvas-count")
    )
    if state.isRefreshing {
      let spinner = inspectorSpinner(compact: true)
      spinner.describeContent("Loading sessions")
      row.append(spinner)
    }
    return NativeStack(
      spacing: Theme.Spacing.tiny,
      insets: .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.gutter, trailing: Theme.Spacing.gutter),
      views: [title, row])
  }

  private func refreshTabs(_ state: CanvasViewState) {
    tabs.reset()
    for item in state.boards {
      let selected = item.id == state.activeBoard
      let text = [item.icon, item.name].compactMap { $0 }.joined(separator: " ")
      let label = contentLabel(
        text, font: context.font(.body), color: selected ? .primaryText : .secondaryText, lines: 1)
      let tab = NativeStack(
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.tiny),
        views: [label])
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
    var anchor = context
    anchor.presentationAnchor = self
    dialogs.present(in: anchor)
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
      let surface = board.content as? CanvasBoardSurface ?? CanvasBoardSurface(frame: .zero)
      surface.show(input.state, actions: input.actions, in: context)
      if board.content !== surface { board.content = surface }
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
