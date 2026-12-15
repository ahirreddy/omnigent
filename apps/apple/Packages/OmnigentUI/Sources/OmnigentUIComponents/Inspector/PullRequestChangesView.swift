public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every file's diff in one scroll beside a resizable tree, or the commit history.
public struct PullRequestChangesView {
  let state: PullRequestChangesState
  let actions: PullRequestChangesActions

  /// Creates the tab.
  public init(state: PullRequestChangesState, actions: PullRequestChangesActions) {
    self.state = state
    self.actions = actions
  }

  var showsCommits: Bool {
    if case .commits = state.body { return true }
    return false
  }

  var showsToolbar: Bool {
    state.showsFileControls || state.offersCommits || state.isLoadingThreads
      || state.canNavigateThreads
  }

  /// Builds the native tab.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestChangesContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes the mounted tree, diff, search fields and commit selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestChangesContent)?.show(self, in: context)
  }
}

private final class RequestChangesContent: NativeLayoutView {
  private enum SidebarChoice { case automatic, shown, hidden }

  private var input: PullRequestChangesView?
  private var context = NativeViewContext()
  private var sidebarChoice = SidebarChoice.automatic
  private let width = NativeValue<CGFloat>.local(192)
  private var inlineFilterOpen = false
  private let findFocused = NativeValue<Bool>.local(false)
  private let notices = NativeSlot()
  private let bar = PullRequestChangesToolbar(frame: .zero)
  private let inline = NativeSlot()
  private let filter = NativeSlot()
  private let commit = NativeSlot()
  private let tree = NativeSlot()
  private let divider = contentDivider(vertical: true)
  private let document = NativeSlot()
  private var showingDiff = false
  private let failure = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("pr-changes")
    inline.content = NativeStack(views: [filter, contentDivider()])
    let row = NativeStack(.horizontal, views: [tree, divider])
    row.append(document, share: 1)
    let column = NativeStack(views: [notices, bar, inline, commit])
    column.append(row, share: 1)
    column.append(failure)
    addSubview(column)
    #if os(iOS)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        guard view.sidebarChoice == .automatic, let input = view.input else { return }
        view.inlineFilterOpen = !view.showsSidebar && !input.state.pathFilter.isEmpty
        view.refreshSidebar(input)
      }
    #endif
  }

  private var showsSidebar: Bool {
    switch sidebarChoice {
    case .automatic:
      #if os(iOS)
        traitCollection.horizontalSizeClass != .compact
      #else
        true
      #endif
    case .shown: true
    case .hidden: false
    }
  }

  func show(_ input: PullRequestChangesView, in context: NativeViewContext) {
    self.input = input
    self.context = context
    notices.content = input.notices(in: context)
    if let state = input.state.commitBar {
      let heading = PullRequestCommitBar(state: state, actions: input.actions).makeView(in: context)
      commit.content = NativeStack(views: [heading, contentDivider()])
    } else {
      commit.content = nil
    }
    refreshSidebar(input)
    updateDocument(input)
    failure.content = input.localCommentFailure(in: context)
    requestLayout()
  }

  private func toggleSidebar() {
    guard let input else { return }
    sidebarChoice = showsSidebar ? .hidden : .shown
    inlineFilterOpen = !showsSidebar && !input.state.pathFilter.isEmpty
    refreshSidebar(input)
  }

  private func toggleInlineFilter() {
    guard let input else { return }
    inlineFilterOpen.toggle()
    if !inlineFilterOpen { input.actions.setPathFilter?("") }
    refreshSidebar(input)
  }

  private func refreshSidebar(_ input: PullRequestChangesView) {
    bar.isHidden = !input.showsToolbar
    if input.showsToolbar {
      let controls = PullRequestChangesToolbar.Controls(
        sidebar: showsSidebar, inline: inlineFilterOpen,
        toggleSidebar: { [weak self] in self?.toggleSidebar() },
        toggleInline: { [weak self] in self?.toggleInlineFilter() }, focus: findFocused)
      bar.show(input, controls: controls, in: context)
    }
    inline.isHidden =
      showsSidebar || !inlineFilterOpen || !input.state.offersFilter || input.showsCommits
    if !inline.isHidden {
      PullRequestPathFilterField(value: input.state.pathFilter, set: input.actions.setPathFilter)
        .show(in: filter, context: context)
    }
    tree.isHidden = !showsSidebar || input.showsCommits
    divider.isHidden = tree.isHidden
    if !tree.isHidden {
      let sidebar = PullRequestChangesSidebar(
        state: input.state, actions: input.actions, width: width)
      if let current = tree.content {
        sidebar.update(current, in: context)
      } else {
        tree.content = sidebar.makeView(in: context)
      }
    }
    invalidateMeasurement()
  }

  private func updateDocument(_ input: PullRequestChangesView) {
    switch input.state.body {
    case .commits(let state):
      showingDiff = false
      let commits = PullRequestCommitsList(state: state, actions: input.actions)
      if let current = document.content as? RequestCommitContent {
        commits.update(current, in: context)
      } else {
        document.content = commits.makeView(in: context)
      }
    case .message(let text, let loading, let action):
      showingDiff = false
      let body = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large),
        alignment: .center)
      if loading { body.append(inspectorSpinner()) }
      body.append(contentLabel(text, font: context.font(.callout), color: .secondaryText))
      if let action { body.append(ContentAction(action.title, in: context, action: action.run)) }
      document.content = inspectorCentered(body)
    case .diff(let diff):
      let list = StackedDiffList(content: diff, actions: input.actions.diff)
      if showingDiff, let current = document.content {
        list.update(current, in: context)
      } else {
        document.content = list.makeView(in: context)
      }
      showingDiff = true
    }
  }

  private var canFind: Bool {
    input?.state.find != nil && input?.actions.setFindOpen != nil && !context.isTabContentHidden
      && context.isEnabled
  }

  @objc private func openFind() {
    guard let input, canFind else { return }
    findFocused.value = true
    input.actions.setFindOpen?(true)
    if input.state.find?.isOpen == true { refreshSidebar(input) }
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if canFind, !isHiddenOrHasHiddenAncestor,
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
        event.charactersIgnoringModifiers?.lowercased() == "f"
      {
        openFind()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard canFind else { return [] }
      let command = UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(openFind))
      command.discoverabilityTitle = "Find in Changes"
      return [command]
    }
  #endif
}

extension PullRequestChangesView {
  fileprivate func notices(in context: NativeViewContext) -> NativeView {
    let column = NativeStack()
    func row() -> NativeStack {
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
        alignment: .center)
      column.append(row)
      column.append(contentDivider())
      return row
    }
    if state.reviewNotice != nil || state.hasMoreThreads {
      let notice = row()
      if state.hasMoreThreads, let load = actions.loadMoreThreads {
        notice.append(ContentAction("Load more conversations", in: context, action: load))
      }
      if let text = state.reviewNotice {
        notice.append(
          contentLabel(
            text, font: context.font(.callout), color: Theme.failure.resolve(in: context)),
          share: 1)
      }
    }
    if let text = state.listingNotice {
      row().append(
        contentLabel(text, font: context.font(.callout), color: .secondaryText), share: 1)
    }
    if let text = state.coverageNote {
      row().append(
        contentLabel(text, font: context.font(.caption1), color: .secondaryText), share: 1)
    }
    if state.showsResetNotice {
      let reset = row().named("pr-viewed-reset")
      reset.append(
        contentLabel(
          "New commits since you last viewed — changed files lost their viewed marks.",
          font: context.font(.callout), color: .secondaryText), share: 1)
      if let dismiss = actions.dismissResetNotice {
        reset.append(ContentAction("Dismiss", in: context, action: dismiss))
      }
    }
    return column
  }

  fileprivate func localCommentFailure(in context: NativeViewContext) -> NativeView? {
    guard state.localCommentsFailed else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    row.append(
      contentLabel("Local comments could not be loaded.", font: context.font(.callout)), share: 1)
    if let retry = actions.retryLocalComments {
      row.append(ContentAction("Retry", in: context, action: retry))
    }
    return row
  }
}
