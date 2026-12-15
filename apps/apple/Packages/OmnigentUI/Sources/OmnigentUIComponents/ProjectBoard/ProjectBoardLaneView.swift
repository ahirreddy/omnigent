import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Each lane has an independent vertical scroll position. Only visible sessions mount cards
/// and ask for reply previews.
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
    identify("project-board-lane-\(lane.rawValue)")
    outline.fillColor = nil
    outline.lineWidth = 1.5
    outline.zPosition = 1
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(outline)
      setAccessibilityRole(.group)
      setAccessibilityLabel(lane.title)
      registerForDraggedTypes([.string])
      let clip = viewport.scrollView.contentView
      clip.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(mountCards),
        name: NSView.boundsDidChangeNotification, object: clip)
    #else
      layer.addSublayer(outline)
      accessibilityLabel = lane.title
      title.accessibilityTraits.insert(.header)
      viewport.scrollView.delegate = self
      addInteraction(UIDropInteraction(delegate: self))
    #endif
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
    let label = column.cards.count == 1 ? "1 session" : "\(column.cards.count) sessions"
    #if os(macOS)
      count.setAccessibilityLabel(label)
    #else
      count.accessibilityLabel = label
    #endif
    let tint = lane.tint.resolve(in: context)
    icon.content = contentIcon(lane.systemImage, color: tint)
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
    let color =
      targeted ? tint.applyingOpacity(0.12) : NativeColor.primaryText.applyingOpacity(0.045)
    let border = targeted ? tint : NativeColor.secondaryText.applyingOpacity(0.5)
    outline.isHidden = !accepts
    outline.strokeColor = border.cgColor
    outline.lineDashPattern = targeted ? nil : [5, 4]
    let radius = board.isPaged ? 0 : Theme.Radius.large
    #if os(macOS)
      layer?.backgroundColor = color.cgColor
      layer?.cornerRadius = radius
    #else
      backgroundColor = color
      layer.cornerRadius = radius
    #endif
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
      roundedRect: rect.insetBy(dx: 1, dy: 1), cornerWidth: radius,
      cornerHeight: radius, transform: nil)
    mountCards()
  }

  @objc func mountCards() {
    guard let board, contentIsAttached else { return }
    #if os(macOS)
      let visible = cards.visibleRect
    #else
      let shown = convert(bounds, to: board.lanes).intersects(board.lanes.bounds)
      let visible = shown ? viewport.scrollView.bounds : .zero
    #endif
    cards.mount(visible, board: board)
  }

  func focus(_ id: String) {
    guard let frame = cards.frame(for: id) else {
      cards.focus(nil)
      return
    }
    #if os(macOS)
      cards.scrollToVisible(frame)
    #else
      viewport.scrollView.scrollRectToVisible(frame, animated: false)
    #endif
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
  #endif
}

#if os(iOS)
  extension ProjectBoardLaneView: UIScrollViewDelegate, UIDropInteractionDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { mountCards() }

    private func localID(_ session: any UIDropSession) -> String? {
      guard let payload = session.items.first?.localObject as? String else { return nil }
      return ProjectBoardDrag.cardID(payload)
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
