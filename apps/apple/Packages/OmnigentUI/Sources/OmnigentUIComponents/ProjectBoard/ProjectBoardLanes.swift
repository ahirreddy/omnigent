import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
    defer {
      dragging = nil
      targeted = nil
    }
    guard let card = card(cardID), let drop = actions.drop else { return false }
    drop(card, lane)
    return true
  }
}

nonisolated enum ProjectBoardFocus {
  enum Direction {
    case above
    case below
    case left
    case right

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
      let step = direction == .left ? -1 : 1
      var index = laneIndex + step
      while lanes.indices.contains(index) {
        if !lanes[index].isEmpty { return lanes[index][min(row, lanes[index].count - 1)] }
        index += step
      }
      return current
    }
  }
}

enum ProjectBoardLayout {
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
  private var page: ProjectBoardLane?
  private var lastSize: CGSize?

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(viewport)
    installPlatformLanes()
  }

  func reset() {
    for lane in lanes { lane.removeFromSuperview() }
    lanes.removeAll()
    lastSize = nil
    page = nil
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

  @objc private func scrolled() {
    for lane in lanes { lane.mountCards() }
  }

  func refreshHighlights() {
    for lane in lanes { lane.highlight() }
  }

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
      if paged {
        if page == nil { page = board.state.openingLane }
        updateChips(board)
      }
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
        let lane = column.lane
        let selected = lane == page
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
        style.cornerStyle = .capsule
        style.title = text
        style.image = UIImage(systemName: lane.systemImage)
        style.imagePadding = 4
        style.baseForegroundColor = selected ? .white : .label
        style.baseBackgroundColor = selected ? board.context.controlAccent : .quaternarySystemFill
        chip.configuration = style
        chip.accessibilityLabel = text
        chip.accessibilityTraits = selected ? [.button, .selected] : .button
      }
      buttons.invalidateMeasurement()
    }
  }
#endif

final class ProjectBoardLaneView: NativeLayoutView {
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
  private let icon = NativeSlot(frame: .zero)
  private let cards = ProjectBoardCards()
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
    outline.fillColor = nil
    outline.lineWidth = 1.5
    outline.zPosition = 1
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
    title.font = context.font(.callout, weight: .semibold)
    count.font = context.font(.callout)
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

  private func clearTarget() {
    if board?.targeted.value == lane { board?.highlight(nil) }
  }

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
    ) {
      clearTarget()
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      _ = drop(localID(session))
    }
  }
#endif
