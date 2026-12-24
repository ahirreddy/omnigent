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
    _ action: @escaping @MainActor () -> Void = {}
  ) -> Self {
    .action(.init(title: title, symbol: symbol, enabled: enabled, run: action))
  }
}

// MARK: - Pull Request Panel Slots

enum PullRequestPanelSlots {
  static func imageReader(_ panel: SessionPanelStore) -> PullRequestImageReader? {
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
    _ panel: SessionPanelStore, canEdit: Bool, sandbox: PullRequestSandbox = .awake,
    openCommitInTab: (@MainActor (String) -> Void)? = nil,
    openStackMember: (@MainActor (String) -> Void)? = nil, in context: NativeViewContext = .init()
  ) -> PullRequestPanelExtras {
    var extras = PullRequestPanelExtras()
    extras.detail = PullRequestDetailAdapter.content(panel, canEdit: canEdit, sandbox: sandbox)
    extras.rows = PullRequestAdapter.rows(panel, sandbox: sandbox)
    extras.imageReader = imageReader(panel)
    extras.provider = PullRequestAdapter.wording(panel)
    extras.notSyncedHint = PullRequestAdapter.notSyncedHint(panel, sandbox: sandbox)
    if canEdit {
      extras.accountChoices = PullRequestDetailAdapter.unresolvedAccountChoices(panel.detail)
      if sandbox == .awake { addBaseRemotes(to: &extras, panel: panel) }
    }
    extras.reviewersTruncated = panel.reviewCandidates.value?.hasMore == true
    if panel.openPullRequest != nil {
      extras.changes = PullRequestChangesAdapter.view(
        panel, canEdit: canEdit, openCommitInTab: openCommitInTab)
    }
    addHostControls(
      to: &extras, panel: panel, canEdit: canEdit, openStackMember: openStackMember, in: context)
    extras.opensChanges = panel.opensChangesTab
    extras.labelChoices = choices(panel.repositoryLabels) {
      $0.labels.map(PullRequestDetailViewState.labelChip)
    }
    extras.labelsTruncated = panel.repositoryLabels.value?.hasMore == true
    extras.reviewerChoices = choices(panel.availableReviewerChoices) { candidates in
      candidates.candidates.map {
        PullRequestChip(
          id: PullRequestDetailAdapter.reviewerID(login: $0.login, kind: $0.kind),
          title: $0.login, detail: $0.name, systemImage: $0.kind == .team ? "person.2" : "person")
      }
    }
    extras.mergeMethods = choices(panel.mergeOptions, mergeMethods)
    extras.isBusy = panel.isPullRequestBusy
    if panel.hasUnconfirmedPullRequestWrite {
      extras.acknowledgeWrite = panel.acknowledgePullRequestWrite
    }
    extras.showsLastLoadedDetail = panel.showsLastLoadedHostDetail
    extras.hostAvailability = panel.reportedHostAvailability
    extras.hostStatusChanged = { availability in
      guard panel.observeHostAvailability(availability) else { return }
      Task {
        if panel.pullRequests == .idle {
          await panel.reloadDetail()
        } else {
          await panel.refreshPullRequestsIfShown()
        }
      }
    }
    extras.error = panel.editError?.message
    extras.actions = actions(panel, canEdit: canEdit)
    return extras
  }

  private static func addBaseRemotes(
    to extras: inout PullRequestPanelExtras, panel: SessionPanelStore
  ) {
    let remotes = panel.workspaceBaseRemotes
    extras.baseRemotes = remotes.map {
      PullRequestChip(
        id: $0.name, title: "\($0.name) · \($0.repository)",
        systemImage: $0.selected ? "checkmark" : nil)
    }
    extras.setBaseRemote = { name in
      if let remote = remotes.first(where: { $0.name == name }) {
        Task { await panel.setBaseRemote(remote) }
      }
    }
  }

  private static func addHostControls(
    to extras: inout PullRequestPanelExtras, panel: SessionPanelStore, canEdit: Bool,
    openStackMember: (@MainActor (String) -> Void)?, in context: NativeViewContext
  ) {
    let openMember = openStackMember ?? { url in Task { await panel.showPullRequest(url) } }
    if panel.offersPullRequestStack || (canEdit && !panel.offeredLifecycleChanges.isEmpty) {
      extras.lifecycle = PullRequestLifecycleMenu(
        panel: panel, canEdit: canEdit, open: openMember
      ).makeView(in: context)
    }
    if panel.usesHostPullRequests {
      extras.discovery = PullRequestDiscoveryControl(panel: panel, open: openMember)
        .makeView(in: context)
      if canEdit, panel.servesPullRequestMethod("SearchReviewers") {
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
      extras.autoMerge = EnableAutoMergeControl(panel: panel).makeView(in: env)
    }
    if panel.offersPendingReview || !panel.immediateReviewEvents.isEmpty {
      extras.pendingReview = PendingReviewMenu(panel: panel, canEdit: canEdit).makeView(in: env)
    }
    if panel.replacesDirectMerge {
      extras.mergeQueue = PullRequestMergeQueueControl(panel: panel, canEdit: canEdit)
        .makeView(in: env)
    }
  }

  private static func actions(_ panel: SessionPanelStore, canEdit: Bool) -> PullRequestPanelActions
  {
    var actions = PullRequestPanelActions()
    actions.select = { url in Task { await panel.showPullRequest(url) } }
    actions.showList = panel.showPullRequestList
    actions.refresh = {
      Task {
        await panel.reloadPullRequests()
        await panel.reloadDetail()
      }
    }
    actions.dismissError = panel.dismissEditError
    actions.changesOpened = panel.changesTabOpened
    actions.watch = { await panel.watch(.panel, resumed: $0) }
    guard canEdit else { return actions }
    actions.link = { url, done in Task { done(await panel.linkPullRequest(url)) } }
    actions.unlink = { url in Task { await panel.unlinkPullRequest(url) } }
    actions.loadLabels = { Task { await panel.loadRepositoryLabels() } }
    actions.setLabel = { name, add in Task { await panel.setLabel(name, added: add) } }
    actions.loadReviewers = { Task { await panel.loadReviewCandidates() } }
    actions.setReviewer = { id, request in
      if let target = PullRequestDetailAdapter.reviewerTarget(id) {
        Task { await panel.setReviewer(target, requested: request) }
      }
    }
    actions.loadMergeMethods = { Task { await panel.loadMergeOptions() } }
    actions.merge = { id in
      if let method = mergeMethod(id) { Task { await panel.mergePullRequest(method) } }
    }
    actions.mergeAs = { id, account in
      if let method = mergeMethod(id) {
        Task { await panel.mergePullRequest(method, as: account) }
      }
    }
    actions.setAccount = { account in Task { await panel.setAccount(account) } }
    actions.disableAutoMerge = { Task { await panel.disableAutoMerge() } }
    actions.commentProblem = { reviewCommentProblem(body: $0) }
    actions.comment = { body, done in Task { done(await panel.postComment(body)) } }
    actions.editDetails = { title, body, done in
      Task { done(await panel.updateDetails(title: title, body: body)) }
    }
    actions.attach = { file, done in
      Task { done(await PullRequestAttachments.upload(file, to: panel)) }
    }
    return actions
  }

  static func mergeMethods(_ options: MergeOptions) -> [PullRequestChip] {
    let ordered =
      options.defaultMethod.map { method in [method] + options.methods.filter { $0 != method } }
      ?? options.methods
    return ordered.map {
      switch $0 {
      case .squash: PullRequestChip(id: "squash", title: "Squash and Merge")
      case .merge: PullRequestChip(id: "merge", title: "Create a Merge Commit")
      case .rebase: PullRequestChip(id: "rebase", title: "Rebase and Merge")
      }
    }
  }

  static func mergeMethod(_ id: String) -> MergeMethod? {
    switch id {
    case "squash": .squash
    case "merge": .merge
    case "rebase": .rebase
    default: nil
    }
  }

  private static func choices<Value>(
    _ load: CreationLoad<Value>, _ map: (Value) -> [PullRequestChip]
  ) -> PullRequestChoices {
    switch load {
    case .idle: .idle
    case .loading: .loading
    case .failed(let error): .failed(error.message)
    case .loaded(let value): .loaded(map(value))
    }
  }
}

// MARK: - Discovery Control

struct PullRequestDiscoveryControl {
  let panel: SessionPanelStore
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: 6)
    let row = NativeStack(.horizontal, spacing: 8)
    if panel.servesPullRequestMethod("LookupPullRequest") {
      let search = PullRequestLookup(control: self, context: context)
      let button = ContentAction("Find pull request…", symbol: "magnifyingglass", in: context) {}
      button.invoke = { [weak button] in
        if let button { search.present(from: button) }
      }
      row.append(button)
    }
    if !panel.listStats.isEmpty { row.append(sortMenu(in: context)) }
    if !row.subviews.isEmpty { column.append(row) }
    switch panel.branchCandidates {
    case .failed:
      column.append(
        ContentAction("Check branch again", in: context) {
          Task { await panel.reloadPullRequests() }
        })
    case .loaded(let result):
      if let branch = panel.currentBranch, result.candidates.count > 1 || result.hasMore {
        let title =
          panel.declinedBranchCandidates
          ? "Choose a pull request for \(branch)" : "Pull request for \(branch)"
        column.append(
          contentMenu(title, symbol: "chevron.down", iconOnly: false, in: context) {
            branchEntries
          })
      }
    default: break
    }
    let menu = BranchPullRequestMenuCommand(panel).map(PullRequestTabCommands.branch)
    return ReviewMenuAnchor(column, menu: menu, in: context)
  }

  private func sortMenu(in context: NativeViewContext) -> NativeView {
    let orders: [(PullRequestListOrder, String)] = [
      (.session, "Session order"), (.diff, "Diff size"), (.updated, "Last updated"),
    ]
    let current = orders.first { $0.0 == panel.listOrder }?.1 ?? ""
    let button = contentMenu(
      current, symbol: "arrow.up.arrow.down", iconOnly: false, in: context
    ) {
      orders.map { order, title in
        .item(title, symbol: order == panel.listOrder ? "checkmark" : nil) {
          panel.listOrder = order
        }
      }
    }
    button.describeContent("Sort, " + current)
    return button
  }

  private var branchEntries: [TabMenuEntry] {
    guard let result = panel.branchCandidates.value else { return [] }
    var entries: [TabMenuEntry] =
      result.hasMore
      ? [.item("The host listed only the latest pull requests.", enabled: false)] : []
    entries += result.candidates.map { row in
      .item("#\(row.number) \(row.title)") { panel.chooseBranchPullRequest(row.url) }
    }
    entries.append(.item("None of these pull requests") { panel.chooseBranchPullRequest(nil) })
    if panel.declinedBranchCandidates || panel.chosenBranchPullRequest != nil {
      entries.append(.item("Clear branch choice") { panel.forgetBranchChoice() })
    }
    return entries
  }
}

private final class PullRequestLookup {
  let control: PullRequestDiscoveryControl
  let context: NativeViewContext
  private let popover = PullRequestPopover()
  private let result = NativeSlot(frame: .zero)
  private let find: ContentAction
  private var input = ""
  private var pending: Task<Void, Never>?

  init(control: PullRequestDiscoveryControl, context: NativeViewContext) {
    self.control = control
    self.context = context
    find = ContentAction("Find", in: context) {}
    find.isEnabled = false
    find.invoke = { [weak self] in self?.search() }
  }

  func present(from button: NativeView) {
    let field = ContentField("Pull request URL or #number", value: input, in: context) {
      [weak self] input in
      self?.pending?.cancel()
      self?.pending = nil
      self?.input = input
      self?.result.content = nil
      self?.find.isEnabled = !input.isEmpty
    }
    field.onSubmit = { [weak self] in self?.search() }
    let form = NativeStack(
      spacing: 8, insets: ContentInsets(horizontal: 14, vertical: 14), views: [field, find, result])
    popover.present(
      form, size: CGSize(width: 360, height: 166), from: button, compact: true, in: context)
    field.focus()
  }

  private func search() {
    guard !input.isEmpty, pending == nil else { return }
    find.isEnabled = false
    result.content = contentCaption("Finding pull request…", symbol: "magnifyingglass", in: context)
    pending = Task { [weak self, control, input, context] in
      let view: NativeView
      do {
        let row = try await control.panel.findPullRequest(input)
        view = ContentAction("Open #\(row.number) \(row.title)", in: context) { [weak self] in
          self?.popover.close()
          control.open(row.url)
        }
      } catch {
        view = contentCaption(
          (error as? CoreError)?.message ?? error.localizedDescription,
          symbol: "exclamationmark.triangle", in: context)
      }
      guard !Task.isCancelled, let self else { return }
      pending = nil
      result.content = view
      find.isEnabled = true
    }
  }
}

// MARK: - Lifecycle Menu

struct PullRequestLifecycleMenu {
  let panel: SessionPanelStore
  let canEdit: Bool
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 6)
    let env = context.setting(\.presentationAnchor, bar)
    if canEdit, !panel.offeredLifecycleChanges.isEmpty,
      let pullRequest = panel.detail.value?.pullRequest
    {
      let button = contentMenu("Pull request actions", symbol: "ellipsis.circle", in: env) {
        panel.offeredLifecycleChanges.map { change in
          .item(Self.title(change), symbol: change == .close ? "xmark" : nil) {
            env.confirm(
              "Change pull request #\(pullRequest.number)?", message: Self.explanation(change),
              accept: Self.title(change), destructive: change == .close
            ) { Task { await panel.changeLifecycle(change, on: pullRequest.url) } }
          }
        }
      }
      button.isEnabled = context.isEnabled && !panel.isPullRequestBusy
      bar.append(button)
    }
    if panel.offersPullRequestStack {
      bar.append(
        contentMenu("Pull request stack", symbol: "square.stack.3d.up", in: context) {
          stackContents
        })
    }
    let commands = panel.stackDiffBasis.map {
      PullRequestTabCommands.stack(
        StackDiffMenuCommand(panel: panel, basis: $0, selected: panel.stackDiffChoice))
    }
    let anchor = ReviewMenuAnchor(bar, menu: commands, in: context)
    if panel.offersPullRequestStack {
      anchor.onAttach = {
        let revision = panel.detail.value?.pullRequest
        let key = [panel.stackScope, revision?.headSha, revision?.baseSha, revision?.body]
        if let registry = context.reviewMenuSources, let tab = context.reviewTabID {
          guard registry.needsStack(tab: tab, revision: key) else { return }
        } else if panel.pullRequestStack != .idle {
          return
        }
        Task { await panel.refreshPullRequestStack() }
      }
    }
    return anchor
  }

  private var stackContents: [TabMenuEntry] {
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
    entries.append(.divider)
    entries.append(
      .item("Refresh stack", symbol: "arrow.clockwise") {
        Task { await panel.refreshPullRequestStack() }
      })
    return entries
  }

  static func title(_ change: PullRequestLifecycleChange) -> String {
    switch change {
    case .close: "Close pull request"
    case .reopen: "Reopen pull request"
    case .makeDraft: "Convert to draft"
    case .markReady: "Mark ready for review"
    }
  }

  private static func explanation(_ change: PullRequestLifecycleChange) -> String {
    switch change {
    case .close: "The provider will close this pull request without merging it."
    case .reopen: "The provider will reopen this pull request."
    case .makeDraft: "The provider will mark this pull request as a draft."
    case .markReady: "The provider will mark this draft as ready for review."
    }
  }
}

// MARK: - Merge Queue Control

struct PullRequestMergeQueueControl {
  let panel: SessionPanelStore
  let canEdit: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    if panel.providerHandlesStackMerge, let url = panel.openPullRequest.flatMap(URL.init(string:)) {
      switch panel.pullRequestStack {
      case .idle, .loading: return loading("Checking how it merges…")
      default: return ContentAction("Merge on GitHub", in: context) { context.openURL(url) }
      }
    }
    let env = context.setting(\.isEnabled, context.isEnabled && !panel.isPullRequestBusy)
    switch panel.mergeQueue {
    case .idle, .loading: return loading("Checking the merge queue…")
    case .failed: return retry("The merge queue couldn’t be read.", in: env)
    case .loaded(let queue):
      if queue.queued == true {
        let line = NativeStack(
          spacing: 6, views: [contentLabel(Self.membership(queue), font: context.font(.body))])
        if canEdit, panel.canLeaveMergeQueue, let url = panel.openPullRequest {
          line.append(
            ContentAction("Remove from Queue", in: env) {
              Task { await panel.changeMergeQueue(on: url, addingHead: nil) }
            })
        }
        return line
      }
      if queue.enabled == true, queue.queued == false {
        if canEdit, panel.servesPullRequestMethod("EnqueuePullRequest") { return enqueue(in: env) }
        return contentLabel("This branch uses a merge queue.", font: context.font(.body))
      }
      return retry("The host couldn’t confirm merge queue membership.", in: env)
    }
  }

  private func loading(_ title: String) -> NativeView {
    SizedContent(LoadingCaptionView(title: title), height: 60)
  }

  private func enqueue(in context: NativeViewContext) -> NativeView {
    let add = ContentAction("Add to Merge Queue", in: context) {}
    add.isEnabled = context.isEnabled && panel.enqueueHead != nil
    add.invoke = { [weak add] in
      guard let request = panel.detail.value?.pullRequest, let head = panel.enqueueHead else {
        return
      }
      let base = request.baseRef ?? "the base branch"
      context.setting(\.presentationAnchor, add).confirm(
        "Add pull request #\(request.number) to the merge queue?",
        message: "The queue merges “\(request.title)” into \(base) once its requirements pass.",
        accept: "Add to Merge Queue"
      ) { Task { await panel.changeMergeQueue(on: request.url, addingHead: head) } }
    }
    return add
  }

  private func retry(_ message: String, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 6)
    line.append(contentLabel(message, font: context.font(.body)), share: 1)
    line.append(
      ContentAction("Check again", in: context) { Task { await panel.refreshMergeQueue() } })
    return line
  }

  static func membership(_ queue: PullRequestMergeQueue) -> String {
    let position = queue.position.map { "Position \($0)" }
    let state = queue.state?.replacingOccurrences(of: "_", with: " ").capitalized
    return ["In the merge queue", position, state].compactMap(\.self).joined(separator: " · ")
  }
}

// MARK: - Stack Base Control

struct PullRequestStackBaseControl {
  let panel: SessionPanelStore
  let basis: PullRequestStackDiffBasis

  func makeView(in context: NativeViewContext) -> NativeView {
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
        ContentAction("Reload", in: context) { Task { await panel.loadStackDiff(reload: true) } })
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

struct StackDiffMenuCommand: Equatable {
  let panel: SessionPanelStore
  let basis: PullRequestStackDiffBasis
  let selected: PullRequestStackDiffChoice

  var entries: [PaletteEntry] {
    PullRequestStackDiffChoice.allCases.filter { $0 != selected }.map { choice in
      let label =
        switch choice {
        case .automatic: "Choose the pull request diff automatically"
        case .previous: "Show only this pull request’s changes"
        case .all: "Show all of the pull request’s changes"
        }
      return PaletteEntry(
        id: "pr-stack-diff-" + choice.rawValue, title: label,
        detail: "Stack · #\(basis.parentNumber)", symbol: "square.stack.3d.up",
        keywords: ["stack", "diff", "base", "previous", "parent"],
        target: .pullRequestCommand(choice.rawValue))
    }
  }

  func perform(_ value: String) {
    guard basis == panel.stackDiffBasis, let choice = PullRequestStackDiffChoice(rawValue: value)
    else { return }
    panel.chooseStackDiff(choice)
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.panel === rhs.panel && lhs.basis == rhs.basis && lhs.selected == rhs.selected
  }
}

// MARK: - Tab Commands

enum PullRequestTabCommands: Equatable {
  case branch(BranchPullRequestMenuCommand)
  case stack(StackDiffMenuCommand)

  var entries: [PaletteEntry] {
    switch self {
    case .branch(let menu): menu.entries
    case .stack(let menu): menu.entries
    }
  }

  func perform(_ id: String) {
    switch self {
    case .branch(let menu): menu.perform(id)
    case .stack(let menu): menu.perform(id)
    }
  }
}

struct BranchPullRequestMenuCommand: Equatable {
  let panel: SessionPanelStore
  let scope: String
  let entries: [PaletteEntry]

  init?(_ panel: SessionPanelStore) {
    guard let scope = panel.branchChoiceScope, let result = panel.branchCandidates.value,
      result.candidates.count > 1 || result.hasMore
    else { return nil }
    self.panel = panel
    self.scope = scope
    let branch = panel.currentBranch ?? ""
    func entry(_ id: String, _ title: String) -> PaletteEntry {
      PaletteEntry(
        id: "branch-pr-" + id, title: title, detail: branch, symbol: "arrow.triangle.branch",
        keywords: ["branch", "pull request", "choose"], target: .pullRequestCommand(id))
    }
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
  }

  func perform(_ id: String) {
    guard scope == panel.branchChoiceScope, let menu = Self(panel),
      menu.entries.contains(where: { $0.target == .pullRequestCommand(id) })
    else { return }
    switch id {
    case "none": panel.chooseBranchPullRequest(nil)
    case "again": panel.forgetBranchChoice()
    default: panel.chooseBranchPullRequest(id)
    }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.panel === rhs.panel && lhs.scope == rhs.scope && lhs.entries == rhs.entries
  }
}

// MARK: - Enable Auto Merge Control

struct EnableAutoMergeControl {
  let panel: SessionPanelStore

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeSlot(frame: .zero)
    guard let options = panel.mergeOptions.value, let selected = options.defaultMethod,
      options.methods.contains(selected), let pullRequest = panel.detail.value?.pullRequest
    else {
      if panel.mergeOptions == .idle {
        row.attachmentDidChange = { [weak row] attached in
          guard attached else { return }
          row?.attachmentDidChange = nil
          Task { await panel.loadMergeOptions() }
        }
      }
      return row
    }
    let env = context.setting(\.presentationAnchor, row)
    let button = contentMenu("Enable auto-merge…", symbol: nil, iconOnly: false, in: env) {
      PullRequestPanelSlots.mergeMethods(options).map { choice in
        .item(choice.title) {
          guard let head = pullRequest.headSha,
            let method = PullRequestPanelSlots.mergeMethod(choice.id)
          else { return }
          env.confirm(
            "Turn on auto-merge for #\(pullRequest.number)?",
            message:
              "GitHub will merge this revision automatically after the branch’s requirements are met.",
            accept: choice.title
          ) { Task { await panel.enableAutoMerge(method, on: pullRequest.url, head: head) } }
        }
      }
    }
    button.isEnabled = context.isEnabled && pullRequest.headSha != nil && !panel.isPullRequestBusy
    row.content = button
    return row
  }
}
