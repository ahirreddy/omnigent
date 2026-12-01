import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Measures the same rectangles the native surface draws and uses to hit-test the provider link.
struct PullRequestActivityLayout {
  let mark: CGRect
  let heading: CGRect
  let action: CGRect
  let age: CGRect
  let message: CGRect
  let size: CGSize

  init(width: CGFloat, content: PullRequestActivityFace.Content) {
    let gap = Theme.Spacing.extraSmall
    let markWidth: CGFloat = content.activity.isComment ? 18 : 16
    let start = markWidth + Theme.Spacing.small
    let available = max(1, width - start)
    let headingWidth = ceil(content.heading.size().width)
    let dateWidth = ceil(content.age.size().width)
    let linkWidth = min(available, content.linkWidth)
    let hasLink = linkWidth > 0
    let linkGap = hasLink ? gap : 0
    let dateGap = dateWidth > 0 ? Theme.Spacing.small : 0
    let single = headingWidth + linkWidth + linkGap + dateWidth + dateGap <= available
    let linkTrailing = content.activity.isComment || !single
    let separateLink =
      !content.activity.isComment && hasLink
      && available - linkWidth - linkGap < min(headingWidth, content.style.caption.pointSize * 6)
    let headSpace = max(
      1, available - (separateLink ? 0 : linkWidth + linkGap) - (single ? dateWidth + dateGap : 0))
    let headWidth = min(headSpace, headingWidth)
    let wrapped = content.heading.boundingRect(
      with: CGSize(width: headWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    let base = ceil(max(content.heading.size().height, content.age.size().height, markWidth))
    let height = max(base, content.activity.isComment ? base : ceil(wrapped.height))
    func frame(_ leading: CGFloat, _ top: CGFloat, _ widthOfPart: CGFloat, _ heightOfPart: CGFloat)
      -> CGRect
    {
      CGRect(
        x: content.style.rtl ? width - leading - widthOfPart : leading, y: top, width: widthOfPart,
        height: heightOfPart)
    }
    mark = frame(0, 0, markWidth, base)
    heading = frame(start, 0, headWidth, height)
    let linkX = linkTrailing ? width - linkWidth : start + headWidth + linkGap
    action = frame(separateLink ? start : linkX, separateLink ? height + gap : 0, linkWidth, base)
    let headerBottom = max(height, action.maxY)
    let dateOnNewLine = !single && dateWidth > 0
    let dateX =
      content.activity.isComment ? start + headWidth + gap : width - min(dateWidth, available)
    age = frame(
      dateOnNewLine ? start : dateX, dateOnNewLine ? headerBottom + gap : 0,
      min(dateWidth, available),
      dateWidth == 0 ? 0 : base)
    let bottom = max(headerBottom, age.maxY)
    let messageHeight = content.message.length == 0 ? 0 : ceil(content.message.size().height)
    message = frame(
      start, bottom + (messageHeight > 0 ? Theme.Spacing.tiny : 0), available, messageHeight)
    size = CGSize(width: width, height: message.maxY)
  }
}
