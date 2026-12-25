import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentServices
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
extension TabMenuEntry {
  static func item(
    _ title: String, symbol: String? = nil, enabled: Bool = true,
    _ action: @escaping VoidAction = {}
  ) -> Self { .action(.init(title: title, symbol: symbol, enabled: enabled, run: action)) }
}
enum PullRequestPanelSlots {
  static func imageReader(_ panel: PanelStore) -> PullRequestImageReader? {
    guard let url = panel.openPullRequest, let scope = panel.attachmentViewer(for: url) else {
      return nil
    }
    let usesHost = panel.imageScope(for: url) == scope
    return PullRequestImageReader(
      server: scope.server, user: scope.user, session: panel.sessionID, pullRequest: url,
      readsThroughHost: usesHost,
      isCurrent: {
        panel.attachmentViewer(for: url) == scope
          && (panel.imageScope(for: url) == scope) == usesHost
      },
      read: { image in
        try await panel.readPullRequestImage(
          image, on: url, scope: scope, readsThroughHost: usesHost
        ) { address in
          guard let attachment = PullRequestMarkdownAttachment(address) else {
            throw CoreError.InvalidState(message: "Unsupported pull request image.")
          }
          return try await PublicPullRequestImage.read(attachment.id)
        }
      })
  }
  static func extras(
    _ panel: PanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake,
    openCommitInTab: IDAction? = nil, openStackMember: IDAction? = nil,
    in context: ViewContext = .init()
  ) -> PullRequestPanelExtras {
    var extras = PullRequestPanelExtras()
    extras.detail = PullRequestDetailAdapter.content(panel, canEdit: canEdit, sandbox: sandbox)
    extras.rows = PullRequestAdapter.rows(panel, sandbox: sandbox)
    (extras.imageReader, extras.provider) = (imageReader(panel), PullRequestAdapter.wording(panel))
    extras.notSyncedHint = PullRequestAdapter.notSyncedHint(panel, sandbox: sandbox)
    if canEdit {
      extras.accountChoices = PullRequestDetailAdapter.unresolvedAccountChoices(panel.detail)
      if sandbox == .awake {
        let remotes = panel.workspaceBaseRemotes
        extras.baseRemotes = remotes.map {
          PullRequestChip(
            id: $0.name, title: "\($0.name) · \($0.repository)",
            systemImage: $0.selected ? "checkmark" : nil)
        }
        extras.setBaseRemote = asyncAction { name in
          if let remote = remotes.first(where: { $0.name == name }) {
            await panel.setBaseRemote(remote)
          }
        }
      }
    }
    extras.reviewersTruncated = panel.reviewCandidates.value?.hasMore == true
    if panel.openPullRequest != nil {
      extras.changes = PullRequestChangesAdapter.view(
        panel, canEdit: canEdit, openCommitInTab: openCommitInTab)
    }
    let openMember = openStackMember ?? asyncAction { await panel.showPullRequest($0) }
    if panel.offersPullRequestStack || (canEdit && !panel.offeredLifecycleChanges.isEmpty) {
      extras.lifecycle = lifecycleMenu(panel, canEdit: canEdit, open: openMember, in: context)
    }
    if panel.usesHostPullRequests {
      extras.discovery = discoveryView(panel, open: openMember, in: context)
      if canEdit, panel.serves("SearchReviewers") {
        extras.searchReviewers = { await panel.searchReviewers($0) }
      }
    }
    if canEdit, let scope = panel.editorCompletionScope {
      extras.markdownSearch = PullRequestMarkdownSearch(scope: scope) { references, text in
        guard panel.editorCompletionScope == scope else { return [] }
        let rows = await panel.editorCompletions(references: references, text: text)
        guard panel.editorCompletionScope == scope else { return [] }
        return rows.map { PullRequestMarkdownChoice(insert: $0.insert, title: $0.title) }
      }
    }
    let env = context.setting(\.pullRequestMarkdownSearch, extras.markdownSearch)
    extras.commentTools = {
      PublishedCommentControl.view(panel, canEdit: canEdit, thread: nil, id: $0, in: env)
    }
    if canEdit, panel.offersEnableAutoMerge {
      let row = Slot()
      if let options = panel.mergeOptions.value, let selected = options.defaultMethod,
        options.methods.contains(selected), let pr = panel.openPR
      {
        let rowEnv = env.setting(\.presentationAnchor, row)
        row.content = contentMenu(
          "Enable auto-merge…", symbol: nil, iconOnly: false,
          in: rowEnv.enabled(pr.headSha != nil && !panel.isPullRequestBusy)
        ) {
          mergeMethods(options).map { choice in
            .item(choice.title) {
              guard let head = pr.headSha, let method = mergeMethod(choice.id) else { return }
              rowEnv.confirm(
                "Turn on auto-merge for #\(pr.number)?",
                message:
                  "GitHub will merge this revision automatically after the branch’s requirements are met.",
                accept: choice.title,
                action: asyncAction { await panel.enableAutoMerge(method, on: pr.url, head: head) })
            }
          }
        }
      } else if panel.mergeOptions == .idle {
        row.attachmentDidChange = asyncAction { [weak row] attached in
          guard attached else { return }
          row?.attachmentDidChange = nil
          await panel.loadMergeOptions()
        }
      }
      extras.autoMerge = row
    }
    if panel.offersPendingReview || !panel.immediateReviewEvents.isEmpty {
      extras.pendingReview = PendingReviewMenu(panel: panel, canEdit: canEdit).makeView(in: env)
    }
    if panel.replacesDirectMerge {
      extras.mergeQueue = mergeQueueView(panel, canEdit: canEdit, in: env)
    }
    (extras.opensChanges, extras.isBusy) = (panel.opensChangesTab, panel.isPullRequestBusy)
    extras.labelsTruncated = panel.repositoryLabels.value?.hasMore == true
    extras.showsLastLoadedDetail = panel.showsLastLoadedHostDetail
    extras.hostAvailability = panel.reportedHostAvailability
    extras.labelChoices = choices(panel.repositoryLabels) {
      $0.labels.map(PullRequestDetailViewState.labelChip)
    }
    extras.reviewerChoices = choices(panel.availableReviewerChoices) {
      $0.candidates.map {
        PullRequestChip(
          id: PullRequestDetailAdapter.reviewerID(login: $0.login, kind: $0.kind), title: $0.login,
          detail: $0.name, systemImage: $0.kind == .team ? "person.2" : "person")
      }
    }
    extras.mergeMethods = choices(panel.mergeOptions, mergeMethods)
    if panel.hasUnconfirmedPullRequestWrite {
      extras.acknowledgeWrite = panel.acknowledgePullRequestWrite
    }
    extras.hostStatusChanged = asyncAction { availability in
      guard panel.observeHostAvailability(availability) else { return }
      if panel.pullRequests == .idle {
        await panel.reloadDetail()
      } else {
        await panel.refreshPullRequestsIfShown()
      }
    }
    (extras.error, extras.actions) = (panel.editError?.message, actions(panel, canEdit: canEdit))
    return extras
  }
  private static func actions(_ panel: PanelStore, canEdit: Bool) -> PullRequestPanelActions {
    var act = PullRequestPanelActions()
    act.select = asyncAction { await panel.showPullRequest($0) }
    act.watch = { await panel.watch(.panel, resumed: $0) }
    (act.showList, act.dismissError) = (panel.showPullRequestList, panel.dismissEditError)
    act.changesOpened = panel.changesTabOpened
    act.refresh = asyncAction {
      await panel.reloadPullRequests()
      await panel.reloadDetail()
    }
    guard canEdit else { return act }
    act.link = callbackAction(panel.linkPullRequest)
    act.unlink = asyncAction(panel.unlinkPullRequest)
    act.loadLabels = asyncAction(panel.loadRepositoryLabels)
    act.loadReviewers = asyncAction(panel.loadReviewCandidates)
    act.loadMergeMethods = asyncAction(panel.loadMergeOptions)
    act.setAccount = asyncAction(panel.setAccount)
    act.disableAutoMerge = asyncAction(panel.disableAutoMerge)
    act.comment = callbackAction(panel.postComment)
    act.setLabel = asyncAction { await panel.setLabel($0, added: $1) }
    act.commentProblem = { reviewCommentProblem(body: $0) }
    act.editDetails = callbackAction { await panel.updateDetails(title: $0, body: $1) }
    act.attach = callbackAction { await PullRequestAttachments.upload($0, to: panel) }
    act.setReviewer = asyncAction { id, request in
      if let target = PullRequestDetailAdapter.reviewerTarget(id) {
        await panel.setReviewer(target, requested: request)
      }
    }
    act.merge = asyncAction {
      if let method = mergeMethod($0) { await panel.mergePullRequest(method) }
    }
    act.mergeAs = asyncAction { id, account in
      if let method = mergeMethod(id) { await panel.mergePullRequest(method, as: account) }
    }
    return act
  }
  static func mergeMethods(_ options: MergeOptions) -> [PullRequestChip] {
    let ordered =
      options.defaultMethod.map { method in [method] + options.methods.filter { $0 != method } }
      ?? options.methods
    return ordered.map {
      $0 == .squash
        ? PullRequestChip(id: "squash", title: "Squash and Merge")
        : $0 == .merge
          ? PullRequestChip(id: "merge", title: "Create a Merge Commit")
          : PullRequestChip(id: "rebase", title: "Rebase and Merge")
    }
  }
  static func mergeMethod(_ id: String) -> MergeMethod? {
    id == "squash" ? .squash : id == "merge" ? .merge : id == "rebase" ? .rebase : nil
  }
  private static func choices<Value>(_ load: Load<Value>, _ map: (Value) -> [PullRequestChip])
    -> PullRequestChoices
  {
    if case .idle = load { return .idle }
    return load.project(
      loading: .loading, failed: { .failed($0.message) }, loaded: { .loaded(map($0)) })
  }
  private static func discoveryView(
    _ panel: PanelStore, open: @escaping IDAction, in context: ViewContext
  ) -> NativeView {
    let column = NativeStack(spacing: 6)
    var rowViews: [NativeView] = []
    if panel.serves("LookupPullRequest") {
      let search = PullRequestLookup(panel: panel, open: open, context: context)
      let button = ContentAction("Find pull request…", symbol: "magnifyingglass", in: context) {}
      button.invoke = { [weak button] in if let button { search.present(from: button) } }
      rowViews.append(button)
    }
    if !panel.listStats.isEmpty {
      let orders: [(PullRequestListOrder, String)] = [
        (.session, "Session order"), (.diff, "Diff size"), (.updated, "Last updated"),
      ]
      let current = orders.first { $0.0 == panel.listOrder }?.1 ?? ""
      let sort = contentMenu(current, symbol: "arrow.up.arrow.down", iconOnly: false, in: context) {
        orders.map { order, title in
          .item(title, symbol: order == panel.listOrder ? "checkmark" : nil) {
            panel.listOrder = order
          }
        }
      }
      sort.describeContent("Sort, " + current)
      rowViews.append(sort)
    }
    if !rowViews.isEmpty { column.append(NativeStack(.horizontal, spacing: 8, views: rowViews)) }
    switch panel.branchCandidates {
    case .failed:
      column.append(
        ContentAction(
          "Check branch again", in: context, action: asyncAction(panel.reloadPullRequests)))
    case .loaded(let result):
      if let branch = panel.currentBranch, result.candidates.count > 1 || result.hasMore {
        let title =
          panel.declinedBranchCandidates
          ? "Choose a pull request for \(branch)" : "Pull request for \(branch)"
        column.append(
          contentMenu(title, symbol: "chevron.down", iconOnly: false, in: context) {
            guard let res = panel.branchCandidates.value else { return [] }
            var entries: [TabMenuEntry] =
              res.hasMore
              ? [.item("The host listed only the latest pull requests.", enabled: false)] : []
            entries += res.candidates.map { row in
              .item("#\(row.number) \(row.title)") { panel.chooseBranchPullRequest(row.url) }
            }
            entries.append(
              .item("None of these pull requests") { panel.chooseBranchPullRequest(nil) })
            if panel.declinedBranchCandidates || panel.chosenBranchPullRequest != nil {
              entries.append(.item("Clear branch choice") { panel.forgetBranchChoice() })
            }
            return entries
          })
      }
    default: break
    }
    return ReviewMenuAnchor(column, menu: PullRequestTabCommands.branch(panel), in: context)
  }
  private static func lifecycleMenu(
    _ panel: PanelStore, canEdit: Bool, open: @escaping IDAction, in context: ViewContext
  ) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 6)
    let env = context.setting(\.presentationAnchor, bar)
    if canEdit, !panel.offeredLifecycleChanges.isEmpty, let item = panel.openPR {
      bar.append(
        contentMenu(
          "Pull request actions", symbol: "ellipsis.circle",
          in: env.enabled(!panel.isPullRequestBusy)
        ) {
          panel.offeredLifecycleChanges.map { change in
            let (title, explanation): (String, String) =
              switch change {
              case .close:
                (
                  "Close pull request",
                  "The provider will close this pull request without merging it."
                )
              case .reopen: ("Reopen pull request", "The provider will reopen this pull request.")
              case .makeDraft:
                ("Convert to draft", "The provider will mark this pull request as a draft.")
              case .markReady:
                ("Mark ready for review", "The provider will mark this draft as ready for review.")
              }
            return .item(title, symbol: change == .close ? "xmark" : nil) {
              env.confirm(
                "Change pull request #\(item.number)?", message: explanation, accept: title,
                destructive: change == .close,
                action: asyncAction { await panel.changeLifecycle(change, on: item.url) })
            }
          }
        })
    }
    if panel.offersPullRequestStack {
      bar.append(
        contentMenu("Pull request stack", symbol: "square.stack.3d.up", in: context) {
          var entries: [TabMenuEntry] = []
          switch panel.pullRequestStack {
          case .idle, .loading: entries.append(.item("Loading stack…", enabled: false))
          case .failed(let error): entries.append(.item(error.message, enabled: false))
          case .loaded(let stack):
            if let stack, stack.members.count > 1 || stack.partial {
              if stack.partial {
                entries.append(.item("Some stack members are unavailable.", enabled: false))
              }
              entries += stack.members.map { member in
                let current = member.url == panel.openPullRequest
                return .item(
                  "#\(member.number) \(member.title)", symbol: current ? "checkmark" : nil,
                  enabled: !current
                ) { if !current { open(member.url) } }
              }
            } else {
              entries.append(.item("No linked stack members", enabled: false))
            }
          }
          entries += [
            .divider,
            .item(
              "Refresh stack", symbol: "arrow.clockwise", asyncAction(panel.refreshPullRequestStack)
            ),
          ]
          return entries
        })
    }
    let anchor = ReviewMenuAnchor(
      bar,
      menu: panel.stackDiffBasis.map {
        PullRequestTabCommands.stack(panel, basis: $0, selected: panel.stackDiffChoice)
      }, in: context)
    if panel.offersPullRequestStack {
      anchor.onAttach = asyncAction {
        let rev = panel.openPR
        let key = [panel.stackScope, rev?.headSha, rev?.baseSha, rev?.body]
        if let registry = context.reviewMenuSources, let tab = context.reviewTabID {
          guard registry.needsStack(tab: tab, revision: key) else { return }
        } else if panel.pullRequestStack != .idle {
          return
        }
        await panel.refreshPullRequestStack()
      }
    }
    return anchor
  }
  private static func mergeQueueView(_ panel: PanelStore, canEdit: Bool, in context: ViewContext)
    -> NativeView
  {
    func loading(_ title: String) -> NativeView {
      SizedContent(LoadingCaptionView(title: title), height: 60)
    }
    func retry(_ message: String, in env: ViewContext) -> NativeView {
      NativeStack.filling(
        .horizontal, spacing: 6, fill: contentLabel(message, font: env.font(.body)),
        tail: [ContentAction("Check again", in: env, action: asyncAction(panel.refreshMergeQueue))])
    }
    if panel.providerHandlesStackMerge, let url = panel.openPullRequest.flatMap(URL.init(string:)) {
      return panel.pullRequestStack.isPending
        ? loading("Checking how it merges…")
        : ContentAction("Merge on GitHub", in: context) { context.openURL(url) }
    }
    let env = context.enabled(!panel.isPullRequestBusy)
    switch panel.mergeQueue {
    case .idle, .loading: return loading("Checking the merge queue…")
    case .failed: return retry("The merge queue couldn’t be read.", in: env)
    case .loaded(let queue):
      if queue.queued == true {
        let info = [
          "In the merge queue", queue.position.map { "Position \($0)" },
          queue.state?.replacingOccurrences(of: "_", with: " ").capitalized,
        ].compactMap(\.self).joined(separator: " · ")
        let line = NativeStack(spacing: 6, views: [contentLabel(info, font: context.font(.body))])
        if canEdit, panel.canLeaveMergeQueue, let url = panel.openPullRequest {
          line.append(
            ContentAction(
              "Remove from Queue", in: env,
              action: asyncAction { await panel.changeMergeQueue(on: url, addingHead: nil) }))
        }
        return line
      }
      if queue.enabled == true, queue.queued == false {
        if canEdit, panel.serves("EnqueuePullRequest") {
          let add = ContentAction("Add to Merge Queue", in: env.enabled(panel.enqueueHead != nil)) {
          }
          add.invoke = { [weak add] in
            guard let request = panel.openPR, let head = panel.enqueueHead else { return }
            env.setting(\.presentationAnchor, add).confirm(
              "Add pull request #\(request.number) to the merge queue?",
              message:
                "The queue merges “\(request.title)” into \(request.baseRef ?? "the base branch") once its requirements pass.",
              accept: "Add to Merge Queue",
              action: asyncAction {
                await panel.changeMergeQueue(on: request.url, addingHead: head)
              })
          }
          return add
        }
        return contentLabel("This branch uses a merge queue.", font: context.font(.body))
      }
      return retry("The host couldn’t confirm merge queue membership.", in: env)
    }
  }
}
private final class PullRequestLookup {
  let panel: PanelStore
  let open: IDAction
  let context: ViewContext
  private let (popover, result) = (PullRequestPopover(), Slot())
  private let find: ContentAction
  private var (input, pending): (String, Task<Void, Never>?) = ("", nil)
  init(panel: PanelStore, open: @escaping IDAction, context: ViewContext) {
    (self.panel, self.open, self.context) = (panel, open, context)
    find = ContentAction("Find", in: context.enabled(false)) {}
    find.invoke = { [weak self] in self?.search() }
  }
  func present(from button: NativeView) {
    let field = ContentField("Pull request URL or #number", value: input, in: context) {
      [weak self] input in
      guard let self else { return }
      pending?.cancel()
      (pending, self.input, result.content) = (nil, input, nil)
      find.setEnabled(!input.isEmpty)
    }
    field.onSubmit = { [weak self] in self?.search() }
    popover.present(
      NativeStack(
        spacing: 8, insets: ContentInsets(horizontal: 14, vertical: 14),
        views: [field, find, result]), size: CGSize(width: 360, height: 166), from: button,
      compact: true, in: context)
    field.focus()
  }
  private func search() {
    guard !input.isEmpty, pending == nil else { return }
    find.setEnabled(false)
    result.content = contentCaption("Finding pull request…", symbol: "magnifyingglass", in: context)
    pending = Task { [weak self, panel, open, input, context] in
      let view: NativeView
      do {
        let row = try await panel.findPullRequest(input)
        view = ContentAction("Open #\(row.number) \(row.title)", in: context) { [weak self] in
          self?.popover.close()
          open(row.url)
        }
      } catch {
        view = contentCaption(
          (error as? CoreError)?.message ?? error.localizedDescription,
          symbol: "exclamationmark.triangle", in: context)
      }
      guard !Task.isCancelled, let self else { return }
      (pending, result.content) = (nil, view)
      find.setEnabled(true)
    }
  }
}
struct PullRequestStackBaseControl {
  let panel: PanelStore
  let basis: PullRequestStackDiffBasis
  func makeView(in context: ViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 8, insets: .init(horizontal: 8, vertical: 0))
    line.append(contentLabel("Diff base", font: context.font(.body)))
    line.append(
      contentMenu(
        panel.stackDiffChoice.title, symbol: "chevron.up.chevron.down", iconOnly: false, in: context
      ) {
        PullRequestStackDiffChoice.allCases.map { choice in
          .item(choice.title, symbol: choice == panel.stackDiffChoice ? "checkmark" : nil) {
            panel.chooseStackDiff(choice)
          }
        }
      })
    if let notice = panel.stackDiffNotice {
      line.append(contentLabel(notice, font: context.font(.caption1)), share: 1)
      line.append(
        ContentAction(
          "Reload", in: context, action: asyncAction { await panel.loadStackDiff(reload: true) }))
    } else if panel.activeStackPatch != nil {
      line.append(
        contentLabel("Changes after #\(basis.parentNumber)", font: context.font(.caption1)),
        share: 1)
      if let count = panel.reviewThreads.value?.threads.count, count > 0 {
        let title =
          count == 1 ? "1 conversation in All changes" : "\(count) conversations in All changes"
        line.append(ContentAction(title, in: context) { panel.chooseStackDiff(.all) })
      }
    }
    return line
  }
}
struct PullRequestTabCommands: Equatable {
  let panel: PanelStore
  let entries: [PaletteEntry]
  private let signature: String
  private let run: IDAction
  func perform(_ id: String) { run(id) }
  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.panel === rhs.panel && lhs.signature == rhs.signature && lhs.entries == rhs.entries
  }
  static func stack(
    _ panel: PanelStore, basis: PullRequestStackDiffBasis, selected: PullRequestStackDiffChoice
  ) -> Self {
    let entries = PullRequestStackDiffChoice.allCases.filter { $0 != selected }.map { choice in
      let label =
        choice == .automatic
        ? "Choose the pull request diff automatically"
        : choice == .previous
          ? "Show only this pull request’s changes" : "Show all of the pull request’s changes"
      return PaletteEntry(
        id: "pr-stack-diff-" + choice.rawValue, title: label,
        detail: "Stack · #\(basis.parentNumber)", symbol: "square.stack.3d.up",
        keywords: ["stack", "diff", "base", "previous", "parent"],
        target: .pullRequestCommand(choice.rawValue))
    }
    return Self(
      panel: panel, entries: entries, signature: "stack:\(basis.parentNumber):\(selected.rawValue)"
    ) { value in
      if basis == panel.stackDiffBasis, let choice = PullRequestStackDiffChoice(rawValue: value) {
        panel.chooseStackDiff(choice)
      }
    }
  }
  static func branch(_ panel: PanelStore) -> Self? {
    guard let scope = panel.branchChoiceScope, let result = panel.branchCandidates.value,
      result.candidates.count > 1 || result.hasMore
    else { return nil }
    let branch = panel.currentBranch ?? ""
    func entry(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(
        id: "branch-pr-" + id, title: title, detail: branch, symbol: "arrow.triangle.branch",
        keywords: ["branch", "pull request", "choose"], target: .pullRequestCommand(id))
    }
    let entries: [PaletteEntry]
    if panel.declinedBranchCandidates {
      entries = [entry("again", "Choose this branch’s pull request again")]
    } else if panel.chosenBranchPullRequest == nil {
      entries =
        result.candidates.map {
          entry($0.url, "Choose #\($0.number) as this branch’s pull request")
        } + [entry("none", "This branch has none of these pull requests")]
    } else {
      return nil
    }
    return Self(panel: panel, entries: entries, signature: "branch:\(scope)") { id in
      guard scope == panel.branchChoiceScope, let menu = Self.branch(panel),
        menu.entries.contains(where: { $0.target == .pullRequestCommand(id) })
      else { return }
      if id == "again" {
        panel.forgetBranchChoice()
      } else {
        panel.chooseBranchPullRequest(id == "none" ? nil : id)
      }
    }
  }
}
