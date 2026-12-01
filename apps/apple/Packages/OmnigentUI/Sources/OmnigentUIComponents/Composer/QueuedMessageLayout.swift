import SwiftUI

/// Retains the message and each action when the pane crosses from one line to a wrapped row.
struct QueuedMessageLayout: Layout {
  let spacing: CGFloat

  struct Arrangement {
    let size: CGSize
    let text: CGRect
    let tools: CGRect

    init(width: CGFloat, subviews: Subviews, idealTools: CGSize, gap: CGFloat) {
      let inline = idealTools.width == 0 || width >= 144 + gap + idealTools.width
      let toolsSize =
        inline ? idealTools : subviews[1].sizeThatFits(.init(width: width, height: nil))
      let textWidth = inline && toolsSize.width > 0 ? width - gap - toolsSize.width : width
      let textSize = subviews[0].sizeThatFits(.init(width: textWidth, height: nil))
      let height: CGFloat
      if inline {
        height = max(textSize.height, toolsSize.height)
        text = CGRect(
          x: 0, y: (height - textSize.height) / 2, width: textWidth, height: textSize.height)
        tools = CGRect(
          origin: CGPoint(x: width - toolsSize.width, y: (height - toolsSize.height) / 2),
          size: toolsSize)
      } else {
        text = CGRect(x: 0, y: 0, width: width, height: textSize.height)
        tools = CGRect(origin: CGPoint(x: 0, y: text.maxY + gap), size: toolsSize)
        height = tools.maxY
      }
      size = CGSize(width: width, height: height)
    }
  }

  struct Cache {
    var tools: CGSize
    var arrangement: Arrangement?
  }

  func makeCache(subviews: Subviews) -> Cache {
    Cache(tools: subviews[1].sizeThatFits(.unspecified))
  }

  private func arrange(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Cache) -> Arrangement
  {
    let ideal = 144 + spacing + cache.tools.width
    let width = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
    if let result = cache.arrangement, result.size.width == width { return result }
    let result = Arrangement(
      width: width, subviews: subviews, idealTools: cache.tools, gap: spacing)
    cache.arrangement = result
    return result
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    arrange(proposal.width, subviews, &cache).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) {
    let result = arrange(bounds.width, subviews, &cache)
    for (item, rect) in zip(subviews, [result.text, result.tools]) {
      item.place(
        at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
        proposal: .init(rect.size))
    }
  }
}
