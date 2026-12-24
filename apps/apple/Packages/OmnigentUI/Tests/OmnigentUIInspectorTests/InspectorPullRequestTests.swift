import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI

  @testable import OmnigentUITestSupport
#endif

@Suite("Pull request cross-platform rules: review fences, reviewers, commits and drafts")
@MainActor
struct PullRequestParityLogicTests {
  @Test("Suggestion fences split out of Markdown without splitting quoted or indented code")
  func suggestionFences() {
    let body = "Try this:\n```suggestion\nlet x = 1\n\n```\nThanks"
    #expect(
      PullRequestReviewBodyPart.split(body) == [
        .markdown("Try this:"), .suggestion("let x = 1\n"), .markdown("Thanks"),
      ])
    let quoted = "````markdown\n```suggestion\nx\n```\n````"
    #expect(PullRequestReviewBodyPart.split(quoted) == [.markdown(quoted)])
  }

  @Test("Typed reviewer login/team parsing, attachment cursor insertion, and comment destinations")
  func reviewersAttachmentsAndCommits() {
    #expect(PullRequestReviewerPicker.typedReviewer("@Ann-1")?.id == "user:ann-1")
    #expect(PullRequestReviewerPicker.typedReviewer(" org/core.team ")?.id == "team:core.team")
    #expect(PullRequestReviewerPicker.typedReviewer("a/b/c") == nil)

    var draft = PullRequestDescriptionDraft(original: "", body: "Beforeafter")
    draft.insertion = 6..<6
    draft.insert("![a](x)")
    #expect(draft.body == "Before\n![a](x)\nafter")

    let row = PullRequestCommitRow(
      sha: "fabcdef01", title: "", author: "Author 15", date: nil as String?, headOf: [])
    var opened: [String] = []
    let history = PullRequestCommitHistory(rows: [row], open: { opened.append($0) }, openInTab: nil)
    history.activate(row.sha, newTab: true)
    #expect(opened == [row.sha])

    var since = PullRequestChangesSinceState()
    since.limitNote = "Showing the first 250 commits"
    since.error = "Unavailable"
    since.isLoading = true
    let options = PullRequestSinceOptions(since)
    #expect(options.count == 4 && options[0].isCurrent(nil) && options[3] == .loading)
    var selected: [String?] = []
    for index in 0..<options.count { options[index].choose { selected.append($0) } }
    #expect(selected == [nil])
  }
}

#if os(macOS)
  @MainActor
  private func pullRequestDetail(
    _ content: PullRequestDetailContent, spy: PullRequestSpy, listCount: Int = 2,
    edit: (inout PullRequestPanelExtras) -> Void = { _ in }
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.reset()
    var extras = spy.extras
    extras.detail = content
    edit(&extras)
    return OffscreenWindow(
      PullRequestDetailView(
        content: content, extras: extras, listCount: listCount, open: spy.open
      ).makeView(in: .init()), width: 700, height: 600)
  }

  @MainActor
  private func summary(
    _ edit: (inout PullRequestDetailViewState) -> Void = { _ in }, spy: PullRequestSpy,
    extras editExtras: (inout PullRequestPanelExtras) -> Void = { _ in }
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.reset()
    var state = PullRequestFixture.detail
    edit(&state)
    var extras = spy.extras
    editExtras(&extras)
    return OffscreenWindow(
      PullRequestSummaryView(state: state, extras: extras, open: spy.open).makeView(in: .init()),
      width: 600, height: 500)
  }

  private extension OffscreenWindow {
    func popoverCheckBoxes() throws -> [NSView] {
      let boxes = popoverViews.filter {
        $0 is NSButton && $0.accessibilityIdentifier().hasPrefix("pr-choice-")
      }
      guard !boxes.isEmpty else {
        throw OffscreenWindowError.notFound("no pr-choice checkboxes in popover")
      }
      return boxes.sorted {
        $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
      }
    }
  }

  @Suite("Inspector pull requests list, linking and watcher", .serialized)
  @MainActor
  struct InspectorPullRequestListAndLinkTests {
    private func panel(
      _ state: PullRequestsPanelState, spy: PullRequestSpy, extras: PullRequestPanelExtras? = nil,
      hasRefresh: Bool = true
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      var refresh: (@MainActor () -> Void)?
      if hasRefresh { refresh = { spy.calls.append("refresh") } }
      return OffscreenWindow(
        PullRequestsPanel(
          state: state, extras: extras ?? spy.extras, open: spy.open, refresh: refresh
        ).makeView(in: .init()), width: 500, height: 500)
    }

    @Test("List shows read/failure states, refreshes, selects row, auto-opens single PR, and exposes row menu")
    func listAndRowMenu() async throws {
      let spy = PullRequestSpy()
      let failed = panel(.failed("boom"), spy: spy, extras: PullRequestPanelExtras())
      defer { failed.close() }
      #expect(try failed.shows("Couldn't Load Pull Requests") && failed.shows("boom"))
      spy.calls = []
      try failed.clickControl(at: 1)
      #expect(spy.calls == ["refresh"])

      let multiSpy = PullRequestSpy()
      let multi = panel(.loaded(PullRequestFixture.two, synced: true), spy: multiSpy)
      defer { multi.close() }
      multiSpy.calls = []
      let row = try #require(multi.controlFrames.last { $0.width > 80 })
      try multi.click(row.center)
      #expect(multiSpy.calls == ["select \(PullRequestFixture.otherURL)"])

      let singleSpy = PullRequestSpy()
      let single = panel(.loaded([PullRequestFixture.summary()], synced: true), spy: singleSpy)
      defer { single.close() }
      try await Task.sleep(for: .milliseconds(30))
      single.settle(0.05)
      #expect(singleSpy.calls.contains("select \(PullRequestFixture.url)"))

      let menuSpy = PullRequestSpy()
      SystemSideEffects.reset()
      let listScreen = OffscreenWindow(
        PullRequestList(
          pullRequests: [PullRequestFixture.summary()], open: menuSpy.open, actions: menuSpy.actions
        ).makeView(in: .init()), width: 500, height: 300)
      defer { listScreen.close() }
      func menu() throws -> NSMenu { try #require(try listScreen.menu(ofRow: 0)) }
      try listScreen.choose("Open in GitHub", in: menu())
      #expect(menuSpy.opened == [URL(string: PullRequestFixture.url)])
      try listScreen.choose("Copy PR Link", in: menu())
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == PullRequestFixture.url)
      try listScreen.choose("Unlink PR", in: menu())
      #expect(menuSpy.calls == ["unlink \(PullRequestFixture.url)"])
    }

    @Test("Linking a PR validates text, handles submit/failure/Escape/busy, and dismisses error bar")
    func linkingFlow() throws {
      let spy = PullRequestSpy()
      let screen = panel(.loaded(PullRequestFixture.two, synced: true), spy: spy, hasRefresh: false)
      defer { screen.close() }
      let closedCount = screen.controlFrames.count
      try screen.clickControl(at: 0)
      try screen.typeIntoField("  ")
      #expect(screen.controlFrames.count == closedCount + 2, "Link disabled on whitespace")
      try screen.typeIntoField("https://example.test/1")
      try screen.clickControl(at: 2)
      #expect(spy.calls == ["link https://example.test/1"])
      spy.linkFinished?(false)
      screen.settle()
      #expect(screen.firstTextField != nil)
      spy.linkFinished?(true)
      screen.settle()
      #expect(screen.firstTextField == nil)

      try screen.clickControl(at: 0)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(screen.firstTextField == nil)

      var errorExtras = spy.extras
      errorExtras.error = "Couldn't link"
      let errored = panel(
        .loaded(PullRequestFixture.two, synced: true), spy: spy, extras: errorExtras,
        hasRefresh: false)
      defer { errored.close() }
      #expect(try errored.shows("Couldn't link"))
      try errored.clickControl(at: 1)
      #expect(spy.calls.last == "dismiss error")
    }

    @Test("PR watcher starts on screen, pauses when hidden/backgrounded or revoked, and resumes on return")
    func watcherLifecycle() async {
      final class Watches {
        var started: [Bool] = []
        var stopped = 0
        func watch(resumed: Bool) async {
          started.append(resumed)
          try? await Task.sleep(for: .seconds(30))
          stopped += 1
        }
      }

      let watches = Watches()
      let center = NotificationCenter()
      let activity = VisibleActivity(notifications: center)
      var context = NativeViewContext()
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.started == [false])
      center.post(name: NSApplication.didHideNotification, object: nil)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 1)
      center.post(name: NSApplication.didUnhideNotification, object: nil)
      await MainLoop.settleTasks()
      #expect(watches.started == [false, true])

      context.isTabContentHidden = true
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 2)
      context.isTabContentHidden = false
      activity.update(watches.watch, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.started == [false, true, true])
      activity.update(nil, attached: true, in: context)
      await MainLoop.settleTasks()
      #expect(watches.stopped == 3)
    }
  }

  @Suite("Inspector pull request detail, summary, people and labels", .serialized)
  @MainActor
  struct InspectorPullRequestDetailAndSummaryTests {
    private func pickTab(_ segment: Int, _ screen: OffscreenWindow<NSView>) throws {
      let frame = screen.controlFrames[5]
      let width = frame.width / 3
      try screen.click(CGPoint(x: frame.minX + width * (CGFloat(segment) + 0.5), y: frame.midY))
    }

    @Test("Detail toolbar navigates, switches tabs, mounts Changes slot, and shows offline stored PR")
    func detailToolbarTabsAndOffline() throws {
      let spy = PullRequestSpy()
      let screen = pullRequestDetail(.ready(PullRequestFixture.detail), spy: spy) {
        $0.changes = { _, _ in NSTextField(labelWithString: "the stacked diff") }
      }
      defer { screen.close() }
      try screen.clickControl(at: 0)  // back
      try screen.clickControl(at: 1)  // refresh
      try screen.clickControl(at: 3)  // open on provider
      try screen.clickControl(at: 4)  // unlink
      #expect(spy.calls == ["show list", "refresh", "unlink \(PullRequestFixture.url)"])
      #expect(spy.opened == [URL(string: PullRequestFixture.url)])

      try pickTab(1, screen)
      #expect(try screen.shows("No comments yet."))
      try pickTab(2, screen)
      #expect(try screen.shows("the stacked diff"))
      try pickTab(0, screen)
      #expect(try screen.shows("No description provided."))

      let stored = PullRequestStoredViewState(
        url: PullRequestFixture.url, title: "Add the sidebar", numberLabel: "#7",
        repository: "acme/app", status: .open, providerName: "GitHub",
        hint: "To load the PR details, please reconnect the session\u{2019}s host.")
      let offlineSpy = PullRequestSpy()
      let offline = pullRequestDetail(.stored(stored), spy: offlineSpy)
      defer { offline.close() }
      #expect(try offline.shows("please reconnect"))
      try offline.clickControl(at: 4)
      try offline.clickControl(at: 5)
      #expect(offlineSpy.calls == ["unlink \(PullRequestFixture.url)"])
      #expect(offlineSpy.opened == [URL(string: PullRequestFixture.url)])
    }

    @Test("Summary expands check runs, disables auto-merge, blocks when unmergeable, and picks merge method")
    func summaryChecksAndMerge() throws {
      let spy = PullRequestSpy()
      let runURL = URL(string: "https://example.test/run")
      let checks = summary(
        {
          $0.body = "Adds the **sidebar**"
          $0.checks = [
            PullRequestCheckGroup(
              bucket: .passed, count: 2,
              runs: [
                PullRequestCheckGroup.Run(name: "lint", url: runURL),
                PullRequestCheckGroup.Run(name: "test", url: nil),
              ])
          ]
        }, spy: spy)
      defer { checks.close() }
      #expect(try checks.shows("Adds the sidebar"))
      let outline = try #require(checks.allViews.compactMap { $0 as? PullRequestOutlineView }.first)
      let disclosure = outline.frameOfOutlineCell(atRow: 0)
      try checks.click(outline.convert(disclosure.center, to: checks.host))
      let lint = try #require(
        outline.view(atColumn: 0, row: 1, makeIfNecessary: true) as? CheckOutlineCell)
      try checks.click(lint.convert(CGPoint(x: 4, y: lint.bounds.midY), to: checks.host))
      #expect(spy.opened == [runURL])

      let autoSpy = PullRequestSpy()
      let autoMerge = summary({ $0.merge = .autoMerge }, spy: autoSpy)
      defer { autoMerge.close() }
      try autoMerge.clickControl(at: 0)
      #expect(autoSpy.calls == ["disable auto-merge"])

      let blocked = summary({ $0.merge = .blocked("Needs a review") }, spy: PullRequestSpy())
      defer { blocked.close() }
      #expect(try blocked.shows("Needs a review") && blocked.controlFrames.isEmpty)

      let methods = PullRequestChoices.loaded([
        PullRequestChip(id: "squash", title: "Squash"),
        PullRequestChip(id: "merge", title: "Merge commit"),
      ])
      let mergeSpy = PullRequestSpy()
      let ready = summary(
        { $0.merge = .ready(nil) }, spy: mergeSpy, extras: { $0.mergeMethods = methods })
      defer { ready.close() }
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try ready.clickControl(at: 0)
      ready.settle(0.1)
      #expect(mergeSpy.calls == ["load methods", "merge merge"])
    }

    @Test("Reviewers and labels pickers toggle via popover, withdraw/re-request, remove labels, and request typed teams")
    func peopleAndLabels() async throws {
      let sam = PullRequestChip(id: "sam", title: "sam", detail: "Approved")
      let kim = PullRequestChip(id: "kim", title: "kim")
      let bug = PullRequestChip(id: "bug", title: "bug", color: 0xD7_3A_4A)

      let spy = PullRequestSpy()
      var reviewerExtras = spy.extras
      reviewerExtras.reviewerChoices = .loaded([kim, sam])
      let reviewersScreen = OffscreenWindow(
        PullRequestReviewersSection(
          reviewers: [sam], requested: ["sam"], editable: true, extras: reviewerExtras
        ).makeView(in: .init()), width: 400, height: 300)
      defer { reviewersScreen.close() }
      try reviewersScreen.clickControl(at: 0)
      #expect(MainLoop.settle(until: { (try? reviewersScreen.popoverCheckBoxes())?.count == 2 }))
      let boxes = try reviewersScreen.popoverCheckBoxes()
      try reviewersScreen.clickInPopover(boxes[0])
      try reviewersScreen.clickInPopover(boxes[1])
      #expect(spy.calls == ["load reviewers", "reviewer kim true", "reviewer sam false"])

      let labelSpy = PullRequestSpy()
      var labelExtras = labelSpy.extras
      labelExtras.labelChoices = .loaded([bug, PullRequestChip(id: "docs", title: "docs")])
      let labelsScreen = OffscreenWindow(
        PullRequestLabelsSection(labels: [bug], editable: true, extras: labelExtras).makeView(
          in: .init()), width: 400, height: 300)
      defer { labelsScreen.close() }
      try labelsScreen.clickControl(at: 0)
      #expect(MainLoop.settle(until: { (try? labelsScreen.popoverCheckBoxes())?.count == 2 }))
      let labelBoxes = try labelsScreen.popoverCheckBoxes()
      try labelsScreen.clickInPopover(labelBoxes[1])
      try labelsScreen.clickInPopover(labelBoxes[0])
      #expect(labelSpy.calls == ["load labels", "label docs true", "label bug false"])

      let typedCalls = EditedValue([String]())
      let picker = PullRequestReviewerPicker(
        choices: .loaded([]), requested: [], author: nil, truncated: false,
        toggle: { id, add in typedCalls.value.append("\(id) \(add)") })
      let typedScreen = OffscreenWindow(picker.makeView(in: .init()), width: 310, height: 345)
      defer { typedScreen.close() }
      await typedScreen.settleTasks()
      try typedScreen.typeIntoField("org/new-team")
      await typedScreen.settleTasks()
      let typed = try #require(
        typedScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "pr-reviewer-typed"
        })
      try typedScreen.click(typed)
      #expect(typedCalls.value == ["team:new-team true"])

      let withdrawSpy = PullRequestSpy()
      let withdrawScreen = OffscreenWindow(
        PullRequestReviewersSection(
          reviewers: [sam], requested: ["sam"], editable: true, extras: withdrawSpy.extras
        ).makeView(in: .init()), width: 400, height: 200)
      defer { withdrawScreen.close() }
      let withdrawMenu = try #require(
        try withdrawScreen.contextMenu(at: CGPoint(x: 30, y: withdrawScreen.host.frame.midY + 10)))
      try withdrawScreen.choose("Withdraw Review Request", in: withdrawMenu)
      #expect(withdrawSpy.calls == ["reviewer sam false"])

      let removeLabelSpy = PullRequestSpy()
      let removeLabelScreen = OffscreenWindow(
        PullRequestLabelsSection(labels: [bug], editable: true, extras: removeLabelSpy.extras)
          .makeView(in: .init()), width: 400, height: 200)
      defer { removeLabelScreen.close() }
      let labelMenu = try #require(
        try removeLabelScreen.contextMenu(
          at: CGPoint(x: 20, y: removeLabelScreen.host.frame.midY + 10)))
      try removeLabelScreen.choose("Remove Label", in: labelMenu)
      #expect(removeLabelSpy.calls == ["label bug false"])
    }
  }

  @Suite("Inspector pull request comments, editing, changes and review threads", .serialized)
  @MainActor
  struct InspectorPullRequestInteractionTests {
    @Test("Comments post via button and Command-Return, honor kept draft validation, and show commit timeline")
    func commentsAndTimeline() throws {
      let spy = PullRequestSpy()
      var state = PullRequestFixture.detail
      state.canComment = true
      state.timeline = [
        PullRequestTimelineRow(
          id: "c", kind: .commit, author: "ann", date: Date(timeIntervalSince1970: 0),
          sha: "1234567890", message: "Add the sidebar rows",
          url: URL(string: "https://example.test/c")),
        PullRequestTimelineRow(
          id: "f", kind: .forcePush(previousSHA: "abcdef0123"), author: "bob", date: nil,
          sha: nil, message: nil, url: nil),
      ]
      let screen = OffscreenWindow(
        PullRequestCommentsView(state: state, extras: spy.extras, open: spy.open).makeView(
          in: .init()), width: 600, height: 400)
      defer { screen.close() }
      #expect(try screen.shows("Add the sidebar rows") && screen.shows("force-pushed"))
      try screen.typeIntoField("Ship it")
      try screen.clickControl(at: 2)
      #expect(spy.calls == ["comment Ship it"])
      spy.commentFinished?(false)
      screen.settle()
      #expect(screen.firstTextField?.stringValue == "Ship it")
      spy.commentFinished?(true)
      screen.settle()
      #expect(screen.firstTextField?.stringValue.isEmpty == true)

      try screen.click(try #require(screen.firstTextField))
      try screen.type("LGTM")
      _ = try screen.pressShortcut(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(spy.calls == ["comment Ship it", "comment LGTM"])

      var validatedExtras = PullRequestPanelExtras()
      validatedExtras.actions.comment = { _, done in done(true) }
      validatedExtras.actions.commentProblem = { $0.count > 5 ? "Too long" : nil }
      let draftScreen = OffscreenWindow(
        PullRequestCommentsView(
          state: state, extras: validatedExtras, open: nil, keptDraft: .constant("Looks too long")
        ).makeView(in: .init()), width: 600, height: 300)
      defer { draftScreen.close() }
      #expect(try draftScreen.shows("Too long"))
    }

    @Test("Title and description editors save changes and skip unchanged saves")
    func inlineTitleAndDescriptionEditing() async throws {
      var savedTitles: [String?] = []
      var savedBodies: [String?] = []
      var extras = PullRequestPanelExtras()
      extras.actions.editDetails = { title, body, done in
        if let title { savedTitles.append(title) }
        if let body { savedBodies.append(body) }
        done(true)
      }
      var editable = PullRequestFixture.detail
      editable.canEditDetails = true

      let header = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [PullRequestDetailHeader(state: editable, extras: extras).makeView(in: .init())]),
        width: 600, height: 120)
      defer { header.close() }
      try header.clickControl(at: 0)
      try header.clickControl(at: 1)  // unchanged closes without saving
      #expect(savedTitles.isEmpty)
      try header.clickControl(at: 0)
      try header.typeIntoField(" rows")
      try header.clickControl(at: 1)
      #expect(savedTitles == ["Add the sidebar rows"])

      let desc = OffscreenWindow(
        PullRequestDescriptionSection(state: editable, extras: extras, draft: .local(nil))
          .makeView(in: .init()), width: 600, height: 480)
      defer { desc.close() }
      try desc.clickElement("pr-edit-description")
      await desc.settleTasks()
      let editor = try #require(desc.allViews.first { $0 is NSTextView && $0.frame.height > 40 })
      try desc.click(editor)
      try desc.type("Ships the rows")
      try desc.clickElement("pr-save-description")
      await desc.settleTasks()
      #expect(savedBodies == ["Ships the rows"])
    }

    @Test("Changes tab opens find with Command-F, folds/jumps in file tree, lists commits, and picks Changes since")
    func changesFindTreeCommitsAndSince() async throws {
      let log = EditedValue([String]())
      var actions = PullRequestChangesActions()
      actions.setFindOpen = { log.value.append("find \($0)") }
      actions.setFindQuery = { log.value.append("query \($0)") }
      actions.stepFind = { log.value.append("step \($0)") }
      actions.jumpToFile = { log.value.append("jump \($0)") }
      actions.openCommit = { log.value.append("open \($0)") }

      let files = [
        StackedDiffFile(diff: WorkspaceSamples.mainDiff),
        StackedDiffFile(diff: WorkspaceSamples.libDiff),
      ]
      var state = PullRequestChangesState()
      state.showsFileControls = true
      state.find = PullRequestFindState()
      state.offersCommits = true
      state.treeFiles = files.map {
        PullRequestTreeFile(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
      }
      state.body = .diff(StackedDiffContent(files: files))

      let diffScreen = OffscreenWindow(
        PullRequestChangesView(state: state, actions: actions).makeView(in: .init()),
        width: 900, height: 600)
      defer { diffScreen.close() }
      #expect(try diffScreen.pressShortcut(keyCode: 3, characters: "f", modifiers: .command))
      #expect(log.value == ["find true"])
      let file = WorkspaceSamples.mainDiff
      let jumpButton = try #require(
        diffScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "pr-tree-file-\(file.path)"
        })
      try diffScreen.click(jumpButton)
      #expect(log.value.last == "jump \(file.path)")

      var openFind = PullRequestFindState()
      openFind.isOpen = true
      openFind.query = "fn"
      openFind.status = "2 of 5"
      openFind.total = 5
      state.find = openFind
      state.offersFilter = false
      let findScreen = OffscreenWindow(
        PullRequestChangesView(state: state, actions: actions).makeView(in: .init()),
        width: 900, height: 600)
      defer { findScreen.close() }
      try findScreen.typeIntoField("x")
      try findScreen.press(keyCode: 36, characters: "\r")
      try findScreen.press(keyCode: 53, characters: "\u{1B}")
      #expect(
        log.value.contains("query fnx") && log.value.contains("step true")
          && log.value.contains("find false"))

      let commitRow = PullRequestCommitRow(
        sha: "aaaa1111bbbb", title: "Add parser", author: "Ann", date: nil as String?, headOf: [])
      var commits = PullRequestCommitsState()
      commits.commits = [commitRow]
      var commitsState = state
      commitsState.find = nil
      commitsState.body = .commits(commits)
      let commitScreen = OffscreenWindow(
        PullRequestChangesView(state: commitsState, actions: actions).makeView(in: .init()),
        width: 900, height: 600)
      defer { commitScreen.close() }
      let cell = try #require(
        commitScreen.allViews.compactMap { $0 as? MacCommitHistoryCell }.first {
          $0.accessibilityIdentifier() == "pr-commit-aaaa111"
        })
      #expect(cell.accessibilityPerformPress())
      #expect(log.value.last == "open aaaa1111bbbb")

      var sinceState = PullRequestChangesSinceState()
      sinceState.commits = [commitRow]
      var sinceLoads = 0
      var revisions: [String?] = []
      var sinceActions = PullRequestChangesActions()
      sinceActions.openSince = { sinceLoads += 1 }
      sinceActions.setSince = { revisions.append($0) }
      let sinceScreen = OffscreenWindow(
        PullRequestChangesSincePicker(state: sinceState, actions: sinceActions).makeView(in: .init()),
        width: 360, height: 120)
      defer { sinceScreen.close() }
      try sinceScreen.clickControl(at: 0)
      await sinceScreen.settleTasks()
      let table = try #require(sinceScreen.popoverViews.compactMap { $0 as? NSTableView }.first)
      let sinceCell = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacPullRequestSinceCell)
      try sinceScreen.clickInPopover(sinceCell)
      await sinceScreen.settleTasks()
      #expect(sinceLoads == 1 && revisions == [commitRow.sha] && sinceScreen.popoverWindow == nil)

      var fileState = PullRequestFileActionsState(
        path: "src/new.rs", previousPath: "src/old.rs", openLabel: "Open in GitHub", openURL: nil,
        openUnavailable: "Revision unknown")
      fileState.offersViewed = true
      fileState.hasEarlierComments = true
      let fileActionsScreen = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [
            PullRequestFileActionsView(
              state: fileState, toggleEarlier: {}, toggleViewed: {}
            ).makeView(in: .init())
          ]), width: 500, height: 200)
      defer { fileActionsScreen.close() }
      let fileMenu = try fileActionsScreen.menu(at: 0)
      #expect(fileMenu.items.contains { $0.title == "Show earlier comments" })
      #expect(fileMenu.items.first { $0.title == "Open in GitHub" }?.isEnabled == false)

      let local = PullRequestLocalCommentState(
        id: "c1",
        lineLabel: PullRequestLocalCommentState.lineLabel(old: false, start: 3, end: 5),
        earlier: true, addressed: false, body: "Rename this", canEdit: true)
      var localActions = PullRequestLocalCommentActions()
      let deleted = EditedValue([String]())
      localActions.edit = { _, _, done in done(true) }
      localActions.delete = { deleted.value.append($0) }
      let localScreen = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [
            PullRequestLocalCommentsView(comments: [local], actions: localActions).makeView(
              in: .init())
          ]), width: 500, height: 200)
      defer { localScreen.close() }
      #expect(try localScreen.shows("Rename this"))
      try localScreen.clickControl(at: 1)
      #expect(deleted.value == ["c1"])

      let controller = PullRequestFileOutlineController()
      _ = controller.scrollView
      var collapsed: Set<String> = []
      let sortedFiles = state.treeFiles.sorted { $0.path < $1.path }
      let firstFile = try #require(sortedFiles.first)
      let jumpLog = EditedValue([String]())
      func updateOutline(_ items: [PullRequestTreeFile]) {
        controller.update(
          PullRequestFileOutline(
            files: items, activePath: firstFile.path, viewedPaths: [firstFile.path],
            collapsed: NativeValue(get: { collapsed }, set: { collapsed = $0 }),
            jump: { jumpLog.value.append($0) }))
      }
      updateOutline(sortedFiles)
      let outline = controller.outline
      let root = try #require(outline.item(atRow: 0))
      outline.collapseItem(root)
      #expect(collapsed == ["src"])
      updateOutline([firstFile])
      #expect(outline.numberOfRows == 1)
      outline.expandItem(outline.item(atRow: 0))
      #expect(collapsed.isEmpty && outline.numberOfRows == 2)
      outline.activate?(1)
      #expect(jumpLog.value == [firstFile.path])
    }

    @Test("Review threads hide moderated comments, fold resolved threads, post replies, and create new threads")
    func reviewThreads() throws {
      let log = EditedValue([String]())
      var actions = PullRequestReviewActions()
      actions.reply = { log.value.append("reply \($0)") }
      actions.postNew = { log.value.append("post new") }
      actions.cancelNew = { log.value.append("cancel new") }

      var resolved = PullRequestReviewThreadState(
        id: "t1", lineLabel: "New line 12",
        comments: [
          PullRequestReviewCommentRow(
            id: "c1", author: "ann", date: nil, body: "Why this?", url: nil, hidden: false),
          PullRequestReviewCommentRow(
            id: "c2", author: "bob", date: nil, body: "secret", url: nil, hidden: true),
        ])
      resolved.resolved = true
      resolved.canReply = true
      resolved.reply = "Fixed"

      let newThread = PullRequestNewThreadState(
        lineLabel: "Old lines 2\u{2013}4", body: "Nit", problem: nil)
      let screen = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [
            PullRequestReviewThreadsView(threads: [resolved], newThread: newThread, actions: actions)
              .makeView(in: .init())
          ]),
        width: 500, height: 500)
      defer { screen.close() }
      #expect(try screen.shows("Resolved") && !screen.shows("Why this?"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("Why this?") && screen.shows("Comment hidden on GitHub.") && !screen.shows("secret"))

      let replyScreen = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [
            PullRequestReviewThreadsView(
              threads: [{ var t = resolved; t.resolved = false; return t }()],
              newThread: nil, actions: actions
            ).makeView(in: .init())
          ]),
        width: 500, height: 400)
      defer { replyScreen.close() }
      try replyScreen.clickControl(at: replyScreen.controlFrames.count - 1)
      #expect(log.value == ["reply t1"])

      let newScreen = OffscreenWindow(
        NativeStack(
          insets: .init(16),
          views: [
            PullRequestReviewThreadsView(threads: [], newThread: newThread, actions: actions)
              .makeView(in: .init())
          ]),
        width: 500, height: 400)
      defer { newScreen.close() }
      try newScreen.clickControl(at: 3)
      try newScreen.clickControl(at: 2)
      #expect(log.value == ["reply t1", "post new", "cancel new"])
    }
  }
#endif
