#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Sidebar: project folder paging", .serialized)
  @MainActor
  struct SessionListProjectPagingTests {
    private let work = SessionProject(
      id: "p1", name: "Work", sessionIds: ["beta"], icon: "\u{1F680}")

    @Test("The reused Show more button disables while waiting and targets the current project")
    func nativeMoreState() {
      _ = NSApplication.shared
      let cell = MacSidebarMoreCell()
      var calls: [String] = []
      func show(_ id: String, waiting: Bool) {
        cell.show(
          SidebarProjectMore(
            projectID: id, title: waiting ? "Loading" : "Show more", isWaiting: waiting,
            marker: nil, more: { calls.append(id) }),
          environment: .init(), fontSize: 13)
      }
      show("first", waiting: false)
      cell.button.performClick(nil)
      show("second", waiting: true)
      #expect(!cell.button.isEnabled && cell.button.accessibilityLabel() == "Loading")
      cell.button.performClick(nil)
      show("second", waiting: false)
      #expect(cell.button.accessibilityIdentifier() == "project-show-more-second")
      cell.button.performClick(nil)
      #expect(calls == ["first", "second"])
    }

    @Test("Overlapping folder memberships share one read and retain their aggregate request counts")
    func overlappingMarkers() {
      let first = SessionSummary(id: "one", title: "First")
      let second = SessionSummary(id: "two", title: "Second")
      let state = SidebarViewState(list: SessionListViewState(sessions: [first, second]))
      var reads = 0
      let live = SidebarLive(
        row: { id, _ in
          reads += 1
          var session = id == first.id ? first : second
          session.attention = .needsYou
          return SidebarRowContent(session: session, requests: id == first.id ? 3 : 1)
        }, counts: { .init() })
      let activity = SidebarHiddenActivity()
      var displayed: SidebarMarker?
      func show(_ sessions: [SessionSummary]) {
        activity.show(SidebarHiddenMarker(sessions: sessions, state: state, live: live)) {
          displayed = $0
        }
        activity.startIfNeeded()
      }
      show([first, second, first])
      #expect(displayed == .needsYou(requests: 7) && reads == 2)
      show([second, first])
      #expect(displayed == .needsYou(requests: 4) && reads == 2)
      show([second])
      #expect(displayed == .needsYou(requests: 1) && reads == 2)
      show([])
      #expect(displayed == nil)
    }

    @Test("A project and its Show more row hand off live members and release them offscreen")
    func nativeProjectMarkerHandoff() async {
      let sessions = ["visible", "hidden"].map { SessionSummary(id: $0, title: $0) }
      var reads: [String: Int] = [:]
      let state = SidebarViewState(list: SessionListViewState(sessions: sessions))
      let live = SidebarLive(
        row: { id, _ in
          reads[id, default: 0] += 1
          let session = SessionSummary(id: id, title: id, attention: .needsYou)
          return SidebarRowContent(session: session, requests: id == "hidden" ? 3 : 1)
        }, counts: { .init() })
      let activity = MacSidebarProjectActivity()
      let folder = NSView()
      let more = NSView()
      let all = SidebarHiddenMarker(sessions: sessions, state: state, live: live)
      let overflow = SidebarHiddenMarker(
        sessions: Array(sessions.suffix(1)), state: state, live: live)
      var folderMarks: [SidebarMarker?] = []
      var moreMarks: [SidebarMarker?] = []
      func showFolder() {
        activity.show(all, projectID: "project", in: folder) { folderMarks.append($0) }
        activity.startIfNeeded("project", in: folder)
      }
      func showMore() {
        activity.show(overflow, projectID: "project", in: more) { moreMarks.append($0) }
        activity.startIfNeeded("project", in: more)
      }
      showFolder()
      activity.end("project", in: folder)
      showMore()
      showFolder()
      activity.end("project", in: more)
      #expect(folderMarks == [.needsYou(requests: 4), .needsYou(requests: 4)])
      #expect(moreMarks == [.needsYou(requests: 3)])
      #expect(reads == ["visible": 2, "hidden": 1])

      showMore()
      activity.end("project", in: more)
      await withCheckedContinuation { continuation in
        MainRunLoop.performAfterDisplay { continuation.resume() }
      }
      showMore()
      #expect(reads["hidden"] == 2, "unmounted projects release their observers")
      #expect(moreMarks == Array(repeating: .needsYou(requests: 3), count: 3))
    }

    @Test("Only the current visible folder request survives collapse and cell reuse")
    func nativePaging() async {
      let pager = SidebarProjectSource.Pager()
      let project = SessionProject(id: "folder", name: "Work", sessionIds: [])
      let menu = ProjectMenu(
        project: project, projects: [project], sort: .recent,
        actions: SidebarActions(sessions: SessionListActions()), rename: {}, confirmDelete: {})
      var calls = 0
      func show(
        expanded: Bool = true, loaded: Bool = false, loading: Bool = false, more: Bool = false,
        count: Int = 0
      ) {
        let pages = ProjectFolderPages(
          visibleCount: count, hasMore: more, isLoading: loading, isLoaded: loaded, showMore: {},
          load: { calls += 1 }, showsAll: true)
        let header = SidebarProjectSource(
          project: project, expanded: expanded, composing: false, opensBoard: true,
          memberCount: count, pages: pages, marker: nil, menu: menu, toggle: {},
          drop: { _ in false })
        pager.update(header)
      }
      show()
      show(expanded: false)
      show()
      await Task { @MainActor in }.value
      #expect(calls == 1)
      show(loading: true)
      show()
      await Task { @MainActor in }.value
      #expect(calls == 1, "a first-page failure waits until the folder is reopened")
      show(loaded: true, more: true, count: 10)
      show(loaded: true, more: true, count: 10)
      await Task { @MainActor in }.value
      #expect(calls == 2)
      show(loaded: true, more: true, count: 20)
      show(loaded: true, count: 30)
      await Task { @MainActor in }.value
      #expect(calls == 2)
    }

    @Test("Show more lists a page more, and reads the next page when loaded rows run out")
    func showMore() throws {
      var calls: [Int] = []
      var loads = 0
      let size = ProjectFolderPaging.pageSize
      let sessions = (0..<size + 2).map { SessionSummary(id: "s\($0)", title: "S\($0)") }
      func pages(shown: Int) -> ProjectFolderPages {
        ProjectFolderPages(
          project: work, sessions: sessions, paging: SidebarPaging(), shown: shown, selection: nil,
          load: { _ in loads += 1 }, setShown: { calls.append($0) })
      }
      let first = pages(shown: 0)
      #expect(first.visibleCount == ProjectFolderPaging.pageSize)
      first.showMore()
      #expect(calls == [size * 2])
      #expect(loads == 1)
      first.load?()
      #expect(loads == 2)
      let noLoad = ProjectFolderPages(
        project: work, sessions: sessions, paging: SidebarPaging(), shown: 0,
        selection: .session("s\(size + 1)"),
        load: nil, setShown: { _ in })
      // The open session stays listed even past the first page.
      #expect(noLoad.visibleCount == sessions.count)
      noLoad.showMore()
      #expect(noLoad.load == nil)
    }

    @Test("Show All Sessions lists every member, reads the pages left, and is kept")
    func showAllSessions() throws {
      defer { ProjectShowAll.set(work.id, false) }
      var calls: [Int] = []
      var loads = 0
      let sessions = (0..<ProjectFolderPaging.pageSize + 2).map {
        SessionSummary(id: "s\($0)", title: "S\($0)")
      }
      var paging = SidebarPaging()
      paging.projectsWithMore = [work.id]
      func pages(shown: Int?) -> ProjectFolderPages {
        ProjectFolderPages(
          project: work, sessions: sessions, paging: paging, shown: shown, selection: nil,
          load: { _ in loads += 1 }, setShown: { calls.append($0) })
      }
      let off = pages(shown: nil)
      #expect(!off.showsAll)
      off.setShowsAll(true)
      #expect(calls == [ProjectFolderPaging.all])
      #expect(loads == 1, "the pages left are read")
      #expect(ProjectShowAll.shows(work.id))
      // A later launch starts with it on: every loaded member is listed.
      let kept = pages(shown: nil)
      #expect(kept.showsAll)
      #expect(kept.visibleCount == sessions.count)
      kept.setShowsAll(false)
      #expect(calls.last == 0)
      #expect(!ProjectShowAll.shows(work.id))
      #expect(pages(shown: nil).visibleCount == ProjectFolderPaging.pageSize)
    }
  }
#endif
