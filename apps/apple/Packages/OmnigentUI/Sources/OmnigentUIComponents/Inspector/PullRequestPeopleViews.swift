import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A reviewer request is either pending (withdraw it) or completed (request again).
struct PullRequestReviewersSection {
  let reviewers: [PullRequestChip]
  var requested: Set<String> = []
  var author: String?
  let editable: Bool
  let extras: PullRequestPanelExtras

  private var canEdit: Bool { editable && extras.actions.setReviewer != nil }

  func makeView(in context: NativeViewContext) -> RequestPeopleSection {
    let view = RequestPeopleSection(title: "Reviewers", action: "Request a review", in: context)
    update(view, in: context)
    return view
  }

  func update(_ view: RequestPeopleSection, in context: NativeViewContext) {
    let picker = PullRequestReviewerPicker(
      choices: extras.reviewerChoices, requested: requested, author: author,
      truncated: extras.reviewersTruncated, search: extras.searchReviewers,
      toggle: { id, add in extras.actions.setReviewer?(id, add) })
    let rows = NativeStack(spacing: Theme.Spacing.small)
    if reviewers.isEmpty {
      rows.append(
        contentLabel("No reviewers assigned.", font: context.font(.callout), color: .secondaryText))
    }
    let style = PullRequestIntroLine.Style(context)
    for reviewer in reviewers {
      rows.append(row(reviewer, style: style, in: context))
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadReviewers,
      busy: extras.isBusy, in: context)
  }

  private func row(
    _ reviewer: PullRequestChip, style: PullRequestIntroLine.Style,
    in context: NativeViewContext
  ) -> NativeView {
    let line = RequestChipLine(.reviewer(reviewer), style: style)
    guard canEdit, let edit = extras.actions.setReviewer else { return line }
    let pending = requested.contains(reviewer.id)
    let subject = reviewer.id.hasPrefix("team:") ? "Team \(reviewer.title)" : reviewer.title
    let title =
      pending ? "Withdraw review request from \(subject)" : "Re-request review from \(subject)"
    let button = ContentAction(
      title, symbol: pending ? "xmark" : "arrow.clockwise", iconOnly: true,
      in: context
    ) { edit(reviewer.id, !pending) }
    button.isEnabled = context.isEnabled && !extras.isBusy
    button.explain(pending ? "Withdraw review request" : "Re-request review")
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(line, share: 1)
    row.append(button)
    return ContentMenuHost(row) { _ in
      [
        .action(
          .init(
            title: pending ? "Withdraw Review Request" : "Re-request Review",
            enabled: context.isEnabled && !extras.isBusy
          ) { edit(reviewer.id, !pending) })
      ]
    }
  }
}

struct PullRequestLabelsSection {
  let labels: [PullRequestChip]
  let editable: Bool
  let extras: PullRequestPanelExtras

  private var canEdit: Bool { editable && extras.actions.setLabel != nil }

  func makeView(in context: NativeViewContext) -> RequestPeopleSection {
    let view = RequestPeopleSection(title: "Labels", action: "Edit labels", in: context)
    update(view, in: context)
    return view
  }

  func update(_ view: RequestPeopleSection, in context: NativeViewContext) {
    let picker = PullRequestChoiceList(
      title: "Labels", choices: extras.labelChoices, selected: Set(labels.map(\.id)),
      toggle: { name, add in extras.actions.setLabel?(name, add) },
      truncatedNoun: extras.labelsTruncated ? "labels" : nil)
    let style = PullRequestIntroLine.Style(context)
    let rows = FlowLayout(spacing: Theme.Spacing.extraSmall)
    if labels.isEmpty {
      rows.addSubview(contentLabel("None yet", font: context.font(.callout), color: .secondaryText))
    }
    for label in labels {
      let chip = RequestChipLine(.tag(label), style: style)
      if canEdit, let edit = extras.actions.setLabel {
        rows.addSubview(
          ContentMenuHost(chip) { _ in
            [
              .action(
                .init(title: "Remove Label", enabled: context.isEnabled && !extras.isBusy) {
                  edit(label.id, false)
                })
            ]
          })
      } else {
        rows.addSubview(chip)
      }
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadLabels,
      busy: extras.isBusy, in: context)
  }
}

private final class RequestChipLine: NativeLayoutView {
  private let line = PullRequestIntroLine()

  init(_ item: PullRequestIntroLine.Item, style: PullRequestIntroLine.Style) {
    super.init(frame: .zero)
    line.show(item, style: style)
    addSubview(line)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    line.size(for: limit.width ?? line.idealWidth)
  }
}

func requestSectionHeading(
  _ title: String, trailing: NativeView? = nil, in context: NativeViewContext
)
  -> NativeStack
{
  let heading = contentLabel(
    title.uppercased(), font: context.font(.caption1, weight: .semibold),
    color: .secondaryText)
  #if os(macOS)
    heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
  #else
    heading.accessibilityTraits.insert(.header)
  #endif
  let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
  row.append(heading, share: 1)
  if let trailing { row.append(trailing) }
  return row
}

/// Preserve the anchor, the active query and the scroll position as choices arrive.
final class RequestPeopleSection: NativeSlot {
  private let button: ContentAction
  private let rows = NativeSlot()
  private weak var choices: RequestChoicesContent?
  private let popover = PullRequestPopover()

  init(title: String, action: String, in context: NativeViewContext) {
    button = ContentAction(action, symbol: "plus", iconOnly: true, in: context) {}
    super.init(frame: .zero)
    let heading = requestSectionHeading(title, trailing: button, in: context)
    content = NativeStack(spacing: Theme.Spacing.small, views: [heading, rows])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ body: NativeView, picker: (any RequestPicker)?, load: (@MainActor () -> Void)?,
    busy: Bool, in context: NativeViewContext
  ) {
    rows.content = body
    button.isHidden = picker == nil
    button.isEnabled = !busy && context.isEnabled
    guard let picker else {
      popover.close()
      return
    }
    choices?.show(picker, in: context)
    button.invoke = { [weak self] in
      guard let self else { return }
      present(picker, in: context)
      load?()
    }
  }

  private func present(_ picker: any RequestPicker, in context: NativeViewContext) {
    let body = picker.makeView(in: context)
    choices = body
    popover.present(body, size: picker.size, from: button, in: context)
  }
}
