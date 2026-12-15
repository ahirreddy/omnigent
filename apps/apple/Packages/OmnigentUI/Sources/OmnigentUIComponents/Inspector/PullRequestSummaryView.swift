import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The Summary tab: reviewers beside labels, then CI checks with the merge control, then the
/// description, as the web's PR panel orders them.
struct PullRequestSummaryView {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  /// The description being edited, kept by the detail view across tab switches.
  var draft: NativeValue<PullRequestDescriptionDraft?> = .constant(nil)

  var showsChecks: Bool { !state.checks.isEmpty || state.checksNote != nil }

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      let view = MacRequestSummary(frame: .zero)
      view.show(self, in: context)
      return view
    #else
      return MobilePullRequestSummaryList(summary: self).makeView(in: context)
    #endif
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? MacRequestSummary)?.show(self, in: context)
    #else
      (view as? BoundControl<MobilePullRequestSummaryList>)?.apply(
        MobilePullRequestSummaryList(summary: self), in: context)
    #endif
  }
}

enum PullRequestChecksSection {
  static func symbol(_ bucket: PullRequestCheckGroup.Bucket) -> String {
    switch bucket {
    case .passed: "checkmark.circle.fill"
    case .pending: "circle.dotted.circle"
    case .failed: "xmark.circle.fill"
    case .cancelled: "nosign"
    case .skipped: "minus.circle"
    }
  }

  static func color(_ bucket: PullRequestCheckGroup.Bucket) -> ThemeColor {
    switch bucket {
    case .passed: .prGreen
    case .pending: .prAmber
    case .failed: .prRed
    case .cancelled, .skipped: .secondary
    }
  }
}

#if os(macOS)
  private final class MacRequestSummary: NativeLayoutView {
    private let people = NativeSlot()
    private let divider = contentDivider()
    private let checks = NativeSlot()
    private let outline = NativeSlot()
    private let checkRows = NativeStack(spacing: Theme.Spacing.small)
    private let footer = RequestSummaryFooter(frame: .zero)
    private var expanded = Set<PullRequestCheckGroup.Bucket>()
    private var currentURL: String?

    override init(frame: CGRect) {
      super.init(frame: frame)
      checkRows.append(checks)
      checkRows.append(outline)
      let body = NativeStack(
        spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
        views: [people, divider, checkRows, footer])
      addSubview(NativeScrollPane(content: body))
    }

    func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
      if currentURL != summary.state.url {
        currentURL = summary.state.url
        expanded.removeAll()
      }
      people.isHidden = !summary.showsPeople
      divider.isHidden = people.isHidden
      if !summary.showsPeople {
        people.content = nil
      } else if summary.editsPeople {
        let body = people.content as? RequestPeopleContent ?? RequestPeopleContent(frame: .zero)
        body.show(summary, in: context)
        if people.content !== body { people.content = body }
      } else {
        people.mount(MacPullRequestSummaryIntro(part: summary.readOnlyPeople), in: context)
      }
      checkRows.isHidden = !summary.showsChecks
      if summary.showsChecks {
        checks.mount(
          MacPullRequestSummaryIntro(part: .checks(note: summary.state.checksNote)), in: context)
      }
      outline.isHidden = summary.state.checks.isEmpty
      if !outline.isHidden {
        let expanded = NativeValue<Set<PullRequestCheckGroup.Bucket>>(
          get: { [weak self] in self?.expanded ?? [] },
          set: { [weak self] value in
            self?.expanded = value
            self?.outline.invalidateMeasurement()
          })
        outline.mount(
          PullRequestCheckOutline(
            groups: summary.state.checks, expanded: expanded, open: summary.open),
          in: context)
      }
      footer.show(summary, in: context)
    }
  }
#endif

/// Keep both picker anchors in place as the columns wrap, so a live search survives resizing.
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
    people.isHidden = !state.showsReviewers
    labels.isHidden = !state.showsLabels
    if state.showsReviewers {
      let section = PullRequestReviewersSection(
        reviewers: state.reviewers,
        requested: state.requestedReviewers, author: state.author,
        editable: state.canEditReviewers, extras: summary.extras)
      if let current = people.content as? RequestPeopleSection {
        section.update(current, in: context)
      } else {
        people.content = section.makeView(in: context)
      }
    } else {
      people.content = nil
    }
    if state.showsLabels {
      let section = PullRequestLabelsSection(
        labels: state.labels, editable: state.canEditLabels,
        extras: summary.extras)
      if let current = labels.content as? RequestPeopleSection {
        section.update(current, in: context)
      } else {
        labels.content = section.makeView(in: context)
      }
    } else {
      labels.content = nil
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width, placing: nil)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(rect.width, placing: rect)
  }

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
        let left = both && right ? rect.maxX - column : rect.minX
        section.place(in: CGRect(x: left, y: rect.minY + top, width: column, height: size.height))
      }
      height = max(height, top + size.height)
    }
    return CGSize(width: available, height: height)
  }
}

final class RequestSummaryFooter: NativeSlot {
  private let automatic = NativeSlot()
  private let merge = NativeSlot()
  private let divider = contentDivider()
  private let details = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(
      spacing: Theme.Spacing.large, views: [automatic, merge, divider, details])
  }

  func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
    let extras = summary.extras
    automatic.isHidden = extras.autoMerge == nil
    automatic.content = extras.autoMerge
    if let queue = extras.mergeQueue {
      merge.content = queue
    } else if let state = summary.state.merge {
      let controls = merge.content as? RequestMergeContent ?? RequestMergeContent(frame: .zero)
      controls.show(summary.state, merge: state, extras: extras, in: context)
      if merge.content !== controls { merge.content = controls }
    } else {
      merge.content = nil
    }
    merge.isHidden = merge.content == nil
    divider.isHidden = !summary.showsChecks && merge.isHidden
    let description = PullRequestDescriptionSection(
      state: summary.state, extras: extras, draft: summary.draft)
    if let current = details.content {
      description.update(current, in: context)
    } else {
      details.content = description.makeView(in: context)
    }
  }
}
