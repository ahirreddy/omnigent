import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A fixed stride avoids measuring every card during a scroll. The summary and details each
/// reserve two lines, including when the preview is still loading.
struct BoardCardMetrics {
  let title: CGFloat
  let reply: CGFloat
  let details: CGFloat
  let gap = Theme.Spacing.small
  let padding = Theme.Spacing.medium
  var height: CGFloat {
    2 * padding + title + gap + reply + (details > 0 ? details + gap : 0)
  }
  var stride: CGFloat { height + gap + 2 }

  init(_ context: NativeViewContext, details: Bool) {
    func line(_ font: NativeFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading + 1)
    }
    title = max(20, line(context.font(.body)))
    reply = 2 * line(context.font(.callout))
    self.details = details ? 2 * line(context.font(.caption1)) : 0
  }
}

final class ProjectBoardCards: NativeLayoutView {
  private var rows: [ProjectBoardCard] = []
  private var mounted: [String: ProjectBoardCardView] = [:]
  private var spare: [ProjectBoardCardView] = []
  private let empty = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText)
  private var metrics = BoardCardMetrics(.init(), details: true)
  private var padding = ContentInsets()
  private var revision = 0
  private var focusedID: String?

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(empty)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ column: ProjectBoardColumn, board: ProjectBoardPane) {
    rows = column.cards
    empty.setContent(board.state.emptyLabel)
    empty.isHidden = !rows.isEmpty
    empty.font = board.context.font(.callout)
    empty.identify("project-board-lane-empty-\(column.lane.rawValue)")
    metrics = BoardCardMetrics(
      board.context,
      details: !board.state.details.isEmpty || rows.contains { $0.nestedCount > 0 })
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
    let height = empty.contentSizeThatFits(width: area.width).height
    empty.place(in: CGRect(x: area.minX, y: area.minY, width: area.width, height: height))
  }

  func frame(for id: String) -> CGRect? {
    rows.firstIndex { $0.id == id }.map(frame(at:))
  }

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

  func refreshHighlights() {
    for card in mounted.values { card.refreshHighlights() }
  }
}
