import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@MainActor
@Suite("Stacked diff model, projection, and anchors")
struct StackedDiffModelTests {
  private let twoHunks = SampleDiffs.diff(
    path: "src/a.txt",
    hunks: [
      .init(
        old: 2, new: 2,
        lines: [.context("two"), .removed("three"), .added("THREE"), .context("four")]),
      .init(
        old: 20, new: 20,
        lines: [.context("twenty"), .removed("twentyone"), .added("TWENTYONE"), .context("22")]),
    ])

  @Test func hunkRangesContextGapsFindFilterAndFingerprints() throws {
    let hdr = try #require(DiffHunk.ranges("@@ -2,3 +4 @@ fn x"))
    let add = try #require(DiffHunk.ranges("@@ -0,0 +1,2 @@"))
    let ins = DiffHunk(header: "@@ -3,0 +4,2 @@", lines: [])
    #expect([hdr.oldStart, hdr.oldCount, hdr.newStart, hdr.newCount] == [2, 3, 4, 1])
    #expect([add.oldStart, add.oldCount, add.newStart, add.newCount] == [0, 0, 1, 2])
    #expect(DiffHunk.ranges("bad") == nil && (ins.oldFirst, ins.oldEnd, ins.newFirst) == (4, 4, 4))
    let gaps = DiffContext.gaps(twoHunks, lineCount: nil)
    let lines = (1...30).map { "line \($0)" }
    let gap = try #require(DiffContext.gaps(twoHunks, lineCount: 30).first { $0.index == 1 })
    let state = DiffContextState(lines: lines)
    let rev = try #require(state.expanding(gap, .below).expanding(gap, .above).reveals[1])
    let shown = DiffContext.revealed(gap, rev, lines: lines)
    #expect(gaps.map(\.index) == [0, 1, 2] && gaps.map(\.count) == [1, 15, nil])
    #expect(DiffContext.gaps(twoHunks, lineCount: 30).last?.count == 8)
    #expect(DiffContext.gaps(twoHunks, lineCount: 22).count == 2)
    #expect(DiffContext.gaps(WorkspaceSamples.addedDiff, lineCount: 10).isEmpty)
    #expect(rev == DiffGapReveal(top: 10, bottom: 5) && DiffContext.hidden(gap, rev) == 0)
    #expect(shown.top.first?.newNumber == 5 && shown.bottom.last?.newNumber == 19)
    #expect(state.expanding(gap, .all).reveals[1]?.top == 15)
    #expect(DiffContextState.lines(of: "a\n\nb") == ["a", "", "b"])
    let corpus = DiffFind.corpus([
      .init(diff: twoHunks), .init(path: "new.txt", previousPath: "old.txt", kind: .renamed),
    ])
    func find(_ qry: String, fold: Bool = false, regex: Bool = false, limit: Int = 500)
      -> DiffFindResult
    {
      DiffFind.matches(in: corpus, query: qry, matchCase: fold, regex: regex, limit: limit)
    }
    let all = find("t").matches
    let prev = DiffFindMatch(
      target: .init(path: "src/a.txt", kind: .line, side: .new, line: 21, text: "gone"),
      range: 0..<1)
    #expect(corpus.filter { $0.kind == .path }.map(\.text) == ["src/a.txt", "new.txt", "old.txt"])
    #expect(find("three").matches.count == 2 && find("three", fold: true).matches.count == 1)
    #expect(find("^tw.*e$", regex: true).matches.map(\.target.text) == ["twentyone", "TWENTYONE"])
    #expect(find("(", regex: true).invalid && find("t", limit: 3).truncated)
    let below = DiffFind.firstAtOrBelow(all, paths: ["src/a.txt", "new.txt"], top: "new.txt")
    #expect(below == all.firstIndex { $0.target.path == "new.txt" })
    #expect(DiffFind.step(from: 3, forward: true, count: 4) == 0)
    #expect(all[DiffFind.refreshedIndex(all, previous: prev)].target.line == 21)
    let flt = [
      StackedDiffFile(path: "src/A.rs", kind: .modified),
      .init(path: "lib/new.rs", previousPath: "lib/old.rs", kind: .renamed),
    ]
    #expect(ChangedPathFilter.filter(flt, query: " src\\a ").map(\.path) == ["src/A.rs"])
    #expect(ChangedPathFilter.filter(flt, query: "OLD").map(\.path) == ["lib/new.rs"])
    let vis = ChangedPathFilter.visible(flt, query: "", hiding: ["src/A.rs"]).map(\.path)
    #expect(vis == ["lib/new.rs"])
    let print = try #require(DiffFingerprint.of(twoHunks))
    var moved = twoHunks
    moved.hunks[1].lines[2].text = "21"
    var renamed = WorkspaceSamples.mainDiff
    (renamed.change, renamed.oldPath) = (.renamed, "old.rs")
    let file = StackedDiffFile(diff: renamed)
    #expect(DiffFingerprint.of(twoHunks) == print && DiffFingerprint.isVerified(print))
    #expect(DiffFingerprint.of(moved) != print)
    #expect(DiffFingerprint.of(WorkspaceSamples.tooLargeDiff) == nil)
    #expect(!DiffFingerprint.isVerified(DiffFingerprint.unverified(head: "abc")))
    #expect(file.kind == .renamed && file.renamedFrom == "old.rs" && file.added == renamed.added)
  }

  @Test func projectionAnchorsPlacementsAndSelections() throws {
    let anc = { DiffLineAnchor(path: $0, side: $1, line: $2) }
    let path = "Sources/Worker.swift"
    let file = SampleDiffs.diff(path: path, hunks: [.init(old: 1, new: 1, lines: [.added("Ex")])])
    let anchor = anc(path, .new, 1)
    var content = StackedDiffContent(files: [.init(diff: file)])
    content.annotations.lines[anchor] = { _ in WorkspaceLabel("Open") }
    let proj = StackedDiffProjection()
    let orig = proj.layout(content, split: false, expands: false)
    let loc = try #require(
      orig.rows.compactMap { if case .annotation(let ann) = $0.row { ann } else { nil } }.first)
    content.scroll = .init(token: 2, target: .file(path))
    content.annotations.lines[anchor] = { _ in WorkspaceLabel("Resolved") }
    content.annotations.selection = .init(path: path, side: .new, start: 1, end: 1, hunk: 0)
    #expect(proj.layout(content, split: false, expands: false) === orig)
    content.annotations.lines.removeValue(forKey: anchor)
    let rem = proj.layout(content, split: false, expands: false)
    #expect(loc.view(in: content) == nil && rem.rows.count == orig.rows.count - 1)
    #expect(proj.layout(content, split: true, expands: false) !== rem)
    content.collapsed.insert(path)
    let shut = proj.layout(content, split: true, expands: false)
    #expect(shut.rows.count == 1 && shut.lineIDs.isEmpty)
    let ctxLine = DiffLine(
      kind: .context, oldNumber: 3, newNumber: 4, text: "x", missingNewline: false)
    let delLine = DiffLine(
      kind: .removed, oldNumber: 7, newNumber: nil, text: "y", missingNewline: false)
    let lib = WorkspaceSamples.libDiff.path
    let placed = StackedDiffView.placements(
      WorkspaceSamples.libDiff,
      among: [anc(lib, .new, 1), anc(lib, .old, 3), anc(lib, .new, 3), anc("other.rs", .new, 1)])
    #expect(DiffLineAnchor.all(ctxLine, path: "a") == [anc("a", .old, 3), anc("a", .new, 4)])
    #expect(DiffLineAnchor.of(delLine, path: "a") == anc("a", .old, 7))
    #expect(
      placed[1] == [anc(lib, .new, 1)] && placed[3] == [anc(lib, .old, 3), anc(lib, .new, 3)])
    #expect(placed.values.joined().count == 3)
    let start = DiffLineSelection(path: "a", side: .new, start: 5, end: 5, hunk: 0)
    let down = start.extended(to: anc("a", .new, 8), hunk: 0)
    let upward = down.extended(to: anc("a", .new, 2), hunk: 0)
    let side = start.extended(to: anc("a", .old, 8), hunk: 0)
    let hunk = start.extended(to: anc("a", .new, 40), hunk: 1)
    #expect((down.start, down.end) == (5, 8) && (upward.start, upward.end) == (2, 8))
    #expect((side.start, side.end, side.side) == (8, 8, .old) && (hunk.start, hunk.hunk) == (40, 1))
    #expect(down.contains(anc("a", .new, 6)) && !down.contains(anc("a", .old, 6)))
  }
}

#if os(macOS)
  @MainActor
  @Suite("Diff viewer, stacked diff, and changed files views", .serialized)
  struct DiffAndChangesViewTests {
    private func changesWin(
      _ model: ChangesModel, src: any WorkspaceDataSource,
      onOpen: @escaping (ChangedFile) -> Void = { _ in }
    ) -> OffscreenWindow<NSView> {
      let view = ChangedFilesList(model: model, source: src, actions: .none, onOpen: onOpen)
      return OffscreenWindow(view.makeView(), width: 360, height: 400)
    }

    @Test func diffViewerNavigationLayoutsAndStackedDiff() async throws {
      #expect(DiffLayoutMode.automatic.resolved(width: 859) == .unified)
      #expect(DiffLayoutMode.automatic.resolved(width: 860) == .split)
      #expect(DiffLayoutMode.unified.resolved(width: 2_000) == .unified)
      #expect(DiffLayoutMode.split.resolved(width: 100) == .split)
      var nav = HunkNavigator(total: 2)
      let lbl = nav.label
      let prev = nav.previous()
      let next1 = nav.next()
      let next2 = nav.next()
      var none = HunkNavigator(total: 0)
      let noneNext = none.next()
      let nonePrev = none.previous()
      #expect(lbl == "2 changes" && prev == 0 && next1 == 1 && next2 == 1)
      #expect(nav.label == "Change 2 of 2" && none.label == "No changes")
      #expect(noneNext == nil && nonePrev == nil)
      let diffView = DiffViewerView(
        diff: WorkspaceSamples.libDiff, mode: .unified, source: SampleWorkspaceDataSource(),
        actions: .none)
      let diffWin = OffscreenWindow(diffView.makeView(), width: 1_000, height: 420)
      defer { diffWin.close() }
      let total = WorkspaceSamples.libDiff.hunks.count
      let showsTotal = try diffWin.shows("\(total) changes")
      #expect(total >= 2 && showsTotal)
      let seg = try #require(diffWin.segmentedPickers.first)
      let box = seg.convert(seg.bounds, to: diffWin.host)
      let nextPt = CGPoint(x: box.maxX - box.width / 4, y: box.midY)
      let prevPt = CGPoint(x: box.minX + box.width / 4, y: box.midY)
      func expectStep(_ idx: Int, _ act: () throws -> Void) async throws {
        try act()
        await diffWin.settleTasks()
        #expect(try diffWin.shows("Change \(idx) of \(total)"))
      }
      try await expectStep(1) { try diffWin.click(nextPt) }
      try diffWin.click(CGPoint(x: 400, y: 200))
      await diffWin.settleTasks()
      try await expectStep(2) { try diffWin.press(keyCode: 45, characters: "n") }
      try await expectStep(1) { try diffWin.click(prevPt) }
      try diffWin.press(keyCode: 45, characters: "n")
      await diffWin.settleTasks()
      try await expectStep(1) { try diffWin.press(keyCode: 35, characters: "p") }
      let picker = try #require(diffWin.popUps.first { $0.numberOfItems == 3 })
      let scroll = try #require(diffWin.allViews.compactMap { $0 as? MacFileDiffScroll }.first)
      let tbl = try #require(scroll.documentView as? NSTableView)
      let unifiedRows = tbl.numberOfRows
      try diffWin.choose("Side by Side", in: try #require(picker.menu))
      await diffWin.settleTasks()
      #expect(tbl.numberOfRows == WorkspaceSamples.libDiff.splitRows.count)
      #expect(tbl.numberOfRows != unifiedRows)
      let files = [
        WorkspaceSamples.mainDiff, WorkspaceSamples.addedDiff, WorkspaceSamples.tooLargeDiff,
      ]
      let stacked = OffscreenWindow(
        StackedDiffView(files: files).makeView(), width: 620, height: 520)
      defer { stacked.close() }
      let hdrs = {
        stacked.controlFrames.filter { $0.minY > 20 && $0.height < 60 && $0.width > 400 }
      }
      let open = hdrs()
      try #require(open.count >= 2)
      let btn = try stacked.button(id: "workspace.diff.collapseAll")
      let btnBox = btn.convert(btn.bounds, to: stacked.host)
      try await stacked.tap(btnBox)
      let shut = hdrs()
      #expect(shut[1].minY < open[1].minY)
      let menu = try stacked.menu(ofPopUp: 0)
      #expect(menu.items.dropFirst().map(\.title) == files.map(\.path))
      try stacked.choose(WorkspaceSamples.mainDiff.path, in: menu)
      await stacked.settleTasks()
      #expect(hdrs()[1].minY > shut[1].minY)
      for _ in 0..<2 { try await stacked.tap(btnBox) }
      #expect(hdrs()[1].minY == open[1].minY)
      try await stacked.tap(open[0])
      let oneShut = hdrs()
      #expect(oneShut[1].minY < open[1].minY && oneShut[0].minY == open[0].minY)
    }

    @Test func changedFilesSelectionReopenFailureAndComparisons() async throws {
      let sample = SampleWorkspaceDataSource()
      let browser = WorkspaceBrowserModel(source: sample)
      var opened: [String] = []
      let listWin = changesWin(browser.changes, src: sample) { opened.append($0.path) }
      defer { listWin.close() }
      #expect(await listWin.wait { browser.changes.state.value != nil })
      await listWin.settleTasks()
      let files = try #require(browser.changes.state.value?.files)
      let rows = listWin.listRowPoints
      try #require(files.count >= 2 && rows.count == files.count)
      try listWin.click(rows[1])
      let picked1 = await listWin.wait {
        opened == [files[1].path] && browser.changes.selection == files[1].path
      }
      #expect(picked1)
      try listWin.click(rows[0])
      #expect(await listWin.wait { opened == [files[1].path, files[0].path] })
      await browser.open(.diff(path: files[0].path))
      #expect(browser.changes.selection == files[0].path)
      await browser.open(.file(path: "readme.md", line: nil))
      #expect(browser.changes.selection == nil)
      await listWin.settleTasks()
      browser.changes.selection = files[0].path
      #expect(await listWin.wait { opened == [files[1].path, files[0].path, files[0].path] })
      let failing = ListedSource(fail: true)
      let failModel = ChangesModel(source: failing)
      let failWin = changesWin(failModel, src: failing)
      defer { failWin.close() }
      #expect(await failWin.wait { failModel.state.failure != nil })
      await failWin.settleTasks()
      #expect(try failWin.shows("The server broke"))
      let reads = failing.changesReads
      failing.changesFail = false
      try failWin.click(try #require(failWin.controlFrames.last))
      #expect(await failWin.wait { failing.changesReads > reads && failModel.state.failure == nil })
      let src = ListedSource()
      let key = "test.workspace.comparison." + UUID().uuidString
      src.comparisonPreferenceKey = key
      defer { UserDefaults.standard.removeObject(forKey: key) }
      src.features = .init(branchPoint: true, revisions: true, refs: true, commits: true)
      src.branches = [.init(revision: "topic", subject: "")]
      src.commits = [.init(revision: "12345678abcdef", subject: "Add a test")]
      let compBrowser = WorkspaceBrowserModel(source: src)
      let chg = compBrowser.changes
      let compWin = changesWin(chg, src: src)
      defer { compWin.close() }
      let ready = await compWin.wait { chg.snapshot != nil && !compWin.popUps.isEmpty }
      try #require(ready)
      try compWin.choose("Last Commit", in: try compWin.menu(ofPopUp: 0))
      let chosen = WorkspaceComparisonChoice.revisions(base: "HEAD~1", head: "HEAD")
      #expect(await compWin.wait { src.choice == chosen })
      await compBrowser.open(.diff(path: "a.txt"))
      #expect(compBrowser.diff.value == WorkspaceSamples.mainDiff && src.comparedPaths == ["a.txt"])
      let reloaded = ChangesModel(source: src)
      await reloaded.reload()
      #expect(reloaded.choice == chosen)
      src.comparisonFailure = .init(.server, message: "No common history")
      await chg.choose(.revisions(base: "other", head: "topic"))
      #expect(chg.state.failure?.message == "No common history")
      #expect(compBrowser.diff.failure?.message == "No common history")
      var closed = 0
      src.comparisonFailure = nil
      let formWin = OffscreenWindow(
        RevisionForm(model: chg) { closed += 1 }, width: 390, height: 200)
      defer { formWin.close() }
      let popReady = await formWin.wait { formWin.popUps.count == 2 }
      try #require(popReady)
      let compare = try #require(formWin.appKitButtons.first { $0.title == "Compare" })
      let baseFld = try #require(
        formWin.editableFields.first { $0.accessibilityIdentifier() == "workspace.revision.base" })
      try formWin.click(baseFld)
      try formWin.type("   ")
      #expect(!compare.isEnabled)
      try formWin.choose("12345678  Add a test", in: try formWin.menu(ofPopUp: 0))
      #expect(compare.isEnabled && baseFld.stringValue == "12345678abcdef")
      try formWin.choose("topic", in: try formWin.menu(ofPopUp: 1))
      try formWin.click(compare)
      let applied = await formWin.wait {
        src.choice == .revisions(base: "12345678abcdef", head: "topic")
      }
      #expect(closed == 1 && applied)
      let fallSrc = ListedSource()
      fallSrc.features = .init(branchPoint: true)
      fallSrc.comparisonFailure = .init(.unavailable, message: "No branch point")
      let fallModel = ChangesModel(source: fallSrc)
      await fallModel.reload()
      #expect(fallModel.state.value == fallSrc.changesList)
      #expect(fallModel.fallback == "No branch point")
      fallSrc.comparisonFailure = .init(.forbidden, message: "No file access")
      await fallModel.reload()
      #expect(fallModel.state.failure?.kind == .forbidden && fallSrc.changesReads == 1)
    }
  }
#endif
