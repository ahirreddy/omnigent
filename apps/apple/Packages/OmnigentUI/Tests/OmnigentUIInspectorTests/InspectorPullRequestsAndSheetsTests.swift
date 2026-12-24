import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias SessionSummary = OmnigentUIComponents.SessionSummary

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
  import Vision
#endif

@MainActor @Suite("Pull request rules")
struct PullRequestParityLogicTests {
  @Test func crossPlatformRules() {
    let body = "Try this:\n```suggestion\nlet x = 1\n\n```\nThanks"
    let quoted = "````markdown\n```suggestion\nx\n```\n````"
    var draft = PullRequestDescriptionDraft(original: "", body: "Beforeafter")
    draft.insertion = 6..<6
    draft.insert("![a](x)")
    let row = PullRequestCommitRow(
      sha: "fabcdef01", title: "", author: "Author 15", date: nil as String?, headOf: [])
    var opened: [String] = []
    PullRequestCommitHistory(rows: [row], open: { opened.append($0) }, openInTab: nil).activate(
      row.sha, newTab: true)
    var since = PullRequestChangesSinceState()
    (since.limitNote, since.error, since.isLoading) = (
      "Showing the first 250 commits", "Unavailable", true
    )
    let options = PullRequestSinceOptions(since)
    var selected: [String?] = []
    for idx in 0..<options.count { options[idx].choose { selected.append($0) } }
    #expect(
      PullRequestReviewBodyPart.split(body)
        == [.markdown("Try this:"), .suggestion("let x = 1\n"), .markdown("Thanks")]
        && PullRequestReviewBodyPart.split(quoted) == [.markdown(quoted)]
        && PullRequestReviewerPicker.typedReviewer("@Ann-1")?.id == "user:ann-1"
        && PullRequestReviewerPicker.typedReviewer(" org/core.team ")?.id == "team:core.team"
        && PullRequestReviewerPicker.typedReviewer("a/b/c") == nil
        && draft.body == "Before\n![a](x)\nafter" && opened == [row.sha]
        && options.count == 4 && options[0].isCurrent(nil) && options[3] == .loading
        && selected == [nil])
  }
}

#if os(macOS)
  @MainActor @Suite("Inspector pull requests", .serialized)
  struct InspectorPullRequestTests {
    private func panelView(
      _ state: PullRequestsPanelState, spy: PullRequestSpy, extras: PullRequestPanelExtras? = nil,
      hasRefresh: Bool = true
    ) -> NSView {
      let refresh: (@MainActor () -> Void)? =
        hasRefresh ? { @MainActor in spy.calls.append("refresh") } : nil
      return PullRequestsPanel(
        state: state, extras: extras ?? spy.extras, open: spy.open, refresh: refresh
      ).makeView(in: .init())
    }
    private func summaryView(
      _ edit: (inout PullRequestDetailViewState) -> Void = { _ in }, spy: PullRequestSpy,
      extras editExtras: (inout PullRequestPanelExtras) -> Void = { _ in }
    ) -> NSView {
      var (state, extras) = (PullRequestFixture.detail, spy.extras)
      edit(&state)
      editExtras(&extras)
      return PullRequestSummaryView(state: state, extras: extras, open: spy.open).makeView(
        in: .init())
    }
    private func padded(_ view: NSView) -> NSView { NativeStack(insets: .init(16), views: [view]) }
    private func popoverBoxes(_ screen: OffscreenWindow<NSView>) throws -> [NSView] {
      let boxes = screen.popoverViews.filter {
        $0 is NSButton && $0.accessibilityIdentifier().hasPrefix("pr-choice-")
      }
      try #require(!boxes.isEmpty)
      return boxes.sorted {
        $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
      }
    }

    @Test func listLinkAndWatcher() async throws {
      let spy = PullRequestSpy()
      try await withSlot(
        panelView(.failed("boom"), spy: spy, extras: PullRequestPanelExtras()), width: 500,
        height: 500
      ) { screen in
        try screen.expectShows("Couldn't Load Pull Requests", "boom")
        try screen.clickControl(at: 1)
        #expect(spy.take() == ["refresh"])
        screen.show(panelView(.loaded(PullRequestFixture.two, synced: true), spy: spy))
        try screen.click(try #require(screen.controlFrames.last { $0.width > 80 }).center)
        #expect(spy.take() == ["select \(PullRequestFixture.otherURL)"])
        await screen.showAsync(
          panelView(.loaded([PullRequestFixture.summary()], synced: true), spy: spy))
        #expect(spy.take().contains("select \(PullRequestFixture.url)"))
        screen.show(
          PullRequestList(
            pullRequests: [PullRequestFixture.summary()], open: spy.open, actions: spy.actions
          ).makeView())
        for item in ["Open in GitHub", "Copy PR Link", "Unlink PR"] {
          try screen.choose(item, in: try screen.rowMenu(0))
        }
        #expect(
          spy.opened == [URL(string: PullRequestFixture.url)]
            && copiedText() == PullRequestFixture.url
            && spy.take() == ["unlink \(PullRequestFixture.url)"])
        screen.show(
          panelView(.loaded(PullRequestFixture.two, synced: true), spy: spy, hasRefresh: false))
        let closedCount = screen.controlFrames.count
        try screen.clickControl(at: 0)
        try screen.typeIntoField("  ")
        let expandedCount = screen.controlFrames.count
        try screen.typeIntoField("https://example.test/1")
        try screen.clickControl(at: 2)
        let linked = spy.take()
        spy.linkFinished?(false)
        screen.settle()
        let keptField = screen.firstTextField != nil
        spy.linkFinished?(true)
        screen.settle()
        let clearedField = screen.firstTextField == nil
        try screen.clickControl(at: 0)
        try screen.pressEscape()
        #expect(
          expandedCount == closedCount + 2 && linked == ["link https://example.test/1"] && keptField
            && clearedField && screen.firstTextField == nil)
        var errExtras = spy.extras
        errExtras.error = "Couldn't link"
        screen.show(
          panelView(
            .loaded(PullRequestFixture.two, synced: true), spy: spy, extras: errExtras,
            hasRefresh: false))
        try screen.expectShows("Couldn't link")
        try screen.clickControl(at: 1)
        #expect(spy.calls.last == "dismiss error")
      }
      final class Watches {
        var (started, stopped): ([Bool], Int) = ([], 0)
        func watch(resumed: Bool) async {
          started.append(resumed)
          try? await Task.sleep(for: .seconds(30))
          stopped += 1
        }
      }
      let (watches, center) = (Watches(), NotificationCenter())
      let activity = VisibleActivity(notifications: center)
      var ctx = NativeViewContext()
      activity.update(watches.watch, attached: true, in: ctx)
      await MainLoop.settleTasks()
      for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
        center.post(name: name, object: nil)
        await MainLoop.settleTasks()
      }
      for hidden in [true, false] {
        ctx.isTabContentHidden = hidden
        activity.update(watches.watch, attached: true, in: ctx)
        await MainLoop.settleTasks()
      }
      activity.update(nil, attached: true, in: ctx)
      await MainLoop.settleTasks()
      #expect(watches.started == [false, true, true] && watches.stopped == 3)
    }

    @Test func detailToolbarOfflineAndSummary() throws {
      let spy = PullRequestSpy()
      var extras = spy.extras
      (extras.detail, extras.changes) = (
        .ready(PullRequestFixture.detail),
        { _, _ in NSTextField(labelWithString: "the stacked diff") }
      )
      let stored = PullRequestStoredViewState(
        url: PullRequestFixture.url, title: "Add the sidebar", numberLabel: "#7",
        repository: "acme/app", status: .open, providerName: "GitHub",
        hint: "To load the PR details, please reconnect the session\u{2019}s host.")
      let (runURL, methods) = (
        URL(string: "https://example.test/run"),
        PullRequestChoices.loaded([
          PullRequestChip(id: "squash", title: "Squash"),
          PullRequestChip(id: "merge", title: "Merge commit"),
        ])
      )
      func detailView(_ content: PullRequestDetailContent, _ ext: PullRequestPanelExtras) -> NSView
      {
        PullRequestDetailView(content: content, extras: ext, listCount: 2, open: spy.open)
          .makeView()
      }
      try withSlot(
        detailView(.ready(PullRequestFixture.detail), extras), width: 600, height: 500
      ) { screen in
        for idx in [0, 1, 3, 4] { try screen.clickControl(at: idx) }
        #expect(
          spy.take() == ["show list", "refresh", "unlink \(PullRequestFixture.url)"]
            && spy.opened == [URL(string: PullRequestFixture.url)])
        let segFrame = screen.controlFrames[5]
        for (seg, text) in [
          (1, "No comments yet."), (2, "the stacked diff"), (0, "No description provided."),
        ] {
          try screen.click(
            CGPoint(
              x: segFrame.minX + (segFrame.width / 3) * (CGFloat(seg) + 0.5), y: segFrame.midY))
          try screen.expectShows(text)
        }
        spy.opened = []
        var offlineExtras = spy.extras
        offlineExtras.detail = .stored(stored)
        screen.show(detailView(.stored(stored), offlineExtras))
        try screen.expectShows("please reconnect")
        for idx in [4, 5] { try screen.clickControl(at: idx) }
        #expect(
          spy.take() == ["unlink \(PullRequestFixture.url)"]
            && spy.opened == [URL(string: PullRequestFixture.url)])
        spy.opened = []
        screen.show(
          summaryView(
            {
              $0.body = "Adds the **sidebar**"
              $0.checks = [
                PullRequestCheckGroup(
                  bucket: .passed, count: 2,
                  runs: [.init(name: "lint", url: runURL), .init(name: "test", url: nil)])
              ]
            }, spy: spy))
        try screen.expectShows("Adds the sidebar")
        let outline = try screen.first(PullRequestOutlineView.self)
        try screen.click(
          outline.convert(outline.frameOfOutlineCell(atRow: 0).center, to: screen.host))
        let lint = try #require(
          outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? CheckOutlineCell)
        try screen.click(lint.convert(CGPoint(x: 4, y: lint.bounds.midY), to: screen.host))
        let openedRun = spy.opened
        screen.show(summaryView({ $0.merge = .autoMerge }, spy: spy))
        try screen.clickControl(at: 0)
        let disabledAuto = spy.take()
        screen.show(summaryView({ $0.merge = .blocked("Needs a review") }, spy: spy))
        try screen.expectShows("Needs a review")
        let blockedEmpty = screen.controlFrames.isEmpty
        screen.show(
          summaryView({ $0.merge = .ready(nil) }, spy: spy, extras: { $0.mergeMethods = methods }))
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        try screen.clickControl(at: 0)
        screen.settle(0.1)
        #expect(
          openedRun == [runURL] && disabledAuto == ["disable auto-merge"] && blockedEmpty
            && spy.take() == ["load methods", "merge merge"])
      }
    }

    @Test func reviewersAndLabelsSections() async throws {
      let (spy, typedCalls) = (PullRequestSpy(), ActionLog())
      let (sam, kim, bug) = (
        PullRequestChip(id: "sam", title: "sam", detail: "Approved"),
        PullRequestChip(id: "kim", title: "kim"),
        PullRequestChip(id: "bug", title: "bug", color: 0xD7_3A_4A)
      )
      var peopleExtras = spy.extras
      (peopleExtras.reviewerChoices, peopleExtras.labelChoices) = (
        .loaded([kim, sam]), .loaded([bug, PullRequestChip(id: "docs", title: "docs")])
      )
      try await withSlot(
        PullRequestReviewersSection(
          reviewers: [sam], requested: ["sam"], editable: true, extras: peopleExtras
        ).makeView(in: .init()), width: 400, height: 350
      ) { screen in
        try screen.clickControl(at: 0)
        let revPop = MainLoop.settle(until: { (try? self.popoverBoxes(screen))?.count == 2 })
        for box in try popoverBoxes(screen) { try screen.clickInPopover(box) }
        try screen.choose(
          "Withdraw Review Request",
          in: try #require(
            try screen.contextMenu(at: CGPoint(x: 30, y: screen.host.frame.midY + 10))))
        let revCalls = spy.take()
        screen.show(
          PullRequestLabelsSection(labels: [bug], editable: true, extras: peopleExtras).makeView(
            in: .init()))
        try screen.clickControl(at: 0)
        let lblPop = MainLoop.settle(until: { (try? self.popoverBoxes(screen))?.count == 2 })
        for box in try popoverBoxes(screen).reversed() { try screen.clickInPopover(box) }
        try screen.choose(
          "Remove Label",
          in: try #require(
            try screen.contextMenu(at: CGPoint(x: 20, y: screen.host.frame.midY + 10))))
        let lblCalls = spy.take()
        await screen.showAsync(
          PullRequestReviewerPicker(
            choices: .loaded([]), requested: [], author: nil, truncated: false,
            toggle: { typedCalls.record("\($0) \($1)") }
          ).makeView(in: .init()))
        try screen.typeIntoField("org/new-team")
        await screen.settleTasks()
        try screen.clickButton(id: "pr-reviewer-typed")
        #expect(
          revPop && lblPop
            && revCalls == [
              "load reviewers", "reviewer kim true", "reviewer sam false", "reviewer sam false",
            ]
            && lblCalls == ["load labels", "label docs true", "label bug false", "label bug false"]
            && typedCalls.entries == ["team:new-team true"])
      }
    }

    @Test func commentsAndDetailEditing() async throws {
      let spy = PullRequestSpy()
      var commentState = PullRequestFixture.detail
      commentState.canComment = true
      commentState.timeline = [
        PullRequestTimelineRow(
          id: "c", kind: .commit, author: "ann", date: Date(timeIntervalSince1970: 0),
          sha: "1234567890", message: "Add the sidebar rows",
          url: URL(string: "https://example.test/c")),
        PullRequestTimelineRow(
          id: "f", kind: .forcePush(previousSHA: "abcdef0123"), author: "bob", date: nil,
          sha: nil, message: nil, url: nil),
      ]
      var (valExtras, editExtras) = (PullRequestPanelExtras(), PullRequestPanelExtras())
      valExtras.actions.comment = { _, done in done(true) }
      valExtras.actions.commentProblem = { $0.count > 5 ? "Too long" : nil }
      var (savedTitles, savedBodies): ([String?], [String?]) = ([], [])
      editExtras.actions.editDetails = { title, body, done in
        if let title { savedTitles.append(title) }
        if let body { savedBodies.append(body) }
        done(true)
      }
      var editable = PullRequestFixture.detail
      editable.canEditDetails = true
      try await withSlot(
        PullRequestCommentsView(state: commentState, extras: spy.extras, open: spy.open).makeView(
          in: .init()), width: 600, height: 480
      ) { screen in
        try screen.expectShows("Add the sidebar rows", "force-pushed")
        try screen.typeIntoField("Ship it")
        try screen.clickControl(at: 2)
        spy.commentFinished?(false)
        screen.settle()
        #expect(spy.calls == ["comment Ship it"] && screen.firstTextField?.stringValue == "Ship it")
        spy.commentFinished?(true)
        screen.settle()
        #expect(screen.firstTextField?.stringValue.isEmpty == true)
        try screen.typeIntoField("LGTM")
        _ = try screen.pressShortcut(keyCode: 36, characters: "\r", modifiers: .command)
        #expect(spy.calls == ["comment Ship it", "comment LGTM"])
        screen.show(
          PullRequestCommentsView(
            state: commentState, extras: valExtras, open: nil,
            keptDraft: .constant("Looks too long")
          ).makeView())
        try screen.expectShows("Too long")
        screen.show(
          padded(
            PullRequestDetailHeader(state: editable, extras: editExtras).makeView()))
        for idx in [0, 1] { try screen.clickControl(at: idx) }
        #expect(savedTitles.isEmpty)
        try screen.clickControl(at: 0)
        try screen.typeIntoField(" rows")
        try screen.clickControl(at: 1)
        #expect(savedTitles == ["Add the sidebar rows"])
        screen.show(
          PullRequestDescriptionSection(state: editable, extras: editExtras, draft: .local(nil))
            .makeView(in: .init()))
        try screen.clickElement("pr-edit-description")
        await screen.settleTasks()
        try screen.click(
          try #require(screen.allViews.first { $0 is NSTextView && $0.frame.height > 40 }))
        try screen.type("Ships the rows")
        try screen.clickElement("pr-save-description")
        await screen.settleTasks()
        #expect(savedBodies == ["Ships the rows"])
      }
    }

    @Test func changesFindCommitsAndOutline() throws {
      let log = ActionLog()
      var actions = PullRequestChangesActions()
      (
        actions.setFindOpen, actions.setFindQuery, actions.stepFind, actions.jumpToFile,
        actions.openCommit
      ) = (log.tap("find"), log.tap("query"), log.tap("step"), log.tap("jump"), log.tap("open"))
      let files = [
        StackedDiffFile(diff: WorkspaceSamples.mainDiff),
        StackedDiffFile(diff: WorkspaceSamples.libDiff),
      ]
      var changes = PullRequestChangesState()
      (changes.showsFileControls, changes.find, changes.offersCommits) = (
        true, PullRequestFindState(), true
      )
      changes.treeFiles = files.map {
        PullRequestTreeFile(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
      }
      changes.body = .diff(StackedDiffContent(files: files))
      let commitRow = PullRequestCommitRow(
        sha: "aaaa1111bbbb", title: "Add parser", author: "Ann", date: nil as String?, headOf: [])
      let slot = LiveSlot(changes) {
        PullRequestChangesView(state: $0, actions: actions).makeView(in: $1)
      }
      try withWindow(slot, width: 900, height: 600) { screen in
        let handled = try screen.pressShortcut(keyCode: 3, characters: "f", modifiers: .command)
        #expect(handled && log.entries == ["find true"])
        try screen.clickButton(id: "pr-tree-file-\(WorkspaceSamples.mainDiff.path)")
        #expect(log.entries.last == "jump \(WorkspaceSamples.mainDiff.path)")
        var openFind = PullRequestFindState()
        (openFind.isOpen, openFind.query, openFind.status, openFind.total) = (
          true, "fn", "2 of 5", 5
        )
        (changes.find, changes.offersFilter) = (openFind, false)
        slot.show(changes, on: screen)
        try screen.typeIntoField("x")
        try screen.pressReturn()
        try screen.pressEscape()
        #expect(
          log.entries.contains("query fnx") && log.entries.contains("step true")
            && log.entries.contains("find false"))
        var commits = PullRequestCommitsState()
        commits.commits = [commitRow]
        (changes.find, changes.body) = (nil, .commits(commits))
        slot.show(changes, on: screen)
        let cell = try screen.view(MacCommitHistoryCell.self, id: "pr-commit-aaaa111")
        #expect(cell.accessibilityPerformPress() == true && log.entries.last == "open aaaa1111bbbb")
      }
      let controller = PullRequestFileOutlineController()
      _ = controller.scrollView
      var collapsed: Set<String> = []
      let sortedFiles = changes.treeFiles.sorted { $0.path < $1.path }
      let firstFile = try #require(sortedFiles.first)
      let jumpLog = ActionLog()
      func updateOutline(_ items: [PullRequestTreeFile]) {
        controller.update(
          PullRequestFileOutline(
            files: items, activePath: firstFile.path, viewedPaths: [firstFile.path],
            collapsed: NativeValue(get: { collapsed }, set: { collapsed = $0 }),
            jump: { jumpLog.record($0) }))
      }
      updateOutline(sortedFiles)
      controller.outline.collapseItem(controller.outline.item(atRow: 0))
      #expect(collapsed == ["src"])
      updateOutline([firstFile])
      #expect(controller.outline.numberOfRows == 1)
      controller.outline.expandItem(controller.outline.item(atRow: 0))
      controller.outline.activate?(1)
      #expect(
        collapsed.isEmpty && controller.outline.numberOfRows == 2
          && jumpLog.entries == [firstFile.path])
    }

    @Test func sincePickerFileActionsAndThreads() async throws {
      let commitRow = PullRequestCommitRow(
        sha: "aaaa1111bbbb", title: "Add parser", author: "Ann", date: nil as String?, headOf: [])
      var sinceState = PullRequestChangesSinceState()
      sinceState.commits = [commitRow]
      var (sinceLoads, revisions, sinceActions): (Int, [String?], PullRequestChangesActions) = (
        0, [], PullRequestChangesActions()
      )
      sinceActions.openSince = { sinceLoads += 1 }
      sinceActions.setSince = { revisions.append($0) }
      var fileState = PullRequestFileActionsState(
        path: "src/new.rs", previousPath: "src/old.rs", openLabel: "Open in GitHub", openURL: nil,
        openUnavailable: "Revision unknown")
      (fileState.offersViewed, fileState.hasEarlierComments) = (true, true)
      let local = PullRequestLocalCommentState(
        id: "c1", lineLabel: PullRequestLocalCommentState.lineLabel(old: false, start: 3, end: 5),
        earlier: true, addressed: false, body: "Rename this", canEdit: true)
      var localActions = PullRequestLocalCommentActions()
      var threadActions = PullRequestReviewActions()
      let (deleted, threadLog) = (ActionLog(), ActionLog())
      localActions.edit = { _, _, done in done(true) }
      localActions.delete = { deleted.record($0) }
      (threadActions.reply, threadActions.postNew, threadActions.cancelNew) = (
        threadLog.tap("reply"), threadLog.tap("post new"), threadLog.tap("cancel new")
      )
      var resolved = PullRequestReviewThreadState(
        id: "t1", lineLabel: "New line 12",
        comments: [
          .init(id: "c1", author: "ann", date: nil, body: "Why this?", url: nil, hidden: false),
          .init(id: "c2", author: "bob", date: nil, body: "secret", url: nil, hidden: true),
        ])
      (resolved.resolved, resolved.canReply, resolved.reply) = (true, true, "Fixed")
      let newThread = PullRequestNewThreadState(
        lineLabel: "Old lines 2\u{2013}4", body: "Nit", problem: nil)
      try await withSlot(
        PullRequestChangesSincePicker(state: sinceState, actions: sinceActions).makeView(
          in: .init()), width: 500, height: 500
      ) { screen in
        try screen.clickControl(at: 0)
        await screen.settleTasks()
        let table = try #require(screen.popoverViews.compactMap { $0 as? NSTableView }.first)
        let sinceCell = try #require(
          table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacPullRequestSinceCell)
        try screen.clickInPopover(sinceCell)
        await screen.settleTasks()
        let sinceOK = sinceLoads == 1 && revisions == [commitRow.sha] && screen.popoverWindow == nil
        #expect(sinceOK)
        @MainActor func showPadded(_ view: NSView) { screen.show(padded(view)) }
        showPadded(
          PullRequestFileActionsView(state: fileState, toggleEarlier: {}, toggleViewed: {})
            .makeView())
        let menu = try screen.menu(at: 0)
        let fileMenuOK =
          menu.items.contains { $0.title == "Show earlier comments" }
          && menu.items.first { $0.title == "Open in GitHub" }?.isEnabled == false
        showPadded(
          PullRequestLocalCommentsView(comments: [local], actions: localActions).makeView(
            in: .init()))
        try screen.expectShows("Rename this")
        try screen.clickControl(at: 1)
        showPadded(
          PullRequestReviewThreadsView(
            threads: [resolved], newThread: newThread, actions: threadActions
          ).makeView())
        try screen.expectShows("Resolved", hidden: ["Why this?"])
        try screen.clickControl(at: 0)
        try screen.expectShows("Why this?", "Comment hidden on GitHub.", hidden: ["secret"])
        resolved.resolved = false
        showPadded(
          PullRequestReviewThreadsView(threads: [resolved], newThread: nil, actions: threadActions)
            .makeView())
        try screen.clickLastControl()
        showPadded(
          PullRequestReviewThreadsView(threads: [], newThread: newThread, actions: threadActions)
            .makeView())
        for idx in [3, 2] { try screen.clickControl(at: idx) }
        #expect(
          fileMenuOK && deleted.entries == ["c1"]
            && threadLog.entries == ["reply t1", "post new", "cancel new"])
      }
    }
  }

  @MainActor @Suite("Inspector fork, share & sandbox", .serialized)
  struct InspectorForkShareAndSandboxTests {
    private final class SheetLog {
      var calls: [String] = []
      var choices: ForkChoices?
      func take() -> [String] {
        defer { calls.removeAll() }
        return calls
      }
    }
    private let agents = [
      CreationAgent(id: "a", name: "Agent A", harness: "claude"),
      CreationAgent(id: "b", name: "Agent B", harness: "codex"),
    ]
    private func forkState(
      _ kind: ForkViewState.Kind = .session, options: ForkOptions = ForkOptions(),
      recent: [String] = [], isForking: Bool = false, error: String? = nil,
      unavailable: String? = nil
    ) -> ForkViewState {
      var state = ForkViewState(
        id: "f", kind: kind, agents: agents, agentID: "a", directory: "/repo",
        recentDirectories: recent, isForking: isForking, errorMessage: error,
        startUnavailableReason: unavailable)
      state.options = options
      if options.hosts.isEmpty && !options.offersSandbox && unavailable == nil {
        state.options.hosts = [ForkHostOption(id: "h", name: "Box")]
      }
      state.options.sourceHostID = options.sourceHostID ?? state.options.hosts.first?.id
      return state
    }
    private func forkActions(_ log: SheetLog) -> ForkActions {
      var actions = ForkActions(
        forkWith: {
          log.choices = $0
          log.calls.append("fork start=\($0.start)")
        },
        selectionChanged: { log.calls.append("selection \($0.agentID) \($0.hostID ?? "-")") },
        cancel: { log.calls.append("cancel") })
      actions.sandboxSelected = { log.calls.append("sandbox \($0 ?? "-")") }
      return actions
    }
    private func forkView(_ state: ForkViewState, _ actions: ForkActions) -> NSView {
      ForkSheet(state: state, actions: actions).makeView()
    }

    @Test func forkDestinationsAndSandbox() async throws {
      let log = SheetLog()
      try await withWindow(
        ComposerSheetHost(size: ForkSheet.preferredSize) {
          ForkSheet(state: forkState(), actions: forkActions(log)).makeView(in: $0)
        }, width: 700, height: 800
      ) { screen in
        #expect(log.take() == ["selection a h"])
        try screen.choose("Agent B", inPopUp: try screen.tabButton("fork-agent"))
        await screen.settleTasks()
        try screen.clickElement("fork-clone")
        #expect(
          log.choices?.start == true && log.choices?.agentID == "b"
            && log.choices?.directory == "/repo")
        try screen.pressEscape()
        #expect(log.take().last == "cancel")
      }
      var (lateState, chatState) = (forkState(), forkState())
      (lateState.options, lateState.isLoadingCatalog, chatState.needsDestination) = (
        ForkOptions(), true, false
      )
      let lateActions = forkActions(log)
      let lateView = forkView(lateState, lateActions)
      var hostOpts = ForkOptions(hosts: [
        .init(id: "down", name: "Down box", unavailableReason: "It's asleep."),
        .init(id: "up", name: "Up box"),
      ])
      hostOpts.sourceHostID = "down"
      var sbxOpts = ForkOptions(hosts: [.init(id: "h", name: "Box")], offersSandbox: true)
      sbxOpts.profiles = SandboxProfilesState(profiles: [
        .init(id: "small", name: "Small", description: "", revision: "1"),
        .init(id: "large", name: "Large", description: "", revision: "1"),
      ])
      var sbxActions = forkActions(log)
      sbxActions.profiles = SandboxProfilesActions(select: { log.calls.append("profile \($0.id)") })
      sbxActions.repositories = SandboxRepositoriesActions(
        setRepos: { log.calls.append("repos \($0.map(\.url))") }, urlProblem: { _, _ in nil },
        branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      var probOpts = ForkOptions(offersSandbox: true)
      probOpts.sandboxProblem = "Not a git repo"
      try await withSlot(forkView(chatState, forkActions(log)), width: 700, height: 800) { screen in
        let title = try screen.tabButton("fork-clone").title
        try screen.clickElement("fork-clone")
        #expect(title == "Clone" && log.choices?.start == false)
        _ = log.take()
        screen.show(forkView(forkState(options: hostOpts), forkActions(log)))
        #expect(log.take() == ["selection a up"])
        let menu = try screen.openMenu(try screen.firstPopUp())
        #expect(menu.item(named: "Down box (unavailable)")?.isEnabled == false)
        screen.show(lateView)
        (lateState.isLoadingCatalog, lateState.options) = (
          false, ForkOptions(hosts: [.init(id: "h", name: "Box")])
        )
        ForkSheet(state: lateState, actions: lateActions).update(lateView, in: .init())
        await screen.settleTasks()
        #expect(log.take().last == "selection a h")
        screen.show(forkView(forkState(options: sbxOpts), sbxActions))
        try screen.choose("New sandbox", inPopUp: try screen.tabButton("fork-host"))
        await screen.settleTasks()
        #expect(log.take().contains("sandbox -"))
        try screen.expectShows(hidden: ["Directory"])
        try screen.clickElement("sandbox-profile")
        try #require(screen.window.attachedSheet != nil)
        try screen.click(
          try #require(screen.views(NSButton.self).first { $0.accessibilityLabel() == "Large" }))
        #expect(log.take().last == "profile large" && screen.window.attachedSheet == nil)
        try screen.click(try screen.view(NSTextField.self, id: "sandbox-repository-url"))
        try screen.type(" https://example.test/acme/app ")
        try screen.pressReturn()
        #expect(log.take().last == #"repos ["https://example.test/acme/app"]"#)
        screen.show(forkView(forkState(options: probOpts), forkActions(log)))
        try screen.choose("New sandbox", inPopUp: try screen.tabButton("fork-host"))
        await screen.settleTasks()
        #expect(try !screen.tabButton("fork-clone").isEnabled)
      }
    }

    @Test func forkConfigOverridesAdvancedBrowseAndCancel() async throws {
      let log = SheetLog()
      var cfgOpts = ForkOptions(
        models: [
          ModelOption(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
          ModelOption(id: "hidden", hidden: true), ModelOption(id: "basic", displayName: "Basic"),
        ],
        approvalModes: [
          "a": [
            ApprovalModeOption(id: "ask", label: "Ask", detail: "Asks first"),
            ApprovalModeOption(id: "yolo", label: "Yolo", risk: .fullAccess),
          ]
        ])
      (cfgOpts.selectedModel, cfgOpts.selectedEffort, cfgOpts.originalApprovalMode) = (
        "opus", "high", "ask"
      )
      var recovery = forkState(.anotherDirectory)
      (recovery.options.hosts, recovery.directory) = ([.init(id: "host_a", name: "Online")], "")
      var advActions = forkActions(log)
      advActions.browse = { host, path in
        log.calls.append("browse \(host ?? "-") \(path ?? "-")")
        return .success(
          FolderListing(path: path, parent: "/", folders: [.init(path: "/repo/sub", name: "sub")]))
      }
      var retryState = forkState(error: "The host did not answer.")
      retryState.rejectedDirectory = retryState.directory
      try await withSlot(
        forkView(forkState(options: cfgOpts), forkActions(log)), width: 700, height: 800
      ) { screen in
        try screen.clickElement("fork-clone")
        let inherited = try #require(log.choices)
        #expect(inherited.model == nil && inherited.effort == nil && inherited.approvalMode == nil)
        await screen.settleTasks()
        try screen.choose("Yolo", inPopUp: try screen.tabButton("fork-permissions"))
        await screen.settleTasks()
        try screen.expectShows("Danger: this fork runs the agent with Yolo")
        try screen.choose("Basic", inPopUp: try screen.tabButton("fork-model"))
        await screen.settleTasks()
        try screen.clickElement("fork-clone")
        #expect(
          log.choices?.model == "basic" && log.choices?.effort == "default"
            && log.choices?.approvalMode == "yolo")
        log.choices = nil
        screen.show(forkView(recovery, forkActions(log)))
        try screen.clickLastControl()
        #expect(log.choices == nil)
        try screen.typeIntoField("/new")
        await screen.settleTasks()
        try screen.clickLastControl()
        #expect(log.choices?.directory == "/new")
        log.choices = nil
        screen.show(forkView(forkState(recent: ["/one", "/two"]), advActions))
        try screen.clickElement("fork-advanced")
        await screen.settleTasks()
        for (ph, val) in [
          ("Fork of the original", "Second attempt"), ("feature/my-branch", "fix/crash"),
        ] { try screen.fill(ph, val) }
        try screen.choose("/two", inPopUp: try screen.tabButton("fork-recent-directories"))
        await screen.settleTasks()
        try screen.clickLastControl()
        #expect(
          log.choices?.title == "Second attempt" && log.choices?.branch == "fix/crash"
            && log.choices?.directory == "/two")
        try screen.clickElement("fork-browse-folders")
        try await Task.sleep(for: .milliseconds(30))
        screen.settle(0.05)
        let list = try #require(screen.list)
        let row = try (0..<list.numberOfRows).first { idx in
          guard let view = list.rowView(atRow: idx, makeIfNecessary: false) else { return false }
          return try screen.shownText(under: view).contains("sub")
        }
        let frame = list.convert(
          list.rect(ofRow: try #require(row)), to: screen.activeWindow.contentView)
        try screen.click(CGPoint(x: frame.minX + 40, y: frame.midY))
        await screen.settleTasks()
        try screen.clickLastControl()
        await screen.settleTasks()
        #expect(try screen.view(NSTextField.self, id: "fork-directory").stringValue == "/repo/sub")
        log.choices = nil
        await screen.showAsync(forkView(retryState, forkActions(log)))
        try screen.expectShows("The host did not answer.", "Name (optional)")
        try screen.clickElement("fork-clone")
        #expect(log.choices?.directory == "/repo")
        log.choices = nil
        screen.show(forkView(forkState(isForking: true), forkActions(log)))
        try screen.clickElement("fork-cancel")
        #expect(log.choices == nil && log.take().last == "cancel")
      }
      var destOpts = ForkOptions(
        hosts: [.init(id: "h", name: "Box")], offersSandbox: true,
        sandboxes: [.init(provider: "one", label: "One"), .init(provider: "two", label: "Two")])
      destOpts.sourceSandboxProvider = "two"
      var destState = forkState(options: destOpts)
      var picks = destState.initialChoices
      (picks.model, picks.effort, picks.approvalMode) = ("local", "high", "plan")
      destState.options.modelSelection = picks.selection
      picks.selectHost(nil, sandbox: true, provider: "one")
      let loadingOK =
        destState.startProblem(picks) == "Loading models…" && picks.model == nil
        && picks.effort == nil && picks.approvalMode == "plan"
      picks.selectAgent("b")
      let clearedMode = picks.approvalMode == nil
      picks.selectHost("h")
      #expect(
        loadingOK && clearedMode && destState.startProblem(picks) == "Choose a working directory.")
    }

    @Test func shareSheetAndQRCodes() async throws {
      func shareActions(_ log: ActionLog) -> ShareActions {
        ShareActions(
          setGeneralAccess: log.tap("access"), setWorkspaceFiles: log.tap("files"),
          addGrant: { log.record("add \($0) \($1.rawValue)") },
          setRole: { log.record("role \($0.id) \($1.rawValue)") },
          removeGrant: { log.record("remove \($0.id)") })
      }
      let (log, link) = (ActionLog(), try reqURL("https://example.test/s"))
      let ada = ShareGrant(id: "ada", principal: "ada@example.com", role: .read)
      try await withWindow(
        ComposerSheetHost(size: CGSize(width: 520, height: 520)) {
          ShareSheet(state: ShareViewState(grants: [ada], link: link), actions: shareActions(log)) {
            log.record("done")
          }.makeView(in: $0)
        }, width: 700, height: 700
      ) { screen in
        try screen.choose("Anyone in the workspace can view", inPopUp: try screen.firstPopUp())
        try screen.tabButton("share-workspace-files").performClick(nil)
        try screen.choose("Edit", inPopUp: try screen.tabButton("share-role-ada"))
        try screen.clickElement("share-remove-ada")
        let input = try #require(screen.firstTextField)
        try screen.typeIntoField("  bob@example.com ")
        await screen.settleTasks()
        try screen.choose("Edit", inPopUp: try screen.tabButton("share-add-role"))
        try screen.clickElement("share-add")
        await screen.settleTasks()
        try screen.clickElement("share-copy-link")
        await screen.settleTasks()
        _ = screen.activeWindow.makeFirstResponder(nil)
        try screen.pressReturn()
        #expect(
          input.stringValue.isEmpty && copiedText() == "https://example.test/s"
            && log.take() == [
              "access Anyone in the workspace can view", "files true", "role ada edit",
              "remove ada", "add bob@example.com edit", "done",
            ])
      }
      let (sessionURL, fileURL) = (
        try reqURL("omnigent://example.com/c/conv_a"),
        try reqURL("omnigent://example.com/c/conv_a?file=work%2Bnotes.md&fullscreen=1")
      )
      try await withSlot(width: 700, height: 700) { screen in
        for confirmed in [false, true] {
          var (state, actions) = (ShareViewState(), shareActions(log))
          (state.mobileLink, actions.mobileFile) = (sessionURL, { ("work+notes.md", fileURL) })
          actions.prepareMobileFile = {
            log.record("prepare")
            return confirmed
          }
          screen.show(ShareSheet(state: state, actions: actions) {}.makeView())
          try screen.clickElement("share-mobile-file")
          await screen.settleTasks()
          #expect(log.take() == ["prepare"])
          if confirmed {
            let sheet = try #require(screen.window.attachedSheet?.contentView)
            let bitmap = try #require(sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds))
            sheet.cacheDisplay(in: sheet.bounds, to: bitmap)
            let scan = VNDetectBarcodesRequest()
            scan.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: try #require(bitmap.cgImage)).perform([scan])
            #expect(scan.results?.first?.payloadStringValue == fileURL.absoluteString)
          } else {
            #expect(screen.window.attachedSheet == nil)
            try screen.expectShows("Workspace file access could not be confirmed")
          }
        }
      }
    }

    @Test func sandboxLivenessAndPanel() async throws {
      let cloning = SandboxLaunchNote(stage: .cloning, provider: nil, details: nil, error: nil)
      let waiting = SandboxLaunchNote(
        stage: .actionRequired, provider: nil, details: "Sign in on your laptop.", error: nil)
      let failed = SandboxLaunchNote(
        stage: .failed, provider: nil, details: nil, error: "No capacity")
      func derive(_ launch: SandboxLaunchNote?, hostID: String? = nil) -> SessionLiveness {
        var signals = SessionLiveness.Signals(
          runnerOnline: false, hostOnline: hostID == nil ? nil : false, hostID: hostID)
        signals.launch = launch
        return SessionLiveness.derive(signals)
      }
      #expect(
        derive(nil) == .stranded && derive(cloning) == .launching(cloning)
          && !SessionLiveness.launching(cloning).isUnreachable && derive(failed) == .stranded
          && derive(failed, hostID: "sbx") == .hostOffline(isOwner: true))
      let sheets = SessionLivenessSheets()
      var liveActions = SessionLivenessActions()
      liveActions.sheets = sheets
      func livenessRow(_ liveness: SessionLiveness, failedLaunch: SandboxLaunchNote? = nil)
        -> NSView
      {
        var value = SessionLivenessNotice(
          liveness: liveness, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767",
          wrapper: nil, harness: "codex-native")
        value.failedLaunch = failedLaunch
        return SessionLivenessRow(notice: value, actions: liveActions).makeView(in: .init())
      }
      let (log, panelModel) = (HostLog(), SandboxPanelModel())
      var runningState = SandboxFixture.running
      runningState.isTurnRunning = true
      try await withSlot(livenessRow(.launching(cloning)), width: 700, height: 600) { screen in
        try screen.expectShows("Cloning repository\u{2026}")
        #expect(screen.buttons.isEmpty)
        screen.show(livenessRow(.launching(waiting)))
        try screen.expectShows("Provisioning sandbox: Sign in on your laptop.")
        screen.show(livenessRow(.stranded, failedLaunch: failed))
        try screen.expectShows("Sandbox launch failed: No capacity \u{2014} reconnect\u{2026}")
        try screen.tapButton(0)
        screen.settle(0.5)
        #expect(sheets.shown == .reconnect)
        @MainActor func showPanel(
          _ state: SandboxStatusState, log: HostLog, refusal: String? = nil,
          model: SandboxPanelModel = SandboxPanelModel()
        ) {
          screen.show(
            SandboxStatusPanel(
              state: state, actions: SandboxFixture.actions(log, refusal: refusal), model: model
            ).makeView(in: .init()))
        }
        showPanel(runningState, log: log, model: panelModel)
        try screen.clickElement("sandbox-operation-stop")
        let confirming = try await screen.eventually { panelModel.confirmingID == "stop" }
        #expect(confirming && log.entries.isEmpty)
        try screen.clickElement("sandbox-operation-stop-cancel")
        #expect(try await screen.eventually { panelModel.confirmingID == nil })
        try screen.clickElement("sandbox-operation-stop")
        #expect(try await screen.eventually { panelModel.confirmingID == "stop" })
        try screen.clickElement("sandbox-operation-stop-confirm")
        #expect(try await screen.eventually { log.entries == ["stop"] })
        showPanel(
          SandboxFixture.state(.resting, "Asleep"), log: HostLog(),
          refusal: "No runner is available.")
        try screen.clickElement("sandbox-operation-wake")
        let showedRefusal = try await screen.eventually {
          try screen.shows("Wake failed: No runner is available.")
        }
        #expect(showedRefusal)
      }
      let model = SandboxPanelModel(openDelay: .milliseconds(1), closeDelay: .milliseconds(1))
      model.toggle()
      model.pointerChanged(overControl: false)
      let pinned = model.isPresented && model.isPinned && model.pending == nil
      model.toggle()
      model.pointerChanged(overControl: true)
      await model.pending?.value
      let hovered = model.isPresented && !model.isPinned
      model.pointerChanged(overControl: false)
      model.pointerChanged(overPanel: true)
      let held = model.pending == nil && model.isPresented
      model.pointerChanged(overPanel: false)
      await model.pending?.value
      #expect(pinned && hovered && held && !model.isPresented)
    }

    @Test func conversationToolbarChips() async throws {
      func readChips(_ screen: OffscreenWindow<NSView>) async throws -> (String?, NSView?) {
        try #require(
          await screen.waitUntil {
            screen.window.toolbar?.items.contains(where: \.isVisible) == true
          })
        screen.settle()
        return try screen.withAccessibilityTree {
          var (browser, sandboxView): (String?, NSView?) = (nil, nil)
          for item in screen.window.toolbar?.items ?? [] where item.isVisible {
            if let view = item.view {
              let info = axInfo(under: view)
              browser = info["header-browser-target"] ?? browser
              if info["header-sandbox"] != nil { sandboxView = view }
            } else if item.toolTip?.hasPrefix("Browser:") == true {
              browser = item.toolTip
            }
          }
          return (browser, sandboxView)
        }
      }
      func makeShell(_ state: ConversationViewState, _ extras: ConversationExtras) -> NSView {
        let convo = ConversationScreen(
          state: state, composer: ComposerViewState(), draft: ComposerDraft(.local("")),
          showsInspector: .local(false), mode: .local(.chat), actions: ConversationActions(),
          composerActions: ComposerActions(send: {}), extras: extras
        ) { _ in NSTextField(labelWithString: "the terminal surface") }
        return AppShell(
          sidebar: SidebarViewState(list: SessionListViewState(sessions: [])),
          selection: .local(.session(state.header.id)), searchText: .local(""),
          actions: SidebarActions(sessions: SessionListActions())
        ) { _, ctx in convo.makeView(in: ctx) }.makeView()
      }
      let wakeLog = HostLog()
      var (state, sandbox, extras) = (
        ConversationViewState(
          header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")]),
        SandboxFixture.state(.resting, "Asleep"),
        ConversationExtras(sandbox: SandboxFixture.actions(wakeLog))
      )
      (sandbox.hint, extras.chooseBrowserTarget) = ("The next message wakes it.", { _ in })
      (state.summary, state.browserTarget, state.sandbox) = (
        SessionSummary(id: "session-1", title: "A session"), .init(choice: .remote), sandbox
      )
      try await withSlot(
        makeShell(state, extras), width: 1_100, height: 700,
        styleMask: [.titled, .resizable, .fullSizeContentView]
      ) { screen in
        let (browser, sandboxView) = try await readChips(screen)
        try screen.click(try #require(sandboxView))
        let popOpen = await screen.waitUntil { screen.popoverWindow != nil }
        let popText = try screen.shownText(under: try #require(screen.popoverWindow?.contentView))
        try #require(
          screen.popoverViews.compactMap { $0 as? NSButton }.first { $0.title == "Wake" }
        ).performClick(nil)
        state.browserTarget = .init(choice: .local)
        screen.show(makeShell(state, extras))
        let (localBrowser, _) = try await readChips(screen)
        (state.browserTarget, state.sandbox) = (nil, nil)
        screen.show(makeShell(state, ConversationExtras()))
        let (noBrowser, noSandbox) = try await readChips(screen)
        #expect(
          browser?.contains("Agent\u{2019}s machine") == true && popOpen
            && popText.contains { $0.contains("Modal Sandbox") } && wakeLog.entries.contains("wake")
            && localBrowser?.contains("This Mac") == true && noBrowser == nil && noSandbox == nil)
      }
    }
  }
#endif
