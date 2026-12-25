import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestSummaryView: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  var draft: NativeValue<PullRequestDescriptionDraft?> = .constant(nil)

  var showsChecks: Bool { !state.checks.isEmpty || state.checksNote != nil }
  var showsPeople: Bool { state.showsReviewers || state.showsLabels }
  func makeHost(in context: NativeViewContext) -> RequestSummaryView { RequestSummaryView() }
}

enum PullRequestChecksSection {
  static func symbol(_ bucket: PullRequestCheckGroup.Bucket) -> String {
    switch bucket {
    case .passing: "checkmark.circle.fill"
    case .pending: "circle.dotted.circle"
    case .failing: "xmark.circle.fill"
    case .cancelled: "nosign"
    case .skipped: "minus.circle"
    }
  }

  static func color(_ bucket: PullRequestCheckGroup.Bucket) -> ThemeColor {
    switch bucket {
    case .passing: .prGreen
    case .pending: .prAmber
    case .failing: .prRed
    case .cancelled, .skipped: .secondary
    }
  }
}

final class RequestSummaryView: NativeLayoutView, PRViewHost {
  private let people = NativeSlot()
  private let peopleDivider = contentDivider()
  private let checks = NativeSlot()
  private let outline = NativeSlot()
  private let checkRows = NativeStack(spacing: Theme.Spacing.small)
  private let automatic = NativeSlot()
  private let merge = NativeSlot()
  private let detailsDivider = contentDivider()
  private let details = NativeSlot()
  private var expanded = Set<PullRequestCheckGroup.Bucket>()
  private var currentURL: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    checkRows.append(checks)
    checkRows.append(outline)
    let body = NativeStack(
      spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
      views: [people, peopleDivider, checkRows, automatic, merge, detailsDivider, details])
    addSubview(NativeScrollPane(content: body))
  }

  func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
    if currentURL != summary.state.url {
      currentURL = summary.state.url
      expanded.removeAll()
    }
    (people.isHidden, peopleDivider.isHidden) = (!summary.showsPeople, !summary.showsPeople)
    if summary.showsPeople {
      people.reuse { RequestPeopleContent() }.show(summary, in: context)
    } else {
      people.content = nil
    }
    checkRows.isHidden = !summary.showsChecks
    if summary.showsChecks {
      let header = NativeStack(
        spacing: Theme.Spacing.small, views: [requestSectionHeading("Checks", in: context)])
      if let note = summary.state.checksNote { header.append(prLabel(note, in: context)) }
      checks.content = header
    }
    outline.isHidden = summary.state.checks.isEmpty
    if !outline.isHidden {
      let binding = NativeValue<Set<PullRequestCheckGroup.Bucket>>(
        get: { [weak self] in self?.expanded ?? [] },
        set: { [weak self] value in
          self?.expanded = value
          self?.outline.invalidateMeasurement()
        })
      outline.mount(
        PullRequestCheckOutline(
          groups: summary.state.checks, expanded: binding, open: summary.open),
        in: context)
    }
    let extras = summary.extras
    (automatic.isHidden, automatic.content) = (extras.autoMerge == nil, extras.autoMerge)
    if let queue = extras.mergeQueue {
      merge.content = queue
    } else if let state = summary.state.merge {
      merge.reuse { RequestMergeContent() }.show(
        summary.state, merge: state, extras: extras, in: context)
    } else {
      merge.content = nil
    }
    merge.isHidden = merge.content == nil
    detailsDivider.isHidden = !summary.showsChecks && merge.isHidden
    PullRequestDescriptionSection(state: summary.state, extras: extras, draft: summary.draft)
      .mount(in: details, context: context)
  }
}

final class RequestPeopleContent: NativeLayoutView {
  private let people = NativeSlot()
  private let labels = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(people)
    addSubview(labels)
  }

  func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
    let state = summary.state
    (people.isHidden, labels.isHidden) = (!state.showsReviewers, !state.showsLabels)
    if state.showsReviewers {
      PullRequestReviewersSection(
        reviewers: state.reviewers, requested: state.requestedReviewers, author: state.author,
        editable: state.canEditReviewers, extras: summary.extras
      ).mount(in: people, context: context)
    } else {
      people.content = nil
    }
    if state.showsLabels {
      PullRequestLabelsSection(
        labels: state.labels, editable: state.canEditLabels, extras: summary.extras
      ).mount(in: labels, context: context)
    } else {
      labels.content = nil
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width, placing: nil)
  }

  override func arrange(in rect: CGRect) { _ = measure(rect.width, placing: rect) }

  private func measure(_ width: CGFloat?, placing rect: CGRect?) -> CGSize {
    let gap = Theme.Spacing.large
    let sections = [people, labels].filter { !$0.isHidden }
    let ideal = sections.map { $0.contentSizeThatFits().width }.max() ?? 0
    let available = width ?? (ideal * CGFloat(sections.count) + gap)
    let both = sections.count == 2 && 2 * ideal + gap <= available
    let column = both ? floor((available - gap) / 2) : available
    var height = CGFloat.zero
    for (index, section) in sections.enumerated() {
      let size = section.contentSizeThatFits(width: column)
      let top = index == 0 || both ? 0 : height + gap
      if let rect {
        let right = (index == 1) != isLayoutRightToLeft
        section.place(
          x: both && right ? rect.maxX - column : rect.minX, y: rect.minY + top,
          width: column, height: size.height)
      }
      height = max(height, top + size.height)
    }
    return CGSize(width: available, height: height)
  }
}
