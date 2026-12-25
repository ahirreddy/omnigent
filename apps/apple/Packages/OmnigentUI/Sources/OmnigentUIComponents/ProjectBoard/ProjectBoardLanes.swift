import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
  import UniformTypeIdentifiers
#endif

extension ProjectBoardLane {
  var tint: ThemeColor {
    switch self {
    case .draft: .secondary
    case .needsAttention: Theme.warning
    case .working: Theme.running
    case .unread: Theme.unread
    case .done: Theme.success
    }
  }
}
nonisolated enum ProjectBoardDrag {
  static let prefix = "omnigent-board-card:"
  static func payload(_ cardID: String) -> String { prefix + cardID }
  static func cardID(_ payload: String) -> String? {
    guard payload.hasPrefix(prefix) else { return nil }
    let id = String(payload.dropFirst(prefix.count))
    return id.isEmpty ? nil : id
  }
}
struct ProjectBoardLaneDrop {
  let lane: ProjectBoardLane
  let state: ProjectBoardViewState
  let actions: ProjectBoardActions
  @NativeValue var dragging: String?
  @NativeValue var targeted: ProjectBoardLane?
  func card(_ cardID: String?) -> ProjectBoardCard? {
    guard let cardID, let card = state.card(cardID), card.lane != lane, actions.drop != nil,
      actions.accepts(card.lane, lane)
    else { return nil }
    return card
  }
  @discardableResult
  func drop(_ cardID: String?) -> Bool {
    defer { (dragging, targeted) = (nil, nil) }
    guard let card = card(cardID), let drop = actions.drop else { return false }
    drop(card, lane)
    return true
  }
}
nonisolated enum ProjectBoardFocus {
  enum Direction {
    case above, below, left, right
    init?(_ key: ShortcutKey) {
      switch key {
      case .upArrow: self = .above
      case .downArrow: self = .below
      case .leftArrow: self = .left
      case .rightArrow: self = .right
      default: return nil
      }
    }
  }
  static func next(
    from current: String?, _ direction: Direction, in columns: [ProjectBoardColumn]
  ) -> String? {
    let lanes = columns.map { $0.cards.map(\.id) }
    guard let current, let laneIndex = lanes.firstIndex(where: { $0.contains(current) }),
      let row = lanes[laneIndex].firstIndex(of: current)
    else { return lanes.first { !$0.isEmpty }?.first }
    let lane = lanes[laneIndex]
    switch direction {
    case .above: return lane[max(0, row - 1)]
    case .below: return lane[min(lane.count - 1, row + 1)]
    case .left, .right:
      var index = laneIndex + (direction == .left ? -1 : 1)
      while lanes.indices.contains(index) {
        if !lanes[index].isEmpty { return lanes[index][min(row, lanes[index].count - 1)] }
        index += direction == .left ? -1 : 1
      }
      return current
    }
  }
}
private enum ProjectBoardLayout {
  static var laneSpacing: CGFloat { Theme.Spacing.medium }
  static var composerClearance: CGFloat { 180 }
  static func laneWidth(for available: CGFloat) -> CGFloat {
    let count = CGFloat(ProjectBoardLane.allCases.count)
    let room = available - 2 * Theme.Spacing.large - (count - 1) * laneSpacing
    return min(456, max(220, room / count))
  }
}
final class ProjectBoardLanes: NativeLayoutView {
  private let strip = ProjectBoardStrip()
  private lazy var viewport = NativeScrollPane(content: strip, axis: .horizontal)
  private var lanes: [ProjectBoardLaneView] = []
  private weak var board: ProjectBoardPane?
  private var paged = false
  private var (page, lastSize): (ProjectBoardLane?, CGSize?) = (nil, nil)
  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(viewport)
    installPlatformLanes()
  }
  func reset() {
    for lane in lanes { lane.removeFromSuperview() }
    lanes.removeAll()
    (lastSize, page) = (nil, nil)
  }
  func show(_ board: ProjectBoardPane) {
    self.board = board
    let columns = board.state.columns
    if lanes.map(\.lane) != columns.map(\.lane) {
      reset()
      lanes = columns.map { ProjectBoardLaneView(lane: $0.lane) }
      for lane in lanes { strip.addSubview(lane) }
    }
    if paged != board.isPaged { lastSize = nil }
    paged = board.isPaged
    for (lane, column) in zip(lanes, columns) { lane.show(column, board: board) }
    syncPlatformPaging(board)
    requestLayout()
  }
  @objc private func scrolled() { for lane in lanes { lane.mountCards() } }
  func refreshHighlights() { for lane in lanes { lane.highlight() } }
  func focus(_ id: String) {
    guard let board, let kind = board.state.card(id)?.lane,
      let lane = lanes.first(where: { $0.lane == kind })
    else { return }
    revealLane(lane)
    for item in lanes { item.focus(id) }
  }
  override func arrange(in rect: CGRect) {
    let area = layoutPageTabs(in: rect)
    let inset = paged ? 0 : Theme.Spacing.large
    let gap = paged ? 0 : ProjectBoardLayout.laneSpacing
    let width = paged ? area.width : ProjectBoardLayout.laneWidth(for: area.width)
    strip.width = max(area.width, 2 * inset + CGFloat(lanes.count) * (width + gap) - gap)
    viewport.place(in: area)
    viewport.arrange(in: viewport.bounds)
    let height = max(0, strip.bounds.height - inset)
    let rtl = board?.context.isRightToLeft == true
    for (index, lane) in lanes.enumerated() {
      let leading = inset + CGFloat(index) * (width + gap)
      lane.place(
        x: rtl ? strip.bounds.width - leading - width : leading, y: 0, width: width, height: height)
    }
    if lastSize != area.size {
      lastSize = area.size
      restoreActivePage()
    }
    scrolled()
  }
  #if os(macOS)
    private func installPlatformLanes() {
      viewport.scrolled = { [weak self] _ in self?.scrolled() }
    }
    private func syncPlatformPaging(_ board: ProjectBoardPane) {}
    private func layoutPageTabs(in rect: CGRect) -> CGRect { rect }
    private func revealLane(_ lane: ProjectBoardLaneView) { viewport.reveal(lane.frame) }
    private func restoreActivePage() {}
  #else
    private let buttons = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.small))
    private lazy var tabs = NativeScrollPane(content: buttons, axis: .horizontal)
    private var chips: [ProjectBoardLane: ContentAction] = [:]
    private func installPlatformLanes() {
      addSubview(tabs)
      tabs.scrollView.showsHorizontalScrollIndicator = false
      viewport.scrollView.delegate = self
    }
    private func syncPlatformPaging(_ board: ProjectBoardPane) {
      tabs.isHidden = !paged
      viewport.scrollView.isPagingEnabled = paged
      viewport.scrollView.showsHorizontalScrollIndicator = !paged
      guard paged else { return }
      if page == nil { page = board.state.openingLane }
      updateChips(board)
    }
    private func layoutPageTabs(in rect: CGRect) -> CGRect {
      guard paged else { return rect }
      let (bar, rest) = rect.divided(
        atDistance: tabs.contentSizeThatFits(width: rect.width).height, from: .minYEdge)
      tabs.place(in: bar)
      return rest
    }
    private func revealLane(_ lane: ProjectBoardLaneView) {
      if paged { select(lane.lane, animated: false) } else { viewport.reveal(lane.frame) }
    }
    private func restoreActivePage() {
      if paged, let page { select(page, animated: false) }
    }
  #endif
}
private final class ProjectBoardStrip: NativeLayoutView {
  var width: CGFloat = 0
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: width, height: limit.height ?? 0)
  }
}
#if os(iOS)
  extension ProjectBoardLanes: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { scrolled() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
      guard paged, let board,
        let visible = lanes.first(where: {
          $0.frame.contains(CGPoint(x: scrollView.bounds.midX, y: 1))
        })
      else { return }
      page = visible.lane
      updateChips(board)
      revealChip(visible.lane)
    }
    private func revealChip(_ lane: ProjectBoardLane) {
      if let chip = chips[lane] {
        tabs.scrollView.scrollRectToVisible(chip.frame.insetBy(dx: -12, dy: 0), animated: false)
      }
    }
    private func select(_ lane: ProjectBoardLane, animated: Bool) {
      guard let board, let item = lanes.first(where: { $0.lane == lane }) else { return }
      if page != lane {
        page = lane
        updateChips(board)
      }
      viewport.scrollView.setContentOffset(
        CGPoint(x: item.frame.minX, y: 0),
        animated: animated && !board.context.accessibilityReduceMotion)
      revealChip(lane)
    }
    private func updateChips(_ board: ProjectBoardPane) {
      let columns = board.state.columns
      if Set(chips.keys) != Set(columns.map(\.lane)) {
        buttons.reset()
        chips.removeAll()
      }
      for column in columns {
        let (lane, selected) = (column.lane, column.lane == page)
        if chips[lane] == nil {
          let chip = ContentAction(lane.title, in: board.context) { [weak self] in
            self?.select(lane, animated: true)
          }
          chip.identify("project-board-lane-tab-\(lane.rawValue)")
          chips[lane] = chip
          buttons.append(chip)
        }
        guard let chip = chips[lane] else { continue }
        let text = "\(lane.title) \(column.cards.count)"
        var style = UIButton.Configuration.filled()
        (style.cornerStyle, style.title, style.imagePadding) = (.capsule, text, 4)
        style.image = UIImage(systemName: lane.systemImage)
        style.baseForegroundColor = selected ? .white : .label
        style.baseBackgroundColor = selected ? board.context.controlAccent : .quaternarySystemFill
        (chip.configuration, chip.accessibilityLabel) = (style, text)
        chip.accessibilityTraits = selected ? [.button, .selected] : .button
      }
      buttons.invalidateMeasurement()
    }
  }
#endif
private final class ProjectBoardLaneView: NativeLayoutView {
  let lane: ProjectBoardLane
  private weak var board: ProjectBoardPane?
  private let header = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(
      top: Theme.Spacing.medium, leading: Theme.Spacing.medium,
      bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium))
  private let title = contentLabel("", font: NativeViewContext().font(.callout))
  private let count = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText)
  private let (icon, cards) = (NativeSlot(), ProjectBoardCards())
  private lazy var viewport = NativeScrollPane(content: cards)
  private let outline = CAShapeLayer()
  init(lane: ProjectBoardLane) {
    self.lane = lane
    super.init(frame: .zero)
    title.setContent(lane.title)
    header.append(icon)
    header.append(title, share: 1)
    header.append(count)
    addSubview(header)
    addSubview(viewport)
    configureAccessibility(
      id: "project-board-lane-\(lane.rawValue)", label: lane.title, role: .group)
    title.configureAccessibility(role: .header)
    (outline.fillColor, outline.lineWidth, outline.zPosition) = (nil, 1.5, 1)
    addSublayer(outline)
    viewport.scrolled = { [weak self] _ in self?.mountCards() }
    installDropTarget()
    attachmentDidChange = { [weak self] _ in self?.mountCards() }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ column: ProjectBoardColumn, board: ProjectBoardPane) {
    self.board = board
    let context = board.context
    header.isHidden = board.isPaged
    (title.font, count.font) = (context.font(.callout, weight: .semibold), context.font(.callout))
    count.setContent(String(column.cards.count))
    count.configureAccessibility(
      label: column.cards.count == 1 ? "1 session" : "\(column.cards.count) sessions")
    icon.content = contentIcon(lane.systemImage, color: lane.tint.resolve(in: context))
    cards.show(column, board: board)
    highlight()
    requestLayout()
  }
  func highlight() {
    guard let board else { return }
    let accepts =
      board.dragging.value != nil && board.target(lane).card(board.dragging.value) != nil
    let targeted = accepts && board.targeted.value == lane
    let tint = lane.tint.resolve(in: board.context)
    outline.isHidden = !accepts
    outline.strokeColor = (targeted ? tint : NativeColor.secondaryText.applyingOpacity(0.5)).cgColor
    outline.lineDashPattern = targeted ? nil : [5, 4]
    setSurface(
      background: targeted
        ? tint.applyingOpacity(0.12) : NativeColor.primaryText.applyingOpacity(0.045),
      cornerRadius: board.isPaged ? 0 : Theme.Radius.large)
    cards.refreshHighlights()
  }
  override func arrange(in rect: CGRect) {
    let height = header.isHidden ? 0 : header.contentSizeThatFits(width: rect.width).height
    let (top, list) = rect.divided(atDistance: height, from: .minYEdge)
    header.place(in: top)
    viewport.place(in: list)
    viewport.arrange(in: viewport.bounds)
    let radius = Theme.Radius.large
    outline.path = unsafe CGPath(
      roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: radius, cornerHeight: radius,
      transform: nil)
    mountCards()
  }
  @objc func mountCards() {
    guard let board, isAttachedToWindow else { return }
    cards.mount(visibleCardsRect(in: board), board: board)
  }
  func focus(_ id: String) {
    guard let frame = cards.frame(for: id) else {
      cards.focus(nil)
      return
    }
    viewport.reveal(frame)
    mountCards()
    cards.focus(id)
  }
  private func accepts(_ id: String?) -> Bool {
    guard let board, id == board.dragging.value else { return false }
    return board.target(lane).card(id) != nil
  }
  private func clearTarget() { if board?.targeted.value == lane { board?.highlight(nil) } }
  private func drop(_ id: String?) -> Bool {
    guard let board, accepts(id) else { return false }
    defer { board.finishDrag() }
    return board.target(lane).drop(id)
  }
  #if os(macOS)
    private func installDropTarget() { registerForDraggedTypes([.string]) }
    private func visibleCardsRect(in board: ProjectBoardPane) -> CGRect { cards.visibleRect }
    private func draggedID(_ sender: any NSDraggingInfo) -> String? {
      guard sender.draggingSource is ProjectBoardCardView else { return nil }
      return sender.draggingPasteboard.string(forType: .string).flatMap(ProjectBoardDrag.cardID)
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard accepts(draggedID(sender)) else { return [] }
      board?.highlight(lane)
      return .move
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { clearTarget() }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      drop(draggedID(sender))
    }
  #else
    private func installDropTarget() { addInteraction(UIDropInteraction(delegate: self)) }
    private func visibleCardsRect(in board: ProjectBoardPane) -> CGRect {
      convert(bounds, to: board.lanes).intersects(board.lanes.bounds)
        ? viewport.scrollView.bounds : .zero
    }
  #endif
}
#if os(iOS)
  extension ProjectBoardLaneView: UIDropInteractionDelegate {
    private func localID(_ session: any UIDropSession) -> String? {
      (session.items.first?.localObject as? String).flatMap(ProjectBoardDrag.cardID)
    }
    func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool { accepts(localID(session)) }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let allowed = accepts(localID(session))
      board?.highlight(allowed ? lane : nil)
      return UIDropProposal(operation: allowed ? .move : .forbidden)
    }
    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { clearTarget() }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      _ = drop(localID(session))
    }
  }
#endif
private struct BoardCardMetrics {
  let title: CGFloat
  let reply: CGFloat
  let details: CGFloat
  let gap = Theme.Spacing.small
  let padding = Theme.Spacing.medium
  var height: CGFloat { 2 * padding + title + gap + reply + (details > 0 ? details + gap : 0) }
  var stride: CGFloat { height + gap + 2 }
  init(_ context: NativeViewContext, details: Bool) {
    title = max(20, context.font(.body).lineHeight + 1)
    reply = 2 * (context.font(.callout).lineHeight + 1)
    self.details = details ? 2 * (context.font(.caption1).lineHeight + 1) : 0
  }
}
private final class ProjectBoardCards: NativeLayoutView {
  private var rows: [ProjectBoardCard] = []
  private var mounted: [String: ProjectBoardCardView] = [:]
  private var spare: [ProjectBoardCardView] = []
  private let empty = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText)
  private var metrics = BoardCardMetrics(.init(), details: true)
  private var (padding, revision) = (ContentInsets(), 0)
  private var focusedID: String?
  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(empty)
  }
  func show(_ column: ProjectBoardColumn, board: ProjectBoardPane) {
    rows = column.cards
    empty.setContent(board.state.emptyLabel)
    (empty.isHidden, empty.font) = (!rows.isEmpty, board.context.font(.callout))
    empty.identify("project-board-lane-empty-\(column.lane.rawValue)")
    metrics = BoardCardMetrics(
      board.context, details: !board.state.details.isEmpty || rows.contains { $0.nestedCount > 0 })
    let sides = board.isPaged ? Theme.Spacing.large : Theme.Spacing.small
    let extra =
      board.state.isComposerShown && !board.isPaged ? ProjectBoardLayout.composerClearance : 0
    padding = .init(
      top: board.isPaged ? Theme.Spacing.medium : 0, leading: sides,
      bottom: extra + Theme.Spacing.small, trailing: sides)
    revision &+= 1
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? 220, height: CGFloat(rows.count) * metrics.stride + padding.vertical)
  }
  override func arrange(in rect: CGRect) {
    guard !empty.isHidden else { return }
    let area = padding.inset(rect, rtl: false)
    empty.place(
      x: area.minX, y: area.minY, width: area.width,
      height: empty.contentSizeThatFits(width: area.width).height)
  }
  func frame(for id: String) -> CGRect? { rows.firstIndex { $0.id == id }.map(frame(at:)) }
  private func frame(at index: Int) -> CGRect {
    CGRect(
      x: padding.leading, y: CGFloat(index) * metrics.stride + padding.top,
      width: max(0, bounds.width - padding.horizontal), height: metrics.height)
  }
  func mount(_ visible: CGRect, board: ProjectBoardPane) {
    let first = max(0, Int(floor((visible.minY - padding.top) / metrics.stride)))
    let end = min(rows.count, Int(ceil((visible.maxY - padding.top) / metrics.stride)))
    let indices = first..<(visible.isEmpty ? first : max(first, end))
    var active = Set(indices.map { rows[$0].id })
    if let dragging = board.dragging.value { active.insert(dragging) }
    for (id, view) in mounted where !active.contains(id) {
      mounted[id] = nil
      view.recycle()
      view.removeFromSuperview()
      if spare.count < 3 { spare.append(view) }
    }
    for index in indices {
      let card = rows[index]
      let view = mounted[card.id] ?? spare.popLast() ?? ProjectBoardCardView()
      if mounted[card.id] == nil {
        mounted[card.id] = view
        addSubview(view)
      }
      if view.revision != revision {
        view.show(card, board: board, metrics: metrics, revision: revision)
        view.isCardFocused = focusedID == card.id
      }
      view.place(in: frame(at: index))
    }
  }
  func focus(_ id: String?) {
    if let old = focusedID { mounted[old]?.isCardFocused = false }
    focusedID = id
    if let id { mounted[id]?.isCardFocused = true }
  }
  func refreshHighlights() { for card in mounted.values { card.refreshHighlights() } }
}
private final class ProjectBoardCardView: NativeLayoutView {
  private(set) var revision = -1
  private(set) weak var board: ProjectBoardPane?
  private(set) var card: ProjectBoardCard?
  private var metrics = BoardCardMetrics(.init(), details: true)
  private let title = contentLabel("", font: NativeViewContext().font(.body), lines: 1)
  private let summary = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText, lines: 2)
  private let detail = NativeLabel("", secondary: true, lines: 2)
  private let (harness, badge) = (NativeSlot(), NativeSlot())
  let more = ContentAction("Session actions", symbol: "ellipsis", iconOnly: true, in: .init()) {}
  let peek = ContentAction("Quick view", symbol: "sidebar.right", iconOnly: true, in: .init()) {}
  private var hovered = false
  private var previewKey: ProjectBoardCardMeta.PreviewKey?
  private var preview: Task<Void, Never>?
  private let spinner = NativeSpinner(size: .small, spinning: false)
  var isCardFocused = false { didSet { if oldValue != isCardFocused { refreshHighlights() } } }
  var rowMenu: SessionRowMenu? {
    guard let board, let card else { return nil }
    return board.model.menu(for: card, prompts: board.prompts)
  }
  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    for child in [harness, title, summary, detail, badge, spinner] as [NativeView] {
      addSubview(child)
    }
    spinner.isHidden = true
    installPlatformCard()
    onHover { [weak self] in self?.setHover($0) }
    addSubview(more)
    addSubview(peek)
    peek.invoke = { [weak self] in self?.openQuickView() }
    more.invoke = { [weak self] in self?.showActions() }
  }
  isolated deinit { preview?.cancel() }
  func recycle() {
    resetPlatformCard()
    preview?.cancel()
    (revision, board, card, hovered, isCardFocused, previewKey) = (-1, nil, nil, false, false, nil)
    (spinner.isHidden, spinner.isSpinning) = (true, false)
  }
  func show(
    _ card: ProjectBoardCard, board: ProjectBoardPane, metrics: BoardCardMetrics, revision: Int
  ) {
    (self.card, self.board, self.revision, self.metrics) = (card, board, revision, metrics)
    let (context, session) = (board.context, card.session)
    title.font = context.font(.body, weight: card.isUnread ? .semibold : .medium)
    title.setContent(session.title)
    summary.font = context.font(.callout)
    let working = session.attention == .working
    summary.setContent(working ? "" : card.preview ?? "")
    (spinner.isHidden, spinner.isSpinning) = (!working, working)
    spinner.configureAccessibility(id: "project-board-working-\(card.id)", label: "Working")
    detail.attributedText = ProjectBoardCardMeta.line(card, board: board)
    setToolTip(session.title)
    let style = board.state.harnessIcon.resolved(
      isActive: SessionRow.isActive(session, info: card.info))
    harness.content =
      style == .hidden
      ? nil : HarnessIcon(harness: card.info.harness, style: style).makeView(in: context)
    badge.content = marker(card).map { SidebarMarkerView(marker: $0).makeView(in: context) }
    badge.explain(
      session.attention == .failed ? session.failureMessage.map { "Failed: \($0)" } : nil)
    more.identify("project-board-menu-\(card.id)")
    peek.identify("project-board-peek-\(card.id)")
    (more.isEnabled, peek.isEnabled) = (context.isEnabled, context.isEnabled)
    updateAccessibility(card)
    refreshHighlights()
    loadPreview(card, actions: board.actions)
    requestLayout()
  }
  private func loadPreview(_ card: ProjectBoardCard, actions: ProjectBoardActions) {
    let key = ProjectBoardCardMeta.PreviewKey(card)
    guard key != previewKey else { return }
    preview?.cancel()
    guard let load = actions.loadPreview else { return }
    previewKey = key
    preview = Task { if !Task.isCancelled { await load(card) } }
  }
  private func marker(_ card: ProjectBoardCard) -> SidebarMarker? {
    switch card.session.attention {
    case .needsYou: card.lane == .needsAttention ? nil : .needsYou(requests: card.requests)
    case .failed: .failed
    case .working: nil
    case .unread, .idle: card.isUnread ? .unread : nil
    }
  }
  func refreshHighlights() {
    guard let card, let board else { return }
    let context = board.context
    let selected = board.state.quickViewID == card.id && !board.isPaged
    let arriving = board.state.arrivals.contains(card.id)
    let border =
      hovered
      ? NativeColor.secondaryText.applyingOpacity(0.35) : ThemeColor.border.resolve(in: context)
    let color =
      isCardFocused
      ? Theme.focus.resolve(in: context) : selected || arriving ? context.controlAccent : border
    setOpacity(board.dragging.value == card.id ? 0.4 : 1)
    setSurface(
      background: ThemeColor.surface.resolve(in: context), border: color,
      borderWidth: isCardFocused || arriving ? 2 : selected ? 1.5 : 1,
      cornerRadius: Theme.Radius.medium)
    peek.setTintColor(selected ? context.controlAccent : .secondaryLabel)
    setLayerShadow(opacity: hovered ? 0.12 : 0.06, radius: hovered ? 6 : 2)
    peek.isHidden = board.isPaged || board.actions.quickView == nil || (!hovered && !selected)
    more.isHidden = !hovered || board.actions.sessions.isEmpty
    badge.isHidden = !more.isHidden
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let rtl = board?.context.isRightToLeft == true
    let content = ContentInsets(metrics.padding).inset(rect, rtl: rtl)
    let (top, rest) = content.divided(atDistance: metrics.title, from: .minYEdge)
    let size = badge.contentSizeThatFits()
    let endWidth = more.isHidden ? min(top.width * 0.6, size.width) : Theme.Control.icon
    let mark = harness.content == nil ? 0 : 16 + metrics.gap
    let (start, end): (CGRectEdge, CGRectEdge) =
      rtl ? (.maxXEdge, .minXEdge) : (.minXEdge, .maxXEdge)
    let endBox = top.divided(atDistance: endWidth, from: end).slice
    let icon = top.divided(atDistance: 16, from: start).slice
    harness.place(x: icon.minX, y: icon.midY - 8, width: 16, height: 16)
    title.place(
      in: ContentInsets(leading: mark, trailing: endWidth + metrics.gap).inset(top, rtl: rtl))
    more.place(in: endBox)
    badge.place(
      x: endBox.minX, y: endBox.midY - size.height / 2, width: endBox.width, height: size.height)
    let reply = CGRect(
      x: rest.minX, y: rest.minY + metrics.gap, width: rest.width, height: metrics.reply)
    summary.place(in: reply)
    spinner.place(x: rtl ? reply.maxX - 16 : reply.minX, y: reply.midY - 8, width: 16, height: 16)
    let details = rest.divided(atDistance: metrics.details, from: .maxYEdge).slice
    let trailing = board?.actions.quickView == nil ? 0 : Theme.Control.icon + metrics.gap
    detail.place(in: ContentInsets(trailing: trailing).inset(details, rtl: rtl))
    layoutPlatformSurface(in: rect)
    let square = rect.divided(atDistance: Theme.Control.icon + 2 * metrics.gap, from: end).slice
    peek.place(in: square.divided(atDistance: square.width, from: .maxYEdge).slice)
  }
  func setHover(_ inside: Bool) {
    guard hovered != inside else { return }
    hovered = inside
    refreshHighlights()
  }
  @discardableResult
  func open() -> Bool {
    guard let board, board.context.isEnabled, let card else { return false }
    board.actions.open(card.id)
    return true
  }
  func openQuickView() {
    guard let board, let card, !board.isPaged else { return }
    board.actions.quickView?(card.id)
  }
  func configureCardAccessibility(_ card: ProjectBoardCard, target: NativeView) {
    let id = card.id
    target.configureAccessibility(
      id: "project-board-card-\(id)", label: ProjectBoardCardMeta.label(card))
    more.configureAccessibility(label: "Actions for \(card.session.title)")
    peek.configureAccessibility(label: "Quick view \(card.session.title)")
    var actions = (rowMenu?.accessibleActions ?? []).filter(\.enabled)
    if board?.actions.quickView != nil, board?.isPaged == false {
      actions.append(.init(title: "Quick view", perform: { [weak self] in self?.openQuickView() }))
    }
    target.setCustomAccessibilityActions(
      actions.map { action in
        (
          action.title,
          { @MainActor @Sendable [weak self] in
            guard self?.card?.id == id, self?.board?.context.isEnabled == true else { return false }
            action.perform()
            return true
          }
        )
      })
  }
  #if os(macOS)
    private var start: CGPoint?
    private func installPlatformCard() { configureAccessibility(role: .button, isElement: true) }
    private func resetPlatformCard() { start = nil }
    private func layoutPlatformSurface(in rect: CGRect) {}
    func updateAccessibility(_ card: ProjectBoardCard) {
      configureCardAccessibility(card, target: self)
    }
    override func accessibilityPerformPress() -> Bool { open() }
    override func menu(for event: NSEvent) -> NSMenu? {
      board.flatMap { rowMenu?.nativeMenu(in: $0.context, includesGadgets: false) }
    }
    func showActions() {
      guard let board, let rowMenu else { return }
      rowMenu.nativeMenu(in: board.context, includesGadgets: false).popUp(
        positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === more || hit === peek ? hit : self
    }
    override func mouseDown(with event: NSEvent) {
      guard let board, let card, board.context.isEnabled else { return }
      board.focusKeyboard()
      board.moveFocus(to: card.id)
      start = event.locationInWindow
    }
    override func mouseUp(with event: NSEvent) {
      defer { start = nil }
      if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }
    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start, hypot(point.x - start.x, point.y - start.y) >= 4, let board, let card
      else { return }
      self.start = nil
      let pasteboard = NSPasteboardItem()
      pasteboard.setString(ProjectBoardDrag.payload(card.id), forType: .string)
      let item = NSDraggingItem(pasteboardWriter: pasteboard)
      let image = NSImage(size: bounds.size)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      board.drag(card.id)
      _ = beginDraggingSession(with: [item], event: event, source: self)
    }
  #else
    private let surface = TouchPrimaryActionButton(type: .custom)
    private func resetPlatformCard() {}
    private func layoutPlatformSurface(in rect: CGRect) { surface.place(in: rect) }
    private func installPlatformCard() {
      addSubview(surface)
      surface.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      surface.addInteraction(UIContextMenuInteraction(delegate: self))
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      surface.addInteraction(drag)
      more.showsMenuAsPrimaryAction = true
    }
    @objc private func activate() {
      if let card {
        board?.focusKeyboard()
        board?.moveFocus(to: card.id)
      }
      open()
    }
    func updateAccessibility(_ card: ProjectBoardCard) {
      configureCardAccessibility(card, target: surface)
      surface.isEnabled = board?.context.isEnabled == true
      showActions()
    }
    func showActions() {
      more.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          MainActor.assumeIsolated { complete(self?.actionsMenu()?.children ?? []) }
        }
      ])
    }
    fileprivate func actionsMenu() -> UIMenu? {
      guard let board, let card else { return nil }
      return rowMenu?.nativeMenu(in: board.context, includesGadgets: false) { [weak self] in
        self?.card?.id == card.id
      }
    }
  #endif
}
#if os(macOS)
  extension ProjectBoardCardView: NSDraggingSource {
    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { context == .withinApplication ? .move : [] }
    func draggingSession(
      _ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation
    ) { board?.finishDrag() }
  }
#else
  extension ProjectBoardCardView: UIDragInteractionDelegate, UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.actionsMenu()
      }
    }
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let card, let board, board.context.isEnabled else { return [] }
      let payload = ProjectBoardDrag.payload(card.id)
      let provider = NSItemProvider()
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .ownProcess
      ) { completion in
        completion(Data(payload.utf8), nil)
        return nil
      }
      let item = UIDragItem(itemProvider: provider)
      item.localObject = payload
      board.drag(card.id)
      return [item]
    }
    func dragInteraction(
      _ interaction: UIDragInteraction, session: any UIDragSession,
      didEndWith operation: UIDropOperation
    ) { board?.finishDrag() }
  }
#endif
private enum ProjectBoardCardMeta {
  struct PreviewKey: Hashable {
    let id: String
    let updatedAt: Int64
    let isWorking: Bool
    init(_ card: ProjectBoardCard) {
      (id, updatedAt, isWorking) = (
        card.id, card.session.updatedAt, card.session.attention == .working
      )
    }
  }
  static func line(_ card: ProjectBoardCard, board: ProjectBoardPane) -> NSAttributedString {
    let font = NativeFont.monospacedDigit(size: board.context.font(.caption1).pointSize)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: NativeColor.secondaryText,
    ]
    let line = NSMutableAttributedString()
    for (symbol, raw) in parts(card, in: board.state) {
      if line.length != 0 { line.append(NSAttributedString(string: " · ", attributes: attrs)) }
      var text = raw.replacingOccurrences(of: " ", with: "\u{00A0}")
      if let symbol {
        let attachment = NSTextAttachment()
        let side = font.pointSize
        attachment.image = NativeImage.symbol(symbol, pointSize: side, tint: .secondaryLabel)
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        line.append(NSAttributedString(attachment: attachment))
        text = "\u{00A0}" + text
      }
      line.append(NSAttributedString(string: text, attributes: attrs))
    }
    return line
  }
  private static func parts(_ card: ProjectBoardCard, in state: ProjectBoardViewState) -> [(
    String?, String
  )] {
    let details = state.details
    var items: [(String?, String)] = []
    if details.contains(.updated) {
      items.append((nil, RelativeTime.short(card.session.updatedDate, now: state.now ?? Date())))
    }
    if card.nestedCount > 0 { items.append(("square.stack", "\(card.nestedCount) nested")) }
    if details.contains(.environment), let environment = card.info.environment {
      items.append(("laptopcomputer", environment))
    }
    if details.contains(.repo), let repo = card.info.repo { items.append(("folder", repo)) }
    if details.contains(.branch), let branch = card.info.branch {
      items.append(("arrow.triangle.branch", branch))
    }
    return items
  }
  static func label(_ card: ProjectBoardCard) -> String {
    var items = [card.session.title, card.lane.title]
    if card.nestedCount > 0 { items.append("\(card.nestedCount) nested") }
    if let preview = card.preview, card.session.attention != .working { items.append(preview) }
    return items.joined(separator: ", ")
  }
}
extension SessionListActions {
  var isEmpty: Bool {
    fork == nil && rename == nil && setUnread == nil && moveToProject == nil && stop == nil
      && setArchived == nil && delete == nil && leave == nil
  }
}
