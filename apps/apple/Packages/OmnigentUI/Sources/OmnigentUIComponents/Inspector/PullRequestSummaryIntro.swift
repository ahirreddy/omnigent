import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Read-only data for the two native summary sections.
enum PullRequestSummaryIntro: Equatable {
  case people(reviewers: [PullRequestIntroLine.Item], labels: [PullRequestIntroLine.Item])
  case checks(note: String?)
}

extension PullRequestSummaryView {
  var showsPeople: Bool { state.showsReviewers || state.showsLabels }

  /// Keep the pickers, including any open popover, together while the checks change.
  var editsPeople: Bool {
    (state.showsReviewers && state.canEditReviewers && extras.actions.setReviewer != nil)
      || (state.showsLabels && state.canEditLabels && extras.actions.setLabel != nil)
  }

  var readOnlyPeople: PullRequestSummaryIntro {
    var reviewers: [PullRequestIntroLine.Item] = []
    var labels: [PullRequestIntroLine.Item] = []
    if state.showsReviewers {
      reviewers.append(.heading("REVIEWERS"))
      if state.reviewers.isEmpty { reviewers.append(.empty("No reviewers assigned.")) }
      reviewers += state.reviewers.map(PullRequestIntroLine.Item.reviewer)
    }
    if state.showsLabels {
      labels.append(.heading("LABELS"))
      if state.labels.isEmpty { labels.append(.empty("None yet")) }
      labels += state.labels.map(PullRequestIntroLine.Item.tag)
    }
    return .people(reviewers: reviewers, labels: labels)
  }
}

#if os(macOS)
  struct MacPullRequestSummaryIntro: NativeControlConfiguration {
    let part: PullRequestSummaryIntro
    typealias Coordinator = Void
    typealias Control = PullRequestIntroView
    func makeControl(context: Context) -> PullRequestIntroView { PullRequestIntroView() }
    func refresh(_ view: PullRequestIntroView, context: Context) {
      view.show(part, in: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PullRequestIntroView, context: Context
    )
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(for: width))
    }
  }
#endif

/// Lays out one or two lists, letting the label capsules wrap within their own column.
final class PullRequestIntroView: ActivityPlatformView {
  private var part: PullRequestSummaryIntro?
  private var style: PullRequestIntroLine.Style?
  private var leading: [PullRequestIntroLine] = []
  private var labels: [PullRequestIntroLine] = []
  private var measured: (size: CGSize, frames: [(PullRequestIntroLine, CGRect)])?

  func show(_ next: PullRequestSummaryIntro, in values: NativeViewContext) {
    let style = PullRequestIntroLine.Style(values)
    guard part != next || self.style != style else { return }
    self.style = style
    part = next
    measured = nil
    func update(_ lines: inout [PullRequestIntroLine], with items: [PullRequestIntroLine.Item]) {
      while lines.count > items.count { lines.removeLast().removeFromSuperview() }
      for (index, item) in items.enumerated() {
        if index == lines.count {
          let line = PullRequestIntroLine(frame: .zero)
          addSubview(line)
          lines.append(line)
        }
        lines[index].show(item, style: style)
      }
    }
    switch next {
    case .checks(let note):
      var rows: [PullRequestIntroLine.Item] = [.heading("CHECKS")]
      if let note { rows.append(.note(note)) }
      update(&leading, with: rows)
      update(&labels, with: [])
    case .people(let reviewers, let tags):
      update(&leading, with: reviewers)
      update(&labels, with: tags)
    }
    #if os(macOS)
      setAccessibilityChildren(leading + labels)
      needsLayout = true
    #else
      accessibilityElements = leading + labels
      setNeedsLayout()
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeLines()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeLines()
    }
  #endif

  private func placeLines() {
    guard height(for: bounds.width) > 0, let measured else { return }
    for (line, frame) in measured.frames where line.frame != frame { line.frame = frame }
  }

  func height(for width: CGFloat) -> CGFloat {
    guard width > 0, let style else { return 0 }
    if let measured, measured.size.width == width { return measured.size.height }
    var frames: [(PullRequestIntroLine, CGRect)] = []
    let gap = Theme.Spacing.large
    let both = !leading.isEmpty && !labels.isEmpty
    let sideBySide = both && (leading + labels).allSatisfy { $0.idealWidth * 2 + gap <= width }
    let column = sideBySide ? floor((width - gap) / 2) : width
    func group(_ lines: [PullRequestIntroLine], offsetX: CGFloat, offsetY: CGFloat) -> CGFloat {
      guard !lines.isEmpty else { return offsetY }
      var cursor = FlowLayout.Cursor(width: column, spacing: Theme.Spacing.extraSmall)
      var top = offsetY
      for (index, line) in lines.enumerated() {
        let size = line.size(for: column)
        let offset = line.isTag ? cursor.place(size) : .zero
        let start = offsetX + offset.x
        let frame = CGRect(
          x: style.rtl ? width - start - size.width : start,
          y: top + offset.y, width: size.width, height: size.height)
        frames.append((line, frame))
        if !line.isTag {
          top = frame.maxY + (index + 1 == lines.count ? 0 : Theme.Spacing.small)
        }
      }
      return top + cursor.size.height
    }
    let bottom = group(leading, offsetX: 0, offsetY: 0)
    let labelBottom = group(
      labels, offsetX: sideBySide ? width - column : 0,
      offsetY: both && !sideBySide ? bottom + gap : 0)
    let height = max(bottom, labelBottom)
    measured = (CGSize(width: width, height: height), frames)
    return height
  }
}
