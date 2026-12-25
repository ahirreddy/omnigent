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
    let cases: [(String, [UInt64])] = [
      ("@@ -2,3 +4 @@ fn x", [2, 3, 4, 1]), ("@@ -0,0 +1,2 @@", [0, 0, 1, 2]),
    ]
    for (raw, exp) in cases {
      let hdr = try #require(DiffHunk.ranges(raw))
      #expect([hdr.oldStart, hdr.oldCount, hdr.newStart, hdr.newCount] == exp)
    }
    let ins = DiffHunk(header: "@@ -3,0 +4,2 @@", lines: [])
    #expect(DiffHunk.ranges("bad") == nil && (ins.oldFirst, ins.oldEnd, ins.newFirst) == (4, 4, 4))
    let (gaps, lines) = (DiffContext.gaps(twoHunks, lineCount: nil), (1...30).map { "line \($0)" })
    let gap = try #require(DiffContext.gaps(twoHunks, lineCount: 30).first { $0.index == 1 })
    let state = DiffContextState(lines: lines)
    let rev = try #require(state.expanding(gap, .below).expanding(gap, .above).reveals[1])
    let shown = DiffContext.revealed(gap, rev, lines: lines)
    #expect(gaps.map(\.index) == [0, 1, 2] && gaps.map(\.count) == [1, 15, nil])
    #expect(
      DiffContext.gaps(twoHunks, lineCount: 30).last?.count == 8
        && DiffContext.gaps(twoHunks, lineCount: 22).count == 2)
    #expect(
      DiffContext.gaps(Samples.addedDiff, lineCount: 10).isEmpty
        && DiffContext.hidden(gap, rev) == 0)
    #expect(
      rev == .init(top: 10, bottom: 5) && shown.top.first?.newNumber == 5
        && shown.bottom.last?.newNumber == 19)
    #expect(
      state.expanding(gap, .all).reveals[1]?.top == 15
        && DiffContextState.lines(of: "a\n\nb") == ["a", "", "b"])
    let corpus = DiffFind.corpus([
      .init(diff: twoHunks), .init(path: "new.txt", previousPath: "old.txt", kind: .renamed),
    ])
    func find(_ qry: String, fold: Bool = false, regex: Bool = false, lim: Int = 500)
      -> DiffFindResult
    {
      DiffFind.matches(in: corpus, query: qry, matchCase: fold, regex: regex, limit: lim)
    }
    let all = find("t").matches
    let prev = DiffFindMatch(
      target: .init(path: "src/a.txt", kind: .line, side: .new, line: 21, text: "gone"),
      range: 0..<1)
    #expect(corpus.filter { $0.kind == .path }.map(\.text) == ["src/a.txt", "new.txt", "old.txt"])
    #expect(find("three").matches.count == 2 && find("three", fold: true).matches.count == 1)
    #expect(find("^tw.*e$", regex: true).matches.map(\.target.text) == ["twentyone", "TWENTYONE"])
    #expect(find("(", regex: true).invalid && find("t", lim: 3).truncated)
    #expect(
      DiffFind.firstAtOrBelow(all, paths: ["src/a.txt", "new.txt"], top: "new.txt")
        == all.firstIndex { $0.target.path == "new.txt" })
    #expect(
      DiffFind.step(from: 3, forward: true, count: 4) == 0
        && all[DiffFind.refreshedIndex(all, previous: prev)].target.line == 21)
    let flt = [
      StackedDiffFile(path: "src/A.rs", kind: .modified),
      .init(path: "lib/new.rs", previousPath: "lib/old.rs", kind: .renamed),
    ]
    #expect(ChangedPathFilter.filter(flt, query: " src\\a ").map(\.path) == ["src/A.rs"])
    #expect(ChangedPathFilter.filter(flt, query: "OLD").map(\.path) == ["lib/new.rs"])
    #expect(
      ChangedPathFilter.visible(flt, query: "", hiding: ["src/A.rs"]).map(\.path) == ["lib/new.rs"])
    let fpr = try #require(DiffFingerprint.of(twoHunks))
    var (moved, renamed) = (twoHunks, Samples.mainDiff)
    (moved.hunks[1].lines[2].text, renamed.change, renamed.oldPath) = ("21", .renamed, "old.rs")
    let file = StackedDiffFile(diff: renamed)
    #expect(
      DiffFingerprint.of(twoHunks) == fpr && DiffFingerprint.isVerified(fpr)
        && DiffFingerprint.of(moved) != fpr)
    #expect(
      DiffFingerprint.of(Samples.tooLargeDiff) == nil
        && !DiffFingerprint.isVerified(DiffFingerprint.unverified(head: "abc")))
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
    let lib = Samples.libDiff.path
    let placed = StackedDiffView.placements(
      Samples.libDiff,
      among: [anc(lib, .new, 1), anc(lib, .old, 3), anc(lib, .new, 3), anc("other.rs", .new, 1)])
    #expect(DiffLineAnchor.all(ctxLine, path: "a") == [anc("a", .old, 3), anc("a", .new, 4)])
    #expect(
      DiffLineAnchor.of(delLine, path: "a") == anc("a", .old, 7)
        && placed.values.joined().count == 3)
    #expect(
      placed[1] == [anc(lib, .new, 1)] && placed[3] == [anc(lib, .old, 3), anc(lib, .new, 3)])
    let start = DiffLineSelection(path: "a", side: .new, start: 5, end: 5, hunk: 0)
    let down = start.extended(to: anc("a", .new, 8), hunk: 0)
    let (upward, side, hunk) = (
      down.extended(to: anc("a", .new, 2), hunk: 0), start.extended(to: anc("a", .old, 8), hunk: 0),
      start.extended(to: anc("a", .new, 40), hunk: 1)
    )
    #expect((down.start, down.end) == (5, 8) && (upward.start, upward.end) == (2, 8))
    #expect((side.start, side.end, side.side) == (8, 8, .old) && (hunk.start, hunk.hunk) == (40, 1))
    #expect(down.contains(anc("a", .new, 6)) && !down.contains(anc("a", .old, 6)))
  }
}

#if os(macOS)
  @Suite("Diff viewer, stacked diff, and changed files views", .serialized)
  struct DiffAndChangesViewTests {
    private func changesWin(
      _ model: ChangesModel, src: any WorkspaceDataSource,
      onOpen: @escaping (ChangedFile) -> Void = { _ in }
    ) -> Win {
      Win(
        ChangedFilesList(model: model, source: src, actions: .none, onOpen: onOpen).makeView(),
        width: 360, height: 400)
    }
    @Test func diffViewerNavigationLayoutsAndStackedDiff() async throws {
      let modes: [(DiffLayoutMode, CGFloat)] = [
        (.automatic, 859), (.automatic, 860), (.unified, 2_000), (.split, 100),
      ]
      #expect(modes.map { $0.0.resolved(width: $0.1) } == [.unified, .split, .unified, .split])
      var (nav, none) = (HunkNavigator(total: 2), HunkNavigator(total: 0))
      #expect((nav.label, nav.previous(), nav.next(), nav.next()) == ("2 changes", 0, 1, 1))
      #expect(
        (nav.label, none.label, none.next(), none.previous()) == (
          "Change 2 of 2", "No changes", nil, nil
        ))
      let diffWin = Win(
        DiffViewerView(diff: Samples.libDiff, mode: .unified, source: SampleSrc(), actions: .none)
          .makeView(),
        width: 1_000, height: 420)
      defer { diffWin.close() }
      let total = Samples.libDiff.hunks.count
      #expect(total >= 2)
      #expect(try diffWin.shows("\(total) changes"))
      let seg = try #require(diffWin.segmentedPickers.first)
      let box = seg.convert(seg.bounds, to: diffWin.host)
      let (nextPt, prevPt) = (
        CGPoint(x: box.maxX - box.width / 4, y: box.midY),
        CGPoint(x: box.minX + box.width / 4, y: box.midY)
      )
      func expectStep(_ idx: Int, _ act: () throws -> Void) async throws {
        try act()
        await diffWin.settleTasks()
        #expect(try diffWin.shows("Change \(idx) of \(total)"))
      }
      try await expectStep(1) { try diffWin.click(nextPt) }
      try await diffWin.tap(CGRect(x: 400, y: 200, width: 0, height: 0))
      try await expectStep(2) { try diffWin.press(keyCode: 45, characters: "n") }
      try await expectStep(1) { try diffWin.click(prevPt) }
      try await diffWin.tapKey(45, "n")
      try await expectStep(1) { try diffWin.press(keyCode: 35, characters: "p") }
      let picker = try #require(diffWin.popUps.first { $0.numberOfItems == 3 })
      let tbl = try #require(try diffWin.view(MacFileDiffScroll.self).documentView as? NSTableView)
      let unifiedRows = tbl.numberOfRows
      try diffWin.choose("Side by Side", in: try #require(picker.menu))
      await diffWin.settleTasks()
      #expect(
        tbl.numberOfRows == Samples.libDiff.splitRows.count && tbl.numberOfRows != unifiedRows)
      let files = [Samples.mainDiff, Samples.addedDiff, Samples.tooLargeDiff]
      let stacked = Win(StackedDiffView(files: files).makeView(), width: 620, height: 520)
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
      try stacked.choose(Samples.mainDiff.path, in: menu)
      await stacked.settleTasks()
      #expect(hdrs()[1].minY > shut[1].minY)
      for _ in 0..<2 { try await stacked.tap(btnBox) }
      #expect(hdrs()[1].minY == open[1].minY)
      try await stacked.tap(open[0])
      let oneShut = hdrs()
      #expect(oneShut[1].minY < open[1].minY && oneShut[0].minY == open[0].minY)
    }
    @Test func changedFilesSelectionReopenFailureAndComparisons() async throws {
      let sample = SampleSrc()
      let browser = Browser(source: sample)
      var opened: [String] = []
      let listWin = changesWin(browser.changes, src: sample) { opened.append($0.path) }
      defer { listWin.close() }
      await listWin.expectWait { browser.changes.state.value != nil }
      await listWin.settleTasks()
      let files = try #require(browser.changes.state.value?.files)
      let rows = listWin.allViews.compactMap { $0 as? NSTableRowView }
        .map { $0.convert($0.bounds, to: listWin.host) }.sorted { $0.minY < $1.minY }
      try #require(files.count >= 2 && rows.count == files.count)
      try listWin.click(rows[1])
      await listWin.expectWait {
        opened == [files[1].path] && browser.changes.selection == files[1].path
      }
      try listWin.click(rows[0])
      await listWin.expectWait { opened == [files[1].path, files[0].path] }
      await browser.open(.diff(path: files[0].path))
      #expect(browser.changes.selection == files[0].path)
      await browser.open(.file(path: "readme.md", line: nil))
      #expect(browser.changes.selection == nil)
      await listWin.settleTasks()
      browser.changes.selection = files[0].path
      await listWin.expectWait { opened == [files[1].path, files[0].path, files[0].path] }
      let failing = ListedSource(fail: true)
      let failModel = ChangesModel(source: failing)
      let failWin = changesWin(failModel, src: failing)
      defer { failWin.close() }
      await failWin.expectWait { failModel.state.failure != nil }
      await failWin.settleTasks()
      #expect(try failWin.shows("The server broke"))
      let reads = failing.changesReads
      failing.changesFail = false
      try failWin.click(try #require(failWin.controlFrames.last))
      await failWin.expectWait { failing.changesReads > reads && failModel.state.failure == nil }
      let (src, key) = (ListedSource(), "test.workspace.comparison." + UUID().uuidString)
      src.comparisonPreferenceKey = key
      defer { UserDefaults.standard.removeObject(forKey: key) }
      src.features = .init(branchPoint: true, revisions: true, refs: true, commits: true)
      src.branches = [.init(revision: "topic", subject: "")]
      src.commits = [.init(revision: "12345678abcdef", subject: "Add a test")]
      let compBrowser = Browser(source: src)
      let chg = compBrowser.changes
      let compWin = changesWin(chg, src: src)
      defer { compWin.close() }
      try #require(await compWin.wait { chg.snapshot != nil && !compWin.popUps.isEmpty })
      try compWin.pick("Last Commit")
      let chosen = WorkspaceComparisonChoice.revisions(base: "HEAD~1", head: "HEAD")
      await compWin.expectWait { src.choice == chosen }
      await compBrowser.open(.diff(path: "a.txt"))
      #expect(compBrowser.diff.value == Samples.mainDiff && src.comparedPaths == ["a.txt"])
      let reloaded = ChangesModel(source: src)
      await reloaded.reload()
      #expect(reloaded.choice == chosen)
      src.comparisonFailure = .init(.server, message: "No common history")
      await chg.choose(.revisions(base: "other", head: "topic"))
      #expect(
        chg.state.failure?.message == "No common history"
          && compBrowser.diff.failure?.message == "No common history")
      var closed = 0
      src.comparisonFailure = nil
      let formWin = OffscreenWindow(
        RevisionForm(model: chg) { closed += 1 }, width: 390, height: 200)
      defer { formWin.close() }
      try #require(await formWin.wait { formWin.popUps.count == 2 })
      let compare = try #require(formWin.appKitButtons.first { $0.title == "Compare" })
      let baseFld = try formWin.view(NSTextField.self, id: "workspace.revision.base")
      try formWin.click(baseFld)
      try formWin.type("   ")
      #expect(!compare.isEnabled)
      try formWin.pick("12345678  Add a test", popUp: 0)
      #expect(compare.isEnabled && baseFld.stringValue == "12345678abcdef")
      try formWin.pick("topic", popUp: 1)
      try await formWin.clickWait(compare) {
        src.choice == .revisions(base: "12345678abcdef", head: "topic")
      }
      #expect(closed == 1)
      let fallSrc = ListedSource()
      fallSrc.features = .init(branchPoint: true)
      fallSrc.comparisonFailure = .init(.unavailable, message: "No branch point")
      let fallModel = ChangesModel(source: fallSrc)
      await fallModel.reload()
      #expect(
        fallModel.state.value == fallSrc.changesList && fallModel.fallback == "No branch point")
      fallSrc.comparisonFailure = .init(.forbidden, message: "No file access")
      await fallModel.reload()
      #expect(fallModel.state.failure?.kind == .forbidden && fallSrc.changesReads == 1)
    }
  }
#endif
