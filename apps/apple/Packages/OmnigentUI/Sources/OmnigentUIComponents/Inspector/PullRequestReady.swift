import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The page owns unfinished edits. Only the active section mounts a table and an editor.
final class ReadyRequest: NativeLayoutView {
  @Observable fileprivate final class Drafts {
    var description: PullRequestDescriptionDraft?
    var comment = ""
    var tab = PullRequestDetailTab.summary
  }

  private var drafts = Drafts()
  private let header = NativeSlot(frame: .zero)
  private let tabs = NativeSlot(frame: .zero)
  private let body = NativeSlot(frame: .zero)
  private var labels: [String] = []
  private var page: PullRequestDetailViewState?
  private var extras = PullRequestPanelExtras()
  private var open: (@MainActor (URL) -> Void)?
  private var context = NativeViewContext()
  private var displayed: PullRequestDetailTab?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let strip = NativeStack(
      insets: .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium), views: [tabs])
    let stack = NativeStack(views: [header, strip, contentDivider()])
    stack.append(body, share: 1)
    addSubview(stack)
  }

  func show(
    _ page: PullRequestDetailViewState, extras: PullRequestPanelExtras,
    open: (@MainActor (URL) -> Void)?, in context: NativeViewContext
  ) {
    let changed = self.page?.url != page.url
    let showChanges = extras.opensChanges && (!self.extras.opensChanges || changed)
    if changed {
      drafts = Drafts()
      displayed = nil
    }
    self.page = page
    self.extras = extras
    self.open = open
    self.context = context
    let heading = PullRequestDetailHeader(state: page, extras: extras)
    if let current = header.content {
      heading.update(current, in: context)
    } else {
      header.content = heading.makeView(in: context)
    }
    if showChanges { drafts.tab = .changes }
    let items = PullRequestDetailTab.allCases
    let titles = items.map { $0.title(page) }
    if labels != titles || changed {
      labels = titles
      let binding = NativeValue(
        get: { [drafts] in items.firstIndex(of: drafts.tab) ?? 0 },
        set: { [weak self] index in
          guard items.indices.contains(index), let self else { return }
          self.drafts.tab = items[index]
          self.updateBody()
        })
      tabs.content = ContentSegments(
        "Pull request", labels: titles, selection: binding, in: context)
    }
    updateBody()
    if showChanges { extras.actions.changesOpened?() }
  }

  private func updateBody() {
    guard let page else { return }
    switch drafts.tab {
    case .summary:
      let draft = NativeValue(
        get: { [drafts] in drafts.description }, set: { [drafts] in drafts.description = $0 })
      let summary = PullRequestSummaryView(state: page, extras: extras, open: open, draft: draft)
      if displayed == .summary, let view = body.content {
        summary.update(view, in: context)
      } else {
        body.content = summary.makeView(in: context)
      }
    case .comments:
      let draft = NativeValue(
        get: { [drafts] in drafts.comment }, set: { [drafts] in drafts.comment = $0 })
      let comments = PullRequestCommentsView(
        state: page, extras: extras, open: open, keptDraft: draft)
      if displayed == .comments, let view = body.content {
        comments.update(view, in: context)
      } else {
        body.content = comments.makeView(in: context)
      }
    case .changes:
      body.content =
        extras.changes?(displayed == .changes ? body.content : nil, context)
        ?? requestNotice(
          "Changes", symbol: "plus.forwardslash.minus",
          message: "The pull request's changes appear here.", in: context)
    }
    displayed = drafts.tab
  }
}

struct PullRequestAccountPicker {
  let title: String
  let accounts: [PullRequestAccountChoice]
  let isBusy: Bool
  let choose: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let current = accounts.first(where: \.selected)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel(title, font: context.font(.body)))
    let picker = contentMenu(
      current?.title ?? "Choose an account", symbol: "chevron.down",
      iconOnly: false, in: context
    ) {
      accounts.map { account in
        .action(
          .init(title: account.title, symbol: account.selected ? "checkmark" : nil) {
            if !account.login.isEmpty { choose(account.login) }
          })
      }
    }
    picker.isEnabled = context.isEnabled && !isBusy
    picker.describeContent("\(title), \(current?.title ?? "Choose an account")")
    row.append(picker.named("pr-account"))
    return row
  }
}
