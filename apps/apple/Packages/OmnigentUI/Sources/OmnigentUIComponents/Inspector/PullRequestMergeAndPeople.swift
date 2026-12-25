import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
    if identity != target { (target, awaitingMethods) = (identity, false) }
    if case .ready = merge {} else { awaitingMethods = false }
    let column = NativeStack(spacing: Theme.Spacing.small, alignment: .start)
    switch merge {
    case .autoMerge:
      column.append(
        prLabel(
          "This pull request will merge automatically when all requirements are met.",
          color: .primaryText, in: context))
      if let disable = extras.actions.disableAutoMerge {
        column.append(
          prAction(
            "Disable Auto-Merge", enabled: context.isEnabled && !extras.isBusy, in: context,
            action: disable))
      }
    case .checking(let hint):
      let row = prRow([inspectorSpinner(compact: true)])
      row.append(prLabel(hint, in: context), share: 1)
      column.append(row)
    case .blocked(let hint):
      column.append(button(state, merge: merge, extras: extras, blocked: true, in: context))
      column.append(prLabel(hint, in: context))
    case .ready(let hint):
      if !state.mergeAccounts.isEmpty, let choose = extras.actions.setAccount {
        column.append(
          prAccountPicker(
            title: "Merge as", accounts: state.mergeAccounts, selected: identity.account,
            isBusy: extras.isBusy, in: context, choose: choose))
      }
      let unknown = !state.mergeAccounts.isEmpty && identity.account == nil
      column.append(button(state, merge: merge, extras: extras, blocked: unknown, in: context))
      if let hint { column.append(prLabel(hint, in: context)) }
    }
    content = column
    if awaitingMethods { showMethods(state, identity: identity, extras: extras, in: context) }
  }

  private func button(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, blocked: Bool, in context: NativeViewContext
  ) -> NativeView {
    let button = prAction(
      "Merge…", symbol: "arrow.triangle.merge", id: "pr-merge",
      enabled: !blocked && context.isEnabled && !extras.isBusy && extras.actions.merge != nil,
      in: context
    ) { [weak self] in
      guard let self else { return }
      awaitingMethods = true
      extras.actions.loadMergeMethods?()
      show(state, merge: merge, extras: extras, in: context)
    }
    button.setFilledTint(PullRequestStatusIcon.color(.ready).resolve(in: context))
    let row = prRow([button])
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
        prLabel(message, color: Theme.failure.resolve(in: context), in: context))
    }
    guard case .loaded(let methods) = extras.mergeMethods, !methods.isEmpty, !extras.isBusy else {
      return
    }
    awaitingMethods = false
    let title = "Merge pull request \(state.numberLabel)?"
    let message =
      "“\(state.title)” will be merged\(identity.account.map { " as \($0)" } ?? ""). "
      + "This can't be undone."
    var anchor = context
    anchor.presentationAnchor = self
    var choices = methods.map { method in
      NativeChoice(method.title) { [weak self] in
        guard self?.target == identity else { return }
        if let account = identity.account, let mergeAs = extras.actions.mergeAs {
          mergeAs(method.id, account)
        } else {
          extras.actions.merge?(method.id)
        }
      }
    }
    choices.append(NativeChoice("Cancel", role: .cancel) {})
    anchor.choose(title, message: message, choices: choices)
  }
}

private func chipMenuHost(
  _ view: NativeView, title: String, enabled: Bool, action: @escaping @MainActor () -> Void
) -> NativeView {
  ContentMenuHost(view) { _ in [.action(.init(title: title, enabled: enabled, run: action))] }
}

private func prReviewerChip(_ chip: PullRequestChip, in context: NativeViewContext) -> NativeView {
  let row = prRow([contentIcon(chip.systemImage ?? "person", color: .secondaryText)])
  row.append(
    prLabel(chip.title, style: .body, color: .primaryText, lines: 1, in: context), share: 1)
  if let detail = chip.detail {
    row.append(prLabel(detail, style: .caption1, lines: 1, in: context))
  }
  return row
}

private func prTagChip(_ chip: PullRequestChip, in context: NativeViewContext) -> NativeView {
  let tint =
    chip.color.map { NativeColor(hex: $0) } ?? NativeColor.secondaryText.resolved(in: context)
  let label = prLabel(
    chip.title, style: .caption1, weight: .medium, color: .primaryText, lines: 1, in: context)
  let pill = NativeStack(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny), views: [label])
  pill.setSurface(
    background: tint.withAlphaComponent(0.18), border: tint.withAlphaComponent(0.5),
    borderWidth: 1, cornerRadius: ceil(label.contentSizeThatFits().height + 4) / 2)
  pill.setToolTip(chip.detail ?? chip.title)
  return pill
}

protocol PeopleSectionMountable {
  func makeView(in context: NativeViewContext) -> RequestPeopleSection
  func update(_ view: RequestPeopleSection, in context: NativeViewContext)
}

extension PeopleSectionMountable {
  func mount(in slot: NativeSlot, context: NativeViewContext) {
    update(slot.reuse { makeView(in: context) }, in: context)
  }
}

struct PullRequestReviewersSection: PeopleSectionMountable {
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
    if reviewers.isEmpty { rows.append(prLabel("No reviewers assigned.", in: context)) }
    let enabled = context.isEnabled && !extras.isBusy
    for reviewer in reviewers {
      let line = prReviewerChip(reviewer, in: context)
      guard canEdit, let edit = extras.actions.setReviewer else {
        rows.append(line)
        continue
      }
      let pending = requested.contains(reviewer.id)
      let subject = reviewer.id.hasPrefix("team:") ? "Team \(reviewer.title)" : reviewer.title
      let row = prRow()
      row.append(line, share: 1)
      row.append(
        prIconAction(
          pending ? "Withdraw review request from \(subject)" : "Re-request review from \(subject)",
          symbol: pending ? "xmark" : "arrow.clockwise",
          help: pending ? "Withdraw review request" : "Re-request review", enabled: enabled,
          in: context
        ) { edit(reviewer.id, !pending) })
      rows.append(
        chipMenuHost(
          row, title: pending ? "Withdraw Review Request" : "Re-request Review", enabled: enabled
        ) { edit(reviewer.id, !pending) })
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadReviewers,
      busy: extras.isBusy, in: context)
  }
}

struct PullRequestLabelsSection: PeopleSectionMountable {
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
    let enabled = context.isEnabled && !extras.isBusy
    let rows = FlowLayout(spacing: Theme.Spacing.extraSmall)
    if labels.isEmpty { rows.addSubview(prLabel("None yet", in: context)) }
    for label in labels {
      let chip = prTagChip(label, in: context)
      if canEdit, let edit = extras.actions.setLabel {
        rows.addSubview(
          chipMenuHost(chip, title: "Remove Label", enabled: enabled) { edit(label.id, false) })
      } else {
        rows.addSubview(chip)
      }
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadLabels,
      busy: extras.isBusy, in: context)
  }
}

func requestSectionHeading(
  _ title: String, trailing: NativeView? = nil, in context: NativeViewContext
) -> NativeStack {
  let heading = prLabel(title.uppercased(), style: .caption1, weight: .semibold, in: context)
  heading.configureAccessibility(role: .header)
  let row = prRow()
  row.append(heading, share: 1)
  if let trailing { row.append(trailing) }
  return row
}

final class RequestPeopleSection: NativeSlot {
  private let button: ContentAction
  private let rows = NativeSlot()
  private weak var choices: RequestChoicesContent?
  private let popover = PullRequestPopover()

  init(title: String, action: String, in context: NativeViewContext) {
    button = prIconAction(action, symbol: "plus", in: context) {}
    super.init(frame: .zero)
    content = NativeStack(
      spacing: Theme.Spacing.small,
      views: [requestSectionHeading(title, trailing: button, in: context), rows])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(
    _ body: NativeView, picker: (any RequestPicker)?, load: (@MainActor () -> Void)?,
    busy: Bool, in context: NativeViewContext
  ) {
    (rows.content, button.isHidden, button.isEnabled) = (
      body, picker == nil, !busy && context.isEnabled
    )
    guard let picker else {
      popover.close()
      return
    }
    choices?.show(picker, in: context)
    button.invoke = { [weak self] in
      guard let self else { return }
      let view = picker.makeView(in: context)
      choices = view
      popover.present(view, size: picker.size, from: button, in: context)
      load?()
    }
  }
}
