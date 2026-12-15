import CoreGraphics
import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keeps the active line and each inline receipt attached as their text, actions or order change.
final class HarnessInputStatusView: HarnessInputRowBase {
  private var rows: HarnessInputRows?
  private var style: HarnessInputStyle?
  private var start: (@MainActor (String) -> Void)?
  private var lines: [String: HarnessInputRowView] = [:]
  private var ordered: [HarnessInputRowBase] = []
  private var queue: HarnessInputQueueView?
  private var pendingFocus: HarnessInputFocus?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("harness-input-status")
    #else
      isAccessibilityElement = false
      accessibilityContainerType = .semanticGroup
      accessibilityIdentifier = "harness-input-status"
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func apply(
    _ next: HarnessInputRows, style nextStyle: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) {
    self.start = start
    guard rows != next || style != nextStyle else { return }
    if let rows, rows.scrollsQueue != next.scrollsQueue {
      let focus = HarnessInputFocus(in: self)
      pendingFocus = focus?.previewID == next.active?.previewID ? nil : focus
    }
    rows = next
    style = nextStyle

    var visible = next.active.map { [$0] } ?? []
    if !next.scrollsQueue { visible += next.queue.map(next.row(for:)) }
    let previous = lines
    lines.removeAll(keepingCapacity: true)
    var items: [HarnessInputRowBase] = []
    for row in visible {
      let line = previous[row.previewID] ?? HarnessInputRowView(frame: .zero)
      line.apply(row, style: nextStyle) { [weak self] in self?.start?($0) }
      if previous[row.previewID] == nil { addSubview(line) }
      lines[row.previewID] = line
      items.append(line)
    }
    for (id, line) in previous where lines[id] == nil { line.removeFromSuperview() }
    if next.scrollsQueue {
      let table = queue ?? HarnessInputQueueView(frame: .zero)
      if queue == nil { addSubview(table) }
      table.apply(next, style: nextStyle) { [weak self] in self?.start?($0) }
      queue = table
      items.append(table)
    } else {
      queue?.removeFromSuperview()
      queue = nil
    }
    if ordered != items {
      ordered = items
      #if os(macOS)
        setAccessibilityChildren(items)
      #else
        accessibilityElements = items
      #endif
    }
    invalidateIntrinsicContentSize()
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  func size(at width: CGFloat) -> CGSize {
    guard width.isFinite, width >= 0 else { return .zero }
    return CGSize(width: width, height: arrange(width: width, place: false))
  }

  @discardableResult
  private func arrange(width: CGFloat, place: Bool) -> CGFloat {
    let inset = min(Theme.Spacing.medium, width / 2)
    let contentWidth = width - 2 * inset
    var top: CGFloat = 0
    for (index, item) in ordered.enumerated() {
      if index > 0 { top += Theme.Spacing.extraSmall }
      let height = (item as? HarnessInputRowView)?.size(at: contentWidth).height ?? 100
      if place {
        item.frame = CGRect(x: inset, y: top, width: contentWidth, height: height)
      }
      top += height
    }
    if place, width > 0, let focus = pendingFocus {
      pendingFocus = nil
      if let line = lines[focus.previewID] {
        focus.restore(to: line)
      } else if let rows, let queue,
        let index = rows.queue.firstIndex(where: { rows.row(for: $0).previewID == focus.previewID }
        ),
        let line = queue.revealReceipt(at: index)
      {
        focus.restore(to: line)
      }
    }
    return top
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange(width: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(width: bounds.width, place: true)
    }
  #endif
}
