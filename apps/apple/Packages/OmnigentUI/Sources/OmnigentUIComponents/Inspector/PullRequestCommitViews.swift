import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias RequestCommitTable = MacPullRequestCommitList
  private typealias RequestSinceTable = MacPullRequestSinceList
#else
  import UIKit
  private typealias RequestCommitTable = MobilePullRequestCommitList
  private typealias RequestSinceTable = MobilePullRequestSinceList
#endif

struct PullRequestCommitsList {
  let state: PullRequestCommitsState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestCommitContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommitContent)?.show(self, in: context)
  }
}

final class RequestCommitContent: NativeLayoutView {
  private let header = NativeSlot()
  private let search = NativeSlot()
  private let list = NativeSlot()
  private let controls = NativeStack()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let padded = NativeStack(insets: .init(Theme.Spacing.small), views: [search])
    controls.append(header)
    controls.append(padded)
    controls.append(contentDivider())
    let stack = NativeStack(views: [controls])
    stack.append(list, share: 1)
    addSubview(stack)
    identify("pr-commits")
  }

  func show(_ input: PullRequestCommitsList, in context: NativeViewContext) {
    let state = input.state
    let actions = input.actions
    controls.isHidden =
      state.isUnavailable || (state.commits.isEmpty && (state.error != nil || state.isLoading))
    if state.isUnavailable {
      message("Commits are unavailable.", in: context)
    } else if let error = state.error, state.commits.isEmpty {
      message(error, failure: true, in: context)
    } else if state.isLoading, state.commits.isEmpty {
      list.content = inspectorCentered(
        inspectorSpinner(),
        contentLabel(
          "Loading commits…",
          font: context.font(.callout), color: .secondaryText))
    } else {
      header.content = heading(state, in: context)
      let field = SearchField(
        "Find commits…",
        text: NativeValue(get: { state.query }, set: { actions.setCommitQuery?($0) }),
        escape: {
          guard !state.query.isEmpty else { return false }
          actions.setCommitQuery?("")
          return true
        })
      search.mount(field, in: context)
      (search.content as? BoundControl<SearchField>)?.control.describeContent("Find commits")
      let visible = PullRequestCommitRow.filter(state.commits, query: state.query)
      if state.commits.isEmpty {
        message("No commits", in: context)
      } else if visible.isEmpty {
        let among = state.hasMore ? " among the first \(state.limit)" : ""
        message(
          "No commits match \"\(state.query.trimmingCharacters(in: .whitespaces))\"\(among)",
          in: context)
      } else {
        let history = PullRequestCommitHistory(
          rows: visible, open: actions.openCommit, openInTab: actions.openCommitInTab)
        list.mount(RequestCommitTable(history: history), in: context)
      }
    }
    requestLayout()
  }

  private func heading(_ state: PullRequestCommitsState, in context: NativeViewContext)
    -> NativeView
  {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    row.append(contentLabel("History", font: context.font(.headline)))
    let title = state.commits.count == 1 ? "1 commit" : "\(state.commits.count) commits"
    row.append(contentLabel(title, font: context.font(.callout, weight: .medium)))
    row.appendSpace()
    if state.hasMore {
      row.append(
        contentLabel(
          "History limited to \(state.limit) commits", font: context.font(.caption1),
          color: .secondaryText), share: 1)
    }
    let column = NativeStack(views: [row, contentDivider()])
    if let error = state.error {
      let label = contentLabel(
        error, font: context.font(.caption1), color: Theme.failure.resolve(in: context))
      column.append(NativeStack(insets: .init(Theme.Spacing.small), views: [label]))
      column.append(contentDivider())
    }
    return column
  }

  private func message(_ text: String, failure: Bool = false, in context: NativeViewContext) {
    let label = contentLabel(
      text, font: context.font(.callout),
      color: failure ? Theme.failure.resolve(in: context) : .secondaryText)
    list.content = NativeStack(insets: .init(Theme.Spacing.medium), views: [label])
  }
}

struct PullRequestCommitBar {
  let state: PullRequestCommitBarState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      alignment: .center)
    if let back = actions.backToCommits {
      let button = ContentAction("Back", in: context, action: back)
      button.describeContent("Back to commits")
      row.append(button)
    }
    let title = contentLabel(state.title ?? "Commit", font: context.font(.callout), lines: 1)
    title.explain(state.title)
    row.append(title, share: 1)
    row.append(
      contentLabel(
        String(state.sha.prefix(7)),
        font: .monospacedSystemFont(ofSize: context.font(.caption1).pointSize, weight: .regular),
        color: .secondaryText))
    func step(_ label: String, _ symbol: String, _ sha: String?) {
      let button = ContentAction(label, symbol: symbol, iconOnly: true, in: context) {
        if let sha { actions.openCommit?(sha) }
      }
      button.isEnabled = context.isEnabled && sha != nil
      row.append(button)
    }
    step("Previous commit", "chevron.up", state.previous)
    step("Next commit", "chevron.down", state.next)
    return row.named("pr-commit-bar")
  }
}

/// The list is requested only when the picker opens.
struct PullRequestChangesSincePicker {
  let state: PullRequestChangesSinceState
  let actions: PullRequestChangesActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestSincePicker(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestSincePicker)?.show(self, in: context)
  }
}

final class RequestSincePicker: NativeSlot {
  private let popover = PullRequestPopover()
  private let list = NativeSlot()

  func show(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    let button =
      content as? ContentAction
      ?? ContentAction(
        input.state.label, symbol: "chevron.down",
        in: context
      ) {}
    button.describeContent("Changes since")
    button.explain("Changes since")
    button.identify("pr-changes-since")
    button.isEnabled = context.isEnabled
    #if os(macOS)
      button.title = input.state.label
      button.imagePosition = .imageTrailing
      button.setAccessibilityValue(input.state.label)
    #else
      button.configuration?.title = input.state.label
      button.configuration?.imagePlacement = .trailing
      button.accessibilityValue = input.state.label
    #endif
    button.invoke = { [weak self, weak button] in
      guard let self, let button else { return }
      if popover.isShown {
        popover.close()
      } else {
        refresh(input, in: context)
        popover.present(
          list, size: list.contentSizeThatFits(), from: button, compact: true, in: context)
        input.actions.openSince?()
      }
    }
    if button !== content { content = button }
    if popover.isShown { refresh(input, in: context) }
  }

  private func refresh(_ input: PullRequestChangesSincePicker, in context: NativeViewContext) {
    let table = RequestSinceTable(state: input.state) { [weak self] sha in
      input.actions.setSince?(sha)
      self?.popover.close()
    }
    list.mount(table, in: context)
    popover.resize(list.contentSizeThatFits())
  }
}
