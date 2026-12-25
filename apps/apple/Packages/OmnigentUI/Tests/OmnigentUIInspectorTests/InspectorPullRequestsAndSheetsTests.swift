import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
  import Vision
#endif
@MainActor @Suite("Pull request rules") struct PullRequestParityLogicTests {
  @Test func crossPlatformRules() {
    let body = "Try this:\n```suggestion\nlet x = 1\n\n```\nThanks"
    let quoted = "````markdown\n```suggestion\nx\n```\n````"
    var draft = PullRequestDescriptionDraft(original: "", body: "Beforeafter")
    (draft.insertion, _) = (6..<6, draft.insert("![a](x)"))
    let row = PullRequestCommitRow(
      sha: "fabcdef01", title: "", author: "Author 15", date: nil as String?, headOf: [])
    var (opened, sel, since) = ([] as [String], [] as [String?], PullRequestChangesSinceState())
    (since.limitNote, since.error, since.isLoading) = (
      "Showing the first 250 commits", "Unavailable", true
    )
    PullRequestCommitHistory(rows: [row], open: { opened.append($0) }, openInTab: nil).activate(
      row.sha, newTab: true)
    let opts = PullRequestSinceOptions(since)
    for idx in 0..<opts.count { opts[idx].choose { sel.append($0) } }
    let (split, rev) = (PullRequestReviewBodyPart.split, PullRequestReviewerPicker.typedReviewer)
    chk(split(body) == [.markdown("Try this:"), .suggestion("let x = 1\n"), .markdown("Thanks")])
    chk(split(quoted) == [.markdown(quoted)], rev("@Ann-1")?.id == "user:ann-1")
    chk(rev(" org/core.team ")?.id == "team:core.team", rev("a/b/c") == nil)
    chk(draft.body == "Before\n![a](x)\nafter", opened == [row.sha])
    chk(opts.count == 4 && opts[0].isCurrent(nil) && opts[3] == .loading, sel == [nil])
  }
}
#if os(macOS)
  private typealias Fix = PullRequestFixture
  private typealias Ext = PullRequestPanelExtras
  private typealias Chip = PullRequestChip
  private typealias PRDetail = PullRequestDetailViewState
  private typealias PRSince = PullRequestChangesSinceState
  private typealias PRChg = PullRequestChangesState
  private typealias PRChgActs = PullRequestChangesActions
  private typealias PRFind = PullRequestFindState
  private typealias PRThread = PullRequestReviewThreadState
  private typealias PRNewTh = PullRequestNewThreadState
  private typealias ForkSt = ForkViewState
  private typealias ForkOpt = ForkOptions
  private typealias SbxNote = SandboxLaunchNote
  @MainActor @Suite("Inspector pull requests", .serialized) struct InspectorPullRequestTests {
    private static let commitRow = PullRequestCommitRow(
      sha: "aaaa1111bbbb", title: "Add parser", author: "Ann", date: nil as String?, headOf: [])
    private let spy = PullRequestSpy()
    private func panel(_ state: PullRequestsPanelState, _ ext: Ext? = nil, ref: Bool = true)
      -> NSView
    {
      let spy = self.spy
      let refresh: (@MainActor () -> Void)? =
        ref ? { @MainActor in spy.calls.append("refresh") } : nil
      return PullRequestsPanel(
        state: state, extras: ext ?? spy.extras, open: spy.open, refresh: refresh
      ).makeView(in: Ctx())
    }
    private func sum(_ edit: (inout PRDetail) -> Void, ext editExt: (inout Ext) -> Void = { _ in })
      -> NSView
    {
      var (det, ext) = (Fix.detail, spy.extras)
      _ = (edit(&det), editExt(&ext))
      return PullRequestSummaryView(state: det, extras: ext, open: spy.open).makeView(in: Ctx())
    }
    private func pad(_ view: NSView) -> NSView { NativeStack(insets: .init(16), views: [view]) }
    private func popBoxes(_ win: Win) throws -> [NSView] {
      let boxes = win.popoverViews.filter { $0 is NSButton && $0.axID.hasPrefix("pr-choice-") }
      try #require(!boxes.isEmpty)
      return boxes.sorted { $0.frameIn().midY > $1.frameIn().midY }
    }
    @Test func listLinkAndWatcher() async throws {
      let loaded2 = PullRequestsPanelState.loaded(Fix.two, synced: true)
      var errExt = spy.extras
      errExt.error = "Couldn't link"
      try await withSlot(panel(.failed("boom"), Ext()), width: 500, height: 500) { win in
        var (closed, expanded) = (0, 0)
        try await win.drive(
          .has("Couldn't Load Pull Requests", "boom"), .ctl(1), spy.got(["refresh"]),
          .show(panel(loaded2)),
          .act { try $0.click(try req($0.controlFrames.last { $0.width > 80 }).center) },
          spy.got(["select \(Fix.otherURL)"]),
          .showA(panel(.loaded([Fix.summary()], synced: true))),
          .exp(spy.take().contains("select \(Fix.url)")),
          .show(
            PullRequestList(pullRequests: [Fix.summary()], open: spy.open, actions: spy.actions)
              .makeView()),
          .act {
            for item in ["Open in GitHub", "Copy PR Link", "Unlink PR"] {
              try $0.choose(item, in: $0.rowMenu(0))
            }
          }, .exp(spy.opened == [URL(string: Fix.url)] && copiedText() == Fix.url),
          spy.got(["unlink \(Fix.url)"]), .show(panel(loaded2, ref: false)),
          .act { closed = $0.controlFrames.count }, .ctl(0), .fldIn("  "),
          .act { expanded = $0.controlFrames.count }, .fldIn("https://example.test/1"), .ctl(2),
          .exp(expanded == closed + 2), spy.got(["link https://example.test/1"]),
          .run { spy.linkFinished?(false) }, .tick, .exp(win.firstTextField != nil),
          .run { spy.linkFinished?(true) }, .tick, .exp(win.firstTextField == nil), .ctl(0), .esc,
          .exp(win.firstTextField == nil), .show(panel(loaded2, errExt, ref: false)),
          .has("Couldn't link"), .ctl(1), .exp(spy.calls.last == "dismiss error"))
      }
      var (started, stopped) = ([] as [Bool], 0)
      let (center, env) = (NotificationCenter(), Ctx())
      let act = VisibleActivity(notifications: center)
      @MainActor func watch(_ resumed: Bool) async {
        _ = (started.append(resumed), try? await Task.sleep(for: .seconds(30)))
        stopped += 1
      }
      for step in [
        { act.update(watch, attached: true, in: env) },
        { center.post(name: NSApplication.didHideNotification, object: nil) },
        { center.post(name: NSApplication.didUnhideNotification, object: nil) },
        { act.update(watch, attached: true, in: env.setting(\.isTabContentHidden, true)) },
        { act.update(watch, attached: true, in: env) },
        { act.update(nil, attached: true, in: env) },
      ] as [@MainActor () -> Void] { _ = (step(), await MainLoop.settleTasks()) }
      chk(started == [false, true, true], stopped == 3)
    }
    @Test func detailToolbarOfflineAndSummary() async throws {
      let stored = PullRequestStoredViewState(
        url: Fix.url, title: "Add the sidebar", numberLabel: "#7", repository: "acme/app",
        status: .open, providerName: "GitHub",
        hint: "To load the PR details, please reconnect the session\u{2019}s host.")
      var (readyExt, offExt) = (spy.extras, spy.extras)
      readyExt.detail = .ready(Fix.detail)
      readyExt.changes = { _, _ in lbl("the stacked diff") }
      offExt.detail = .stored(stored)
      let runURL = URL(string: "https://example.test/run")
      let methods = PullRequestChoices.loaded([
        Chip(id: "squash", title: "Squash"), Chip(id: "merge", title: "Merge commit"),
      ])
      func detView(_ content: PullRequestDetailContent, _ ext: Ext) -> NSView {
        PullRequestDetailView(content: content, extras: ext, listCount: 2, open: spy.open)
          .makeView()
      }
      let chkView = sum {
        $0.body = "Adds the **sidebar**"
        $0.checks = [
          .init(
            bucket: .passed, count: 2,
            runs: [.init(name: "lint", url: runURL), .init(name: "test", url: nil)])
        ]
      }
      try await withSlot(detView(.ready(Fix.detail), readyExt), width: 600, height: 500) { win in
        try await win.drive(
          .ctl(0, 1, 3, 4), spy.got(["show list", "refresh", "unlink \(Fix.url)"]),
          .exp(spy.opened == [URL(string: Fix.url)]),
          .act {
            let seg = $0.controlFrames[5]
            for (idx, txt) in [
              (1, "No comments yet."), (2, "the stacked diff"), (0, "No description provided."),
            ] {
              try $0.click(pos(seg.minX + seg.width / 3 * (CGFloat(idx) + 0.5), seg.midY))
              try $0.expectShows(txt)
            }
            spy.opened = []
          }, .show(detView(.stored(stored), offExt)), .has("please reconnect"), .ctl(4, 5),
          spy.got(["unlink \(Fix.url)"]), .exp(spy.opened == [URL(string: Fix.url)]),
          .run { spy.opened = [] }, .show(chkView), .has("Adds the sidebar"),
          .act {
            let out = try $0.first(PullRequestOutlineView.self)
            try $0.click(out.convert(out.frameOfOutlineCell(atRow: 0).center, to: $0.host))
            let lint = try req(
              out.view(atColumn: 0, row: 1, makeIfNecessary: true) as? CheckOutlineCell)
            try $0.click(lint.convert(pos(4, lint.bounds.midY), to: $0.host))
          }, .exp(spy.opened == [runURL]), .show(sum { $0.merge = .autoMerge }), .ctl(0),
          spy.got(["disable auto-merge"]), .show(sum { $0.merge = .blocked("Needs a review") }),
          .has("Needs a review"), .exp(win.controlFrames.isEmpty),
          .show(sum({ $0.merge = .ready(nil) }, ext: { $0.mergeMethods = methods })), .alr2,
          .ctl(0), .slp(0.1), spy.got(["load methods", "merge merge"]))
      }
    }
    @Test func reviewersAndLabelsSections() async throws {
      let (typed, kim) = (ActionLog(), Chip(id: "kim", title: "kim"))
      let sam = Chip(id: "sam", title: "sam", detail: "Approved")
      let bug = Chip(id: "bug", title: "bug", color: 0xD7_3A_4A)
      var ext = spy.extras
      ext.reviewerChoices = .loaded([kim, sam])
      ext.labelChoices = .loaded([bug, Chip(id: "docs", title: "docs")])
      try await withSlot(width: 400, height: 350) { win in
        let cases: [(NSView, Bool, String, CGFloat, [String])] = [
          (
            PullRequestReviewersSection(
              reviewers: [sam], requested: ["sam"], editable: true, extras: ext
            ).makeView(in: Ctx()), false, "Withdraw Review Request", 30,
            ["load reviewers", "reviewer kim true", "reviewer sam false", "reviewer sam false"]
          ),
          (
            PullRequestLabelsSection(labels: [bug], editable: true, extras: ext).makeView(
              in: Ctx()), true, "Remove Label", 20,
            ["load labels", "label docs true", "label bug false", "label bug false"]
          ),
        ]
        for (view, rev, menu, xPos, want) in cases {
          try await win.drive(.show(view), .ctl(0))
          let (pop, boxes) = (settled { (try? self.popBoxes(win))?.count == 2 }, try popBoxes(win))
          for box in rev ? boxes.reversed() : boxes { try win.clickInPopover(box) }
          try win.choose(
            menu, in: try req(win.contextMenu(at: pos(xPos, win.host.frame.midY + 10))))
          chk(pop, spy.take() == want)
        }
        try await win.drive(
          .showA(
            PullRequestReviewerPicker(
              choices: .loaded([]), requested: [], author: nil, truncated: false,
              toggle: { typed.add("\($0) \($1)") }
            ).makeView(in: Ctx())), .fldIn("org/new-team"), .wait, .btnID("pr-reviewer-typed"),
          typed.got(["team:new-team true"]))
      }
    }
    @Test func commentsAndDetailEditing() async throws {
      var (cState, editable, valExt, editExt) = (Fix.detail, Fix.detail, Ext(), Ext())
      var (titles, bodies) = ([] as [String?], [] as [String?])
      (cState.canComment, editable.canEditDetails) = (true, true)
      valExt.actions.comment = { _, done in done(true) }
      valExt.actions.commentProblem = { $0.count > 5 ? "Too long" : nil }
      cState.timeline = [
        .init(
          id: "c", kind: .commit, author: "ann", date: epoch(0), sha: "1234567890",
          message: "Add the sidebar rows", url: URL(string: "https://example.test/c")),
        .init(
          id: "f", kind: .forcePush(previousSHA: "abcdef0123"), author: "bob", date: nil, sha: nil,
          message: nil, url: nil),
      ]
      editExt.actions.editDetails = { title, body, done in
        if let title { titles.append(title) }
        if let body { bodies.append(body) }
        done(true)
      }
      try await withSlot(
        PullRequestCommentsView(state: cState, extras: spy.extras, open: spy.open).makeView(
          in: Ctx()), width: 600, height: 480
      ) { win in
        try await win.drive(
          .has("Add the sidebar rows", "force-pushed"), .fldIn("Ship it"), .ctl(2),
          .run { spy.commentFinished?(false) }, .tick,
          .exp(spy.calls == ["comment Ship it"] && win.firstTextField?.stringValue == "Ship it"),
          .run { spy.commentFinished?(true) }, .tick,
          .exp(win.firstTextField?.stringValue.isEmpty == true), .fldIn("LGTM"),
          .act { _ = try $0.pressShortcut(keyCode: 36, characters: "\r", modifiers: .command) },
          .exp(spy.calls == ["comment Ship it", "comment LGTM"]),
          .show(
            PullRequestCommentsView(
              state: cState, extras: valExt, open: nil, keptDraft: .constant("Looks too long")
            ).makeView()), .has("Too long"),
          .show(pad(PullRequestDetailHeader(state: editable, extras: editExt).makeView())),
          .ctl(0, 1), .exp(titles.isEmpty), .ctl(0), .fldIn(" rows"), .ctl(1),
          .exp(titles == ["Add the sidebar rows"]),
          .show(
            PullRequestDescriptionSection(state: editable, extras: editExt, draft: .local(nil))
              .makeView(in: Ctx())), .hit("pr-edit-description"), .wait,
          .act {
            try $0.click(try req($0.allViews.first { $0 is NSTextView && $0.frame.height > 40 }))
          }, .type("Ships the rows"), .hit("pr-save-description"), .wait,
          .exp(bodies == ["Ships the rows"]))
      }
    }
    @Test func changesFindCommitsAndOutline() async throws {
      let (log, main) = (ActionLog(), WorkspaceSamples.mainDiff)
      let files = [StackedDiffFile(diff: main), StackedDiffFile(diff: WorkspaceSamples.libDiff)]
      var (acts, chg, openFind, commits) = (
        PRChgActs(), PRChg(), PRFind(), PullRequestCommitsState()
      )
      (acts.setFindOpen, acts.setFindQuery, acts.stepFind) = (
        log.tap("find"), log.tap("query"), log.tap("step")
      )
      (acts.jumpToFile, acts.openCommit) = (log.tap("jump"), log.tap("open"))
      (chg.showsFileControls, chg.find, chg.offersCommits) = (true, PRFind(), true)
      chg.body = .diff(StackedDiffContent(files: files))
      (openFind.isOpen, openFind.query, openFind.status, openFind.total) = (true, "fn", "2 of 5", 5)
      commits.commits = [Self.commitRow]
      chg.treeFiles = files.map {
        .init(path: $0.path, kind: $0.kind, added: $0.added, removed: $0.removed)
      }
      let slot = LiveSlot(chg) { PullRequestChangesView(state: $0, actions: acts).makeView(in: $1) }
      try await withWindow(slot, width: 900, height: 600) { win in
        try await win.drive(
          .exp(try win.pressShortcut(keyCode: 3, characters: "f", modifiers: .command)),
          .btnID("pr-tree-file-\(main.path)"),
          .exp(log.entries == ["find true", "jump \(main.path)"]),
          .act {
            (chg.find, chg.offersFilter) = (openFind, false)
            slot.show(chg, on: $0)
          }, .fldIn("x"), .ret, .esc,
          .exp(["query fnx", "step true", "find false"].allSatisfy(log.entries.contains)),
          .act {
            (chg.find, chg.body) = (nil, .commits(commits))
            slot.show(chg, on: $0)
          }, .exp(try win.view(MacCommitHistoryCell.self, id: "pr-commit-aaaa111").axPress()),
          .exp(log.last == "open aaaa1111bbbb"))
      }
      let (ctrl, jumpLog) = (PullRequestFileOutlineController(), ActionLog())
      let (sorted, out) = (chg.treeFiles.sorted { $0.path < $1.path }, ctrl.outline)
      _ = ctrl.scrollView
      var collapsed: Set<String> = []
      let first = try req(sorted.first)
      func update(_ items: [PullRequestTreeFile]) {
        ctrl.update(
          PullRequestFileOutline(
            files: items, activePath: first.path, viewedPaths: [first.path],
            collapsed: NativeValue(get: { collapsed }, set: { collapsed = $0 }),
            jump: { jumpLog.add($0) }))
      }
      _ = (update(sorted), out.collapseItem(out.item(atRow: 0)))
      let collapsedOK = collapsed == ["src"]
      update([first])
      let oneRow = out.numberOfRows == 1
      _ = (out.expandItem(out.item(atRow: 0)), out.activate?(1))
      chk(collapsedOK, oneRow, collapsed.isEmpty, out.numberOfRows == 2)
      chk(jumpLog.entries == [first.path])
    }
    @Test func sincePickerFileActionsAndThreads() async throws {
      var (loads, revs, sinceSt, sinceActs) = (0, [] as [String?], PRSince(), PRChgActs())
      var (localActs, tActs) = (PullRequestLocalCommentActions(), PullRequestReviewActions())
      var fileSt = PullRequestFileActionsState(
        path: "src/new.rs", previousPath: "src/old.rs", openLabel: "Open in GitHub", openURL: nil,
        openUnavailable: "Revision unknown")
      let (deleted, tLog) = (ActionLog(), ActionLog())
      (sinceSt.commits, sinceActs.openSince, sinceActs.setSince) = (
        [Self.commitRow], { loads += 1 }, { revs.append($0) }
      )
      (fileSt.offersViewed, fileSt.hasEarlierComments) = (true, true)
      (localActs.edit, localActs.delete) = ({ _, _, done in done(true) }, { deleted.add($0) })
      (tActs.reply, tActs.postNew, tActs.cancelNew) = (
        tLog.tap("reply"), tLog.tap("post new"), tLog.tap("cancel new")
      )
      let local = PullRequestLocalCommentState(
        id: "c1", lineLabel: PullRequestLocalCommentState.lineLabel(old: false, start: 3, end: 5),
        earlier: true, addressed: false, body: "Rename this", canEdit: true)
      var resolved = PRThread(
        id: "t1", lineLabel: "New line 12",
        comments: [
          .init(id: "c1", author: "ann", date: nil, body: "Why this?", url: nil, hidden: false),
          .init(id: "c2", author: "bob", date: nil, body: "secret", url: nil, hidden: true),
        ])
      (resolved.resolved, resolved.canReply, resolved.reply) = (true, true, "Fixed")
      let newThread = PRNewTh(lineLabel: "Old lines 2\u{2013}4", body: "Nit", problem: nil)
      func threads(_ list: [PRThread], _ draft: PRNewTh?) -> NSView {
        pad(
          PullRequestReviewThreadsView(threads: list, newThread: draft, actions: tActs).makeView())
      }
      try await withSlot(
        PullRequestChangesSincePicker(state: sinceSt, actions: sinceActs).makeView(in: Ctx()),
        width: 500, height: 500
      ) { win in
        try await win.drive(
          .ctl(0), .wait,
          .act {
            let tbl = try req($0.popoverViews.compactMap { $0 as? NSTableView }.first)
            let cell = try req(
              tbl.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacPullRequestSinceCell)
            try $0.clickInPopover(cell)
          }, .wait, .exp(loads == 1 && revs == [Self.commitRow.sha] && win.popoverWindow == nil),
          .show(
            pad(
              PullRequestFileActionsView(state: fileSt, toggleEarlier: {}, toggleViewed: {})
                .makeView())),
          .act {
            let menu = try $0.menu(at: 0)
            chk(menu.items.contains { $0.title == "Show earlier comments" })
            chk(menu.items.first { $0.title == "Open in GitHub" }?.isEnabled == false)
          },
          .show(
            pad(
              PullRequestLocalCommentsView(comments: [local], actions: localActs).makeView(
                in: Ctx()))), .has("Rename this"), .ctl(1), .show(threads([resolved], newThread)),
          .see(["Resolved"], hidden: ["Why this?"]), .ctl(0),
          .see(["Why this?", "Comment hidden on GitHub."], hidden: ["secret"]),
          .run { resolved.resolved = false }, .show(threads([resolved], nil)), .lastCtl,
          .show(threads([], newThread)), .ctl(3, 2), deleted.got(["c1"]),
          tLog.got(["reply t1", "post new", "cancel new"]))
      }
    }
  }
  @MainActor @Suite("Inspector fork, share & sandbox", .serialized)
  struct InspectorForkShareAndSandboxTests {
    private let log = ActionLog()
    private let picked = Val<ForkChoices?>(nil)
    private let agents = [
      CreationAgent(id: "a", name: "Agent A", harness: "claude"),
      .init(id: "b", name: "Agent B", harness: "codex"),
    ]
    private func forkState(
      _ kind: ForkSt.Kind = .session, opts: ForkOpt = ForkOpt(), recent: [String] = [],
      _ edit: (inout ForkSt) -> Void = { _ in }
    ) -> ForkSt {
      var val = ForkSt(
        id: "f", kind: kind, agents: agents, agentID: "a", directory: "/repo",
        recentDirectories: recent, isForking: false, errorMessage: nil, startUnavailableReason: nil)
      val.options = opts
      if opts.hosts.isEmpty && !opts.offersSandbox {
        val.options.hosts = [.init(id: "h", name: "Box")]
      }
      val.options.sourceHostID = opts.sourceHostID ?? val.options.hosts.first?.id
      edit(&val)
      return val
    }
    private func forkActs(_ edit: (inout ForkActions) -> Void = { _ in }) -> ForkActions {
      let (log, picked) = (log, picked)
      var acts = ForkActions(
        forkWith: {
          picked.value = $0
          log.add("fork start=\($0.start)")
        }, selectionChanged: { log.add("selection \($0.agentID) \($0.hostID ?? "-")") },
        cancel: log.tap("cancel"))
      acts.sandboxSelected = { log.add("sandbox \($0 ?? "-")") }
      edit(&acts)
      return acts
    }
    private func forkView(_ state: ForkSt, _ acts: ForkActions? = nil) -> NSView {
      ForkSheet(state: state, actions: acts ?? forkActs()).makeView()
    }
    @Test func forkDestinationsAndSandbox() async throws {
      try await withWindow(
        ComposerSheetHost(size: ForkSheet.preferredSize) {
          ForkSheet(state: forkState(), actions: forkActs()).makeView(in: $0)
        }, width: 700, height: 800
      ) {
        try await $0.drive(
          log.got(["selection a h"]), .popID("Agent B", "fork-agent"), .wait, .hit("fork-clone"),
          .exp(
            picked.value?.start == true && picked.value?.agentID == "b"
              && picked.value?.directory == "/repo"), .esc, .exp(log.take().last == "cancel"))
      }
      var late = forkState { ($0.options, $0.isLoadingCatalog) = (ForkOpt(), true) }
      var hostOpts = ForkOpt(hosts: [
        .init(id: "down", name: "Down box", unavailableReason: "It's asleep."),
        .init(id: "up", name: "Up box"),
      ])
      var sbxOpts = ForkOpt(hosts: [.init(id: "h", name: "Box")], offersSandbox: true)
      var probOpts = ForkOpt(offersSandbox: true)
      (hostOpts.sourceHostID, probOpts.sandboxProblem) = ("down", "Not a git repo")
      sbxOpts.profiles = .init(profiles: [
        .init(id: "small", name: "Small", description: "", revision: "1"),
        .init(id: "large", name: "Large", description: "", revision: "1"),
      ])
      let lateActs = forkActs()
      let sbxActs = forkActs {
        $0.profiles = .init(select: { log.add("profile \($0.id)") })
        $0.repositories = .init(
          setRepos: { log.add("repos \($0.map(\.url))") }, urlProblem: { _, _ in nil },
          branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      }
      let lateView = forkView(late, lateActs)
      try await withSlot(
        forkView(forkState { $0.needsDestination = false }), width: 700, height: 800
      ) { win in
        try await win.drive(
          .exp(try win.tabButton("fork-clone").title == "Clone"), .hit("fork-clone"),
          .exp(picked.value?.start == false), .run { _ = log.take() },
          .show(forkView(forkState(opts: hostOpts))), log.got(["selection a up"]),
          .exp(
            try win.openMenu(win.firstPopUp()).item(named: "Down box (unavailable)")?.isEnabled
              == false), .show(lateView),
          .run {
            late.isLoadingCatalog = false
            late.options = ForkOpt(hosts: [.init(id: "h", name: "Box")])
            ForkSheet(state: late, actions: lateActs).update(lateView, in: Ctx())
          }, .wait, .exp(log.take().last == "selection a h"),
          .show(forkView(forkState(opts: sbxOpts), sbxActs)), .popID("New sandbox", "fork-host"),
          .wait, .exp(log.take().contains("sandbox -")), .not("Directory"), .hit("sandbox-profile"),
          .exp(win.sheet != nil),
          .act { try $0.click(try req($0.views(NSButton.self).first { $0.axLbl == "Large" })) },
          .exp(log.take().last == "profile large" && win.sheet == nil),
          .act { try $0.click($0.view(NSTextField.self, id: "sandbox-repository-url")) },
          .type(" https://example.test/acme/app "), .ret,
          .exp(log.take().last == #"repos ["https://example.test/acme/app"]"#),
          .show(forkView(forkState(opts: probOpts))), .popID("New sandbox", "fork-host"), .wait,
          .exp(try !win.tabButton("fork-clone").isEnabled))
      }
    }
    @Test func forkConfigOverridesAdvancedBrowseAndCancel() async throws {
      var cfgOpts = ForkOpt(
        models: [
          .init(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
          .init(id: "hidden", hidden: true), .init(id: "basic", displayName: "Basic"),
        ],
        approvalModes: [
          "a": [
            .init(id: "ask", label: "Ask", detail: "Asks first"),
            .init(id: "yolo", label: "Yolo", risk: .fullAccess),
          ]
        ])
      (cfgOpts.selectedModel, cfgOpts.selectedEffort, cfgOpts.originalApprovalMode) = (
        "opus", "high", "ask"
      )
      let advActs = forkActs {
        $0.browse = { host, path in
          also(
            { log.add("browse \(host ?? "-") \(path ?? "-")") },
            .success(
              FolderListing(
                path: path, parent: "/", folders: [.init(path: "/repo/sub", name: "sub")])))
        }
      }
      let recView = forkView(
        forkState(.anotherDirectory) {
          ($0.options.hosts, $0.directory) = ([.init(id: "host_a", name: "Online")], "")
        })
      let retryView = forkView(
        forkState {
          ($0.errorMessage, $0.rejectedDirectory) = ("The host did not answer.", $0.directory)
        })
      try await withSlot(forkView(forkState(opts: cfgOpts)), width: 700, height: 800) { win in
        try await win.drive(
          .hit("fork-clone"), .wait,
          .exp(
            picked.value != nil && picked.value?.model == nil && picked.value?.effort == nil
              && picked.value?.approvalMode == nil), .popID("Yolo", "fork-permissions"), .wait,
          .has("Danger: this fork runs the agent with Yolo"), .popID("Basic", "fork-model"), .wait,
          .hit("fork-clone"),
          .exp(
            picked.value?.model == "basic" && picked.value?.effort == "default"
              && picked.value?.approvalMode == "yolo"), .run { picked.value = nil }, .show(recView),
          .lastCtl, .exp(picked.value == nil), .fldIn("/new"), .wait, .lastCtl,
          .exp(picked.value?.directory == "/new"), .run { picked.value = nil },
          .show(forkView(forkState(recent: ["/one", "/two"]), advActs)), .hit("fork-advanced"),
          .wait, .fill("Fork of the original", "Second attempt"),
          .fill("feature/my-branch", "fix/crash"), .popID("/two", "fork-recent-directories"), .wait,
          .lastCtl,
          .exp(
            picked.value?.title == "Second attempt" && picked.value?.branch == "fix/crash"
              && picked.value?.directory == "/two"), .hit("fork-browse-folders"),
          .act { _ in try await Task.sleep(for: .milliseconds(30)) }, .slp(0.05),
          .act {
            let tbl = try req($0.list)
            let frm = tbl.convert(
              tbl.rect(ofRow: try $0.rowIndex(containing: "sub")), to: $0.activeWindow.contentView)
            try $0.click(pos(frm.minX + 40, frm.midY))
          }, .wait, .lastCtl, .wait,
          .exp(try win.view(NSTextField.self, id: "fork-directory").stringValue == "/repo/sub"),
          .run { picked.value = nil }, .showA(retryView),
          .has("The host did not answer.", "Name (optional)"), .hit("fork-clone"),
          .exp(picked.value?.directory == "/repo"), .run { picked.value = nil },
          .show(forkView(forkState { $0.isForking = true })), .hit("fork-cancel"),
          .exp(picked.value == nil && log.take().last == "cancel"))
      }
      var destOpts = ForkOpt(
        hosts: [.init(id: "h", name: "Box")], offersSandbox: true,
        sandboxes: [.init(provider: "one", label: "One"), .init(provider: "two", label: "Two")])
      destOpts.sourceSandboxProvider = "two"
      var dest = forkState(opts: destOpts)
      var picks = dest.initialChoices
      (picks.model, picks.effort, picks.approvalMode) = ("local", "high", "plan")
      dest.options.modelSelection = picks.selection
      picks.selectHost(nil, sandbox: true, provider: "one")
      let loadingOK =
        dest.startProblem(picks) == "Loading models…" && picks.model == nil && picks.effort == nil
        && picks.approvalMode == "plan"
      picks.selectAgent("b")
      let cleared = picks.approvalMode == nil
      picks.selectHost("h")
      chk(loadingOK, cleared, dest.startProblem(picks) == "Choose a working directory.")
    }
    @Test func shareSheetAndQRCodes() async throws {
      func shareActs(_ log: ActionLog) -> ShareActions {
        .init(
          setGeneralAccess: log.tap("access"), setWorkspaceFiles: log.tap("files"),
          addGrant: { log.add("add \($0) \($1.rawValue)") },
          setRole: { log.add("role \($0.id) \($1.rawValue)") },
          removeGrant: { log.add("remove \($0.id)") })
      }
      let (actLog, link) = (ActionLog(), try reqURL("https://example.test/s"))
      let ada = ShareGrant(id: "ada", principal: "ada@example.com", role: .read)
      try await withWindow(
        ComposerSheetHost(size: dim(520, 520)) {
          ShareSheet(state: .init(grants: [ada], link: link), actions: shareActs(actLog)) {
            actLog.add("done")
          }.makeView(in: $0)
        }, width: 700, height: 700
      ) { win in
        try await win.drive(
          .pick("Anyone in the workspace can view"),
          .act { try $0.tabButton("share-workspace-files").performClick(nil) },
          .popID("Edit", "share-role-ada"), .hit("share-remove-ada"), .fldIn("  bob@example.com "),
          .wait, .popID("Edit", "share-add-role"), .hit("share-add"), .wait,
          .hit("share-copy-link"), .wait, .blur, .ret,
          .exp(
            win.firstTextField?.stringValue.isEmpty == true
              && copiedText() == "https://example.test/s"),
          actLog.got([
            "access Anyone in the workspace can view", "files true", "role ada edit", "remove ada",
            "add bob@example.com edit", "done",
          ]))
      }
      let sessURL = try reqURL("omnigent://example.com/c/conv_a")
      let fileURL = try reqURL("omnigent://example.com/c/conv_a?file=work%2Bnotes.md&fullscreen=1")
      try await withSlot(width: 700, height: 700) { win in
        for confirmed in [false, true] {
          var (state, acts) = (ShareViewState(), shareActs(actLog))
          (state.mobileLink, acts.mobileFile) = (sessURL, { ("work+notes.md", fileURL) })
          acts.prepareMobileFile = { also({ actLog.add("prepare") }, confirmed) }
          try await win.drive(
            .show(ShareSheet(state: state, actions: acts) {}.makeView()), .hit("share-mobile-file"),
            .wait, actLog.got(["prepare"]))
          if confirmed {
            let sheet = try req(win.sheet?.contentView)
            let bmp = try req(sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds))
            sheet.cacheDisplay(in: sheet.bounds, to: bmp)
            let scan = VNDetectBarcodesRequest()
            scan.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: req(bmp.cgImage)).perform([scan])
            chk(scan.results?.first?.payloadStringValue == fileURL.absoluteString)
          } else {
            try await win.drive(
              .exp(win.sheet == nil), .has("Workspace file access could not be confirmed"))
          }
        }
      }
    }
    @Test func sandboxLivenessAndPanel() async throws {
      let cloning = SbxNote(stage: .cloning, provider: nil, details: nil, error: nil)
      let waiting = SbxNote(
        stage: .actionRequired, provider: nil, details: "Sign in on your laptop.", error: nil)
      let failed = SbxNote(stage: .failed, provider: nil, details: nil, error: "No capacity")
      func derive(_ launch: SbxNote?, hostID: String? = nil) -> SessionLiveness {
        var sig = SessionLiveness.Signals(
          runnerOnline: false, hostOnline: hostID == nil ? nil : false, hostID: hostID)
        sig.launch = launch
        return SessionLiveness.derive(sig)
      }
      chk(derive(nil) == .stranded, derive(cloning) == .launching(cloning))
      chk(!SessionLiveness.launching(cloning).isUnreachable, derive(failed) == .stranded)
      chk(derive(failed, hostID: "sbx") == .hostOffline(isOwner: true))
      let sheets = SessionLivenessSheets()
      var liveActs = SessionLivenessActions()
      liveActs.sheets = sheets
      func livenessRow(_ liveness: SessionLiveness, failedLaunch: SbxNote? = nil) -> NSView {
        var val = SessionLivenessNotice(
          liveness: liveness, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767", wrapper: nil,
          harness: "codex-native")
        val.failedLaunch = failedLaunch
        return SessionLivenessRow(notice: val, actions: liveActs).makeView(in: Ctx())
      }
      func panel(
        _ state: SandboxStatusState, _ log: HostLog, refusal: String? = nil,
        model: SandboxPanelModel = SandboxPanelModel()
      ) -> NSView {
        SandboxStatusPanel(
          state: state, actions: SandboxFixture.actions(log, refusal: refusal), model: model
        ).makeView(in: Ctx())
      }
      var runSt = SandboxFixture.running
      runSt.isTurnRunning = true
      let (hostLog, pMod) = (HostLog(), SandboxPanelModel())
      try await withSlot { win in
        try await win.drive(
          .show(livenessRow(.launching(cloning))), .has("Cloning repository\u{2026}"),
          .exp(win.buttons.isEmpty), .show(livenessRow(.launching(waiting))),
          .has("Provisioning sandbox: Sign in on your laptop."),
          .show(livenessRow(.stranded, failedLaunch: failed)),
          .has("Sandbox launch failed: No capacity \u{2014} reconnect\u{2026}"), .tap(0), .slp(0.5),
          .exp(sheets.shown == .reconnect), .show(panel(runSt, hostLog, model: pMod)))
        for (id, want) in [
          ("sandbox-operation-stop", "stop" as String?), ("sandbox-operation-stop-cancel", nil),
          ("sandbox-operation-stop", "stop"),
        ] { try await win.drive(.hit(id), .til(pMod.confirmingID == want), hostLog.none()) }
        try await win.drive(
          .hit("sandbox-operation-stop-confirm"), .til(hostLog.entries == ["stop"]),
          .show(
            panel(
              SandboxFixture.state(.resting, "Asleep"), HostLog(),
              refusal: "No runner is available.")), .hit("sandbox-operation-wake"),
          .sees("Wake failed: No runner is available."))
      }
      let model = SandboxPanelModel(openDelay: .milliseconds(1), closeDelay: .milliseconds(1))
      _ = (model.toggle(), model.pointerChanged(overControl: false))
      let pinned = model.isPresented && model.isPinned && model.pending == nil
      _ = (model.toggle(), model.pointerChanged(overControl: true))
      await model.pending?.value
      let hovered = model.isPresented && !model.isPinned
      _ = (model.pointerChanged(overControl: false), model.pointerChanged(overPanel: true))
      let held = model.pending == nil && model.isPresented
      model.pointerChanged(overPanel: false)
      await model.pending?.value
      chk(pinned, hovered, held, !model.isPresented)
    }
    @Test func conversationToolbarChips() async throws {
      func readChips(_ win: Win) async throws -> (String?, NSView?) {
        try #require(
          await win.waitUntil { win.window.toolbar?.items.contains(where: \.isVisible) == true })
        win.settle()
        return try win.withAccessibilityTree {
          var (browser, sbxView): (String?, NSView?) = (nil, nil)
          for item in win.window.toolbar?.items ?? [] where item.isVisible {
            if let view = item.view {
              let info = axInfo(under: view)
              browser = info["header-browser-target"] ?? browser
              if info["header-sandbox"] != nil { sbxView = view }
            } else if item.toolTip?.hasPrefix("Browser:") == true {
              browser = item.toolTip
            }
          }
          return (browser, sbxView)
        }
      }
      func makeShell(_ state: ConversationViewState, _ ext: ConversationExtras) -> NSView {
        let convo = ConversationScreen(
          state: state, composer: .init(), draft: .init(.local("")), showsInspector: .local(false),
          mode: .local(.chat), actions: .init(), composerActions: .init(send: {}), extras: ext
        ) { _ in NSView() }
        return AppShell(
          sidebar: .init(list: .init(sessions: [])), selection: .local(.session(state.header.id)),
          searchText: .local(""), actions: .init(sessions: .init())
        ) { _, env in convo.makeView(in: env) }.makeView()
      }
      let wakeLog = HostLog()
      var state = ConversationViewState(header: TFix.header, rows: [TFix.answer("a")])
      var sbx = SandboxFixture.state(.resting, "Asleep")
      var ext = ConversationExtras(sandbox: SandboxFixture.actions(wakeLog))
      (sbx.hint, ext.chooseBrowserTarget) = ("The next message wakes it.", { _ in })
      (state.summary, state.browserTarget, state.sandbox) = (
        .init(id: "session-1", title: "A session"), .init(choice: .remote), sbx
      )
      try await withSlot(
        makeShell(state, ext), width: 1_100, height: 700,
        styleMask: [.titled, .resizable, .fullSizeContentView]
      ) { win in
        let (browser, sbxView) = try await readChips(win)
        try win.click(try req(sbxView))
        let popOpen = await win.waitUntil { win.popoverWindow != nil }
        let popText = try win.shownText(under: req(win.popoverWindow?.contentView))
        try req(win.popoverViews.compactMap { $0 as? NSButton }.first { $0.title == "Wake" })
          .performClick(nil)
        state.browserTarget = .init(choice: .local)
        win.show(makeShell(state, ext))
        let (localBrowser, _) = try await readChips(win)
        (state.browserTarget, state.sandbox) = (nil, nil)
        win.show(makeShell(state, ConversationExtras()))
        let (noBrowser, noSbx) = try await readChips(win)
        chk(browser?.contains("Agent\u{2019}s machine") == true, popOpen)
        chk(popText.contains { $0.contains("Modal Sandbox") }, wakeLog.entries.contains("wake"))
        chk(localBrowser?.contains("This Mac") == true, noBrowser == nil, noSbx == nil)
      }
    }
  }
#endif
