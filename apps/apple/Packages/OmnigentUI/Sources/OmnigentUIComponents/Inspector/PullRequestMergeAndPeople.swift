import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only present a confirmation after the provider has supplied the available methods.
final class RequestMergeContent: NativeSlot {
  private struct Target: Equatable {
    let url: String
    let account: String?
  }

  private var target: Target?
  private var awaitingMethods = false

  func show(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, in context: NativeViewContext
  ) {
    let selectedAccount = state.account.flatMap { login in
      state.mergeAccounts.contains { $0.login == login } ? login : nil
    }
    let identity = Target(url: state.url, account: selectedAccount)
    if identity != target {
      target = identity
      awaitingMethods = false
    }
    if case .ready = merge {} else { awaitingMethods = false }
    let column = NativeStack(spacing: Theme.Spacing.small, alignment: .start)
    switch merge {
    case .autoMerge:
      column.append(
        contentLabel(
          "This pull request will merge automatically when all requirements are met.",
          font: context.font(.callout)))
      if let disable = extras.actions.disableAutoMerge {
        let action = ContentAction("Disable Auto-Merge", in: context, action: disable)
        action.isEnabled = context.isEnabled && !extras.isBusy
        column.append(action)
      }
    case .checking(let hint):
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      row.append(inspectorSpinner(compact: true))
      row.append(note(hint, in: context), share: 1)
      column.append(row)
    case .blocked(let hint):
      column.append(button(state, merge: merge, extras: extras, blocked: true, in: context))
      column.append(note(hint, in: context))
    case .ready(let hint):
      if !state.mergeAccounts.isEmpty, let choose = extras.actions.setAccount {
        column.append(
          PullRequestAccountPicker(
            title: "Merge as", accounts: state.mergeAccounts, selected: identity.account,
            isBusy: extras.isBusy, choose: choose
          ).makeView(in: context))
      }
      let unknown = !state.mergeAccounts.isEmpty && identity.account == nil
      column.append(button(state, merge: merge, extras: extras, blocked: unknown, in: context))
      if let hint { column.append(note(hint, in: context)) }
    }
    content = column
    if awaitingMethods { showMethods(state, identity: identity, extras: extras, in: context) }
  }

  private func note(_ text: String, in context: NativeViewContext) -> NativeView {
    contentLabel(text, font: context.font(.callout), color: .secondaryText)
  }

  private func button(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, blocked: Bool, in context: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let button = ContentAction(
      "Merge…", symbol: "arrow.triangle.merge", in: context
    ) { [weak self] in
      guard let self else { return }
      awaitingMethods = true
      extras.actions.loadMergeMethods?()
      show(state, merge: merge, extras: extras, in: context)
    }
    let tint = PullRequestStatusIcon.color(.ready).resolve(in: context)
    #if os(macOS)
      button.isBordered = true
      button.bezelColor = tint
      button.contentTintColor = nil
    #else
      button.configuration?.background.backgroundColor = tint
      button.configuration?.baseForegroundColor = .white
    #endif
    button.identify("pr-merge")
    button.isEnabled =
      !blocked && context.isEnabled && !extras.isBusy && extras.actions.merge != nil
    row.append(button)
    if awaitingMethods && (extras.mergeMethods == .loading || extras.isBusy) {
      row.append(inspectorSpinner(compact: true))
    }
    return row
  }

  private func showMethods(
    _ state: PullRequestDetailViewState, identity: Target,
    extras: PullRequestPanelExtras, in context: NativeViewContext
  ) {
    if case .failed(let message) = extras.mergeMethods {
      (content as? NativeStack)?.append(
        contentLabel(
          message, font: context.font(.callout),
          color: Theme.failure.resolve(in: context)))
    }
    guard case .loaded(let methods) = extras.mergeMethods, !methods.isEmpty, !extras.isBusy else {
      return
    }
    awaitingMethods = false
    let title = "Merge pull request \(state.numberLabel)?"
    let message =
      "“\(state.title)” will be merged\(identity.account.map { " as \($0)" } ?? ""). "
      + "This can't be undone."
    confirm(title, message: message, methods: methods) { [weak self] method in
      guard self?.target == identity else { return }
      if let account = identity.account, let mergeAs = extras.actions.mergeAs {
        mergeAs(method.id, account)
      } else {
        extras.actions.merge?(method.id)
      }
    }
  }

  private func confirm(
    _ title: String, message: String, methods: [PullRequestChip],
    choose: @escaping @MainActor (PullRequestChip) -> Void
  ) {
    #if os(macOS)
      guard let owner = unsafe window, owner.attachedSheet == nil else { return }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      for method in methods {
        let button = alert.addButton(withTitle: method.title)
        button.keyEquivalent = ""
      }
      let cancel = alert.addButton(withTitle: "Cancel")
      cancel.keyEquivalent = "\r"
      alert.beginSheetModal(for: owner) { response in
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        if methods.indices.contains(index) { choose(methods[index]) }
      }
    #else
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for method in methods {
        alert.addAction(UIAlertAction(title: method.title, style: .default) { _ in choose(method) })
      }
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
      containingController?.present(alert, animated: true)
    #endif
  }
}

// MARK: - PullRequestPeopleViews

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
