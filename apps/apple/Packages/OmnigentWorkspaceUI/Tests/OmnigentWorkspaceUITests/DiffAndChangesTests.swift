import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import SceneKit
import Testing

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

typealias WorkspaceFile = OmnigentWorkspaceUI.WorkspaceFile
typealias FileCommentLine = OmnigentWorkspaceUI.FileCommentLine
typealias SampleSrc = SampleWorkspaceDataSource
typealias Samples = WorkspaceSamples
typealias WSFail = WorkspaceFailure
typealias Browser = WorkspaceBrowserModel
typealias MDTable = MarkdownTableSource
typealias MDDoc = MarkdownEditingDocument

func chk(_ flags: Bool..., loc: SourceLocation = #_sourceLocation) {
  for ok in flags { #expect(ok, sourceLocation: loc) }
}
@discardableResult func run<Val>(_ val: Val, _ act: (Val) throws -> Void) rethrows -> Val {
  try act(val)
  return val
}
@discardableResult func arun<Val>(_ val: Val, _ act: (Val) async throws -> Void) async rethrows
  -> Val
{
  try await act(val)
  return val
}
func mod<Val>(_ val: Val, _ edit: (inout Val) throws -> Void) rethrows -> Val {
  var copy = val
  try edit(&copy)
  return copy
}
func ent(_ path: String, _ kind: WorkspaceEntryKind = .file, _ size: UInt64? = nil)
  -> WorkspaceEntry
{ .init(path: path, kind: kind, size: size) }
extension FileTreeModel { func has(_ id: String) -> Bool { rows.contains { $0.id == id } } }

// swiftlint:disable async_without_await
final class ListedSource: WorkspaceDataSource {
  typealias Fail = WSFail
  private let sample = SampleSrc()
  var (entries, nextCursors): ([String: [WorkspaceEntry]], [String: String])
  var (canBrowseHost, changesFail, changesReads) = (false, false, 0)
  var (absoluteRoot, comparisonPreferenceKey): (String?, String?)
  var (requests, searchedFolders, comparedPaths) = ([] as [String], [] as [String], [] as [String])
  var (pathSearches, branches) = ([] as [[String]], [] as [WorkspaceRevision])
  var commits: [WorkspaceRevision] = []
  var (failure, commentsFailure): (Fail?, Fail?)
  var comparisonFailure: Fail?
  var beforeDirectoryRead: (() async -> Void)?
  var (matches, features) = (PathSearchResult(entries: []), WorkspaceComparisonFeatures())
  var (choice, changesList): (WorkspaceComparisonChoice?, ChangesList) = (nil, Samples.changes)
  init(_ entries: [String: [WorkspaceEntry]] = [:], root: String? = nil, fail: Bool = false) {
    (self.entries, nextCursors, absoluteRoot, changesFail) = (entries, [:], root, fail)
  }
  func listDirectory(_ path: String, after cur: String?) async throws(Fail) -> DirectoryPage {
    requests.append("list \(path)")
    let err = failure
    await beforeDirectoryRead?()
    if let err { throw err }
    return .init(
      directory: path, entries: entries[path] ?? [],
      nextCursor: cur == nil ? nextCursors[path] : nil)
  }
  func readFile(_ path: String) async throws(Fail) -> WorkspaceFile {
    try await sample.readFile(path)
  }
  func searchPaths(_ qry: String, under dir: String, include: String, exclude: String)
    async throws(Fail) -> PathSearchResult
  {
    requests.append("search \(qry)")
    _ = (pathSearches.append([qry, include, exclude]), searchedFolders.append(dir))
    if let failure { throw failure }
    return matches
  }
  func searchContent(_ qry: ContentSearchQuery) async throws(Fail) -> ContentSearchResult {
    try await sample.searchContent(qry)
  }
  func comparisonCapabilities() async throws(Fail) -> WorkspaceComparisonFeatures { features }
  func revisionSuggestions(commits: Bool) async throws(Fail) -> [WorkspaceRevision] {
    commits ? self.commits : branches
  }
  func comparison(_ pick: WorkspaceComparisonChoice) async throws(Fail) -> WorkspaceComparisonResult
  {
    if let comparisonFailure { throw comparisonFailure }
    choice = pick
    return .init(files: changesList, title: "main → topic", workingCopy: false) { path in
      self.comparedPaths.append(path)
      return Samples.mainDiff
    }
  }
  func changes() async throws(Fail) -> ChangesList {
    changesReads += 1
    if changesFail { throw Fail(.server, message: "The server broke") }
    return changesList
  }
  func diff(_ path: String) async throws(Fail) -> FileDiff { try await sample.diff(path) }
  func absoluteLocation(of path: String) -> String? {
    absoluteRoot.map { path.isEmpty ? $0 : "\($0)/\(path)" }
  }
  func save(_ path: String, text: String, base: String?) async throws(Fail) -> FileSaveResult {
    .saved
  }
  func comments(on path: String, text: String) async throws(Fail) -> [FileCommentLine] {
    if let commentsFailure { throw commentsFailure }
    return []
  }
  func addComment(_ body: String, on span: FileTextSpan) async throws(Fail) {}
  // swiftlint:disable:next discouraged_optional_boolean
  func updateComment(_ id: String, body: String?, open: Bool?) async throws(Fail) {}
  func deleteComment(_ id: String) async throws(Fail) {}
  func sendCommentsToAgent(_ ids: [String]) async throws(Fail) {}
}
// swiftlint:enable async_without_await

#if os(macOS)
  typealias Win = OffscreenWindow<NSView>
  typealias RevFix = ReviewFixtures
  final class ReviewSpy {
    var log: [String] = []
    var failure: WSFail?
  }
  func withWin(
    _ view: NSView, _ wid: CGFloat = 760, _ hgt: CGFloat = 480, _ body: (Win) async throws -> Void
  ) async throws {
    let win = Win(view, width: wid, height: hgt)
    defer { win.close() }
    try await body(win)
  }
  enum ReviewFixtures {
    static func resetUI() {
      _ = (SystemSideEffects.install(), SystemSideEffects.reset())
      for key in ["workspace.fileViewMode", "workspace.showsComments"] {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }
    static func textFile(_ path: String = "poems/haiku.txt", _ txt: String = "old pond\n")
      -> WorkspaceFile
    {
      .init(
        path: path, byteCount: UInt64(txt.utf8.count),
        preview: .text(.init(text: txt, lineCount: 1)))
    }
    static func editor(
      path: String = "poems/haiku.txt", text: String = "old pond\n", ending: LineEnding = .lf
    ) -> FileEditor {
      run(
        FileEditor(path: path, text: text, lineEnding: ending) { _, _ in
          await Task.yield()
          return .saved
        }
      ) { $0.autosaveDelay = nil }
    }
    static func comment(
      _ id: String, body: String = "Check this", anchor: String? = "old pond", isOpen: Bool = true,
      canModify: Bool = true
    ) -> FileCommentLine {
      .init(
        id: id, line: 1, body: body, anchor: anchor, author: "ada",
        createdAt: Date(timeIntervalSince1970: 1_793_502_799), isOpen: isOpen, canModify: canModify)
    }
    static func context(
      comments: [FileCommentLine] = [], canComment: Bool = true, spy: ReviewSpy = ReviewSpy()
    ) -> FileReviewContext {
      func rec(_ entry: String) throws(WSFail) {
        if let failure = spy.failure { throw failure }
        spy.log.append(entry)
      }
      return mod(
        FileReviewContext(
          comments: comments, canComment: canComment,
          add: { body, span throws(WSFail) in try rec("add \(body)@\(span.reference)") },
          reveal: { _ in }, attach: { spy.log.append("attach \($0.reference)") },
          ask: { spy.log.append("ask \($0.text)") })
      ) {
        $0.update = { cmt, body, open throws(WSFail) in
          try rec("upd \(cmt.id):\(body ?? "-"):\(open.map(String.init) ?? "-")")
        }
        $0.delete = { cmt throws(WSFail) in try rec("del \(cmt.id)") }
        $0.sendAll = { () throws(WSFail) in try rec("sendAll") }
      }
    }
  }
  extension OffscreenWindow {
    var appKitButtons: [NSButton] {
      allViews.compactMap { $0 as? NSButton }.filter {
        !($0 is NSPopUpButton) && !$0.isHiddenOrHasHiddenAncestor
      }.sorted {
        let (lhs, rhs) = ($0.convert($0.bounds, to: host), $1.convert($1.bounds, to: host))
        return abs(lhs.midY - rhs.midY) < 8 ? lhs.minX < rhs.minX : lhs.midY < rhs.midY
      }
    }
    var editableFields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY
      }
    }
    var segmentedPickers: [NSSegmentedControl] { allViews.compactMap { $0 as? NSSegmentedControl } }
    var popUps: [NSPopUpButton] { allViews.compactMap { $0 as? NSPopUpButton } }
    func view<T: NSView>(_: T.Type, id: String? = nil) throws -> T {
      try #require(
        allViews.compactMap { $0 as? T }.first { id == nil || $0.accessibilityIdentifier() == id })
    }
    func button(id: String) throws -> NSButton {
      try #require(appKitButtons.first { $0.accessibilityIdentifier() == id })
    }
    func clickID(_ id: String) throws { try click(try button(id: id)) }
    func allText() throws -> String { try shownText().joined(separator: "\n") }
    func wait(_ ready: () -> Bool) async -> Bool { await waitUntil(timeout: .seconds(5), ready) }
    func expectWait(_ ready: () -> Bool, loc: SourceLocation = #_sourceLocation) async {
      #expect(await wait(ready), sourceLocation: loc)
    }
    func click(_ rect: CGRect) throws { try click(CGPoint(x: rect.midX, y: rect.midY)) }
    func tap(_ rect: CGRect) async throws { _ = try await (click(rect), settleTasks()) }
    func tapKey(_ code: UInt16, _ chars: String) async throws {
      _ = try await (press(keyCode: code, characters: chars), settleTasks())
    }
    func fill(_ idx: Int = 0, _ text: String, enter: Bool = false) throws {
      try click(try #require(editableFields.dropFirst(idx).first))
      try type(text)
      if enter { try pressReturn() }
    }
    func pick(_ title: String, popUp: Int = 0) throws {
      try choose(title, in: try menu(ofPopUp: popUp))
    }
    func clickWait(_ item: NSView, loc: SourceLocation = #_sourceLocation, _ ready: () -> Bool)
      async throws
    { _ = try await (click(item), expectWait(ready, loc: loc)) }
    func pressReturn(modifiers: NSEvent.ModifierFlags = []) throws {
      try press(keyCode: 36, characters: "\r", modifiers: modifiers)
    }
    func pressEscape() throws { try press(keyCode: 53, characters: "\u{1B}") }
    func clickSegment(_ idx: Int, of picker: NSSegmentedControl? = nil) throws {
      let ctl = try picker ?? #require(segmentedPickers.first)
      let box = ctl.convert(ctl.bounds, to: host)
      let step = box.width / CGFloat(max(ctl.segmentCount, 1))
      try click(CGPoint(x: box.minX + step * (CGFloat(idx) + 0.5), y: box.midY))
    }
    func contextMenuUnder(_ point: CGPoint) throws -> NSMenu? {
      if let menu = try contextMenu(at: point) { return menu }
      guard
        let evt = NSEvent.mouseEvent(
          with: .rightMouseDown, location: host.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
      else { throw OffscreenWindowError.eventUnavailable }
      return allViews.reversed().first {
        $0.convert($0.bounds, to: host).contains(point) && $0.menu(for: evt) != nil
      }?.menu(for: evt)
    }
    @discardableResult func pressShortcut(
      _ chars: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = .command
    ) throws -> Bool {
      guard
        let evt = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: activeWindow.windowNumber,
          context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
          keyCode: keyCode)
      else { throw OffscreenWindowError.eventUnavailable }
      defer { settle(0.05) }
      return activeWindow.performKeyEquivalent(with: evt)
    }
    @discardableResult func sendMenuCommand(_ action: Selector) -> Bool {
      defer { settle(0.05) }
      return activeWindow.firstResponder?.tryToPerform(
        action, with: NSMenuItem(title: "", action: action, keyEquivalent: "")) ?? false
    }
    func menu(ofPopUp idx: Int) throws -> NSMenu {
      let btn = try #require(popUps.dropFirst(idx).first)
      let box = btn.convert(btn.bounds, to: host)
      return try openMenu(CGPoint(x: box.midX, y: box.midY))
    }
  }
#endif

@Suite("Stacked diff model, projection, and anchors") struct StackedDiffModelTests {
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
    for (raw, exp) in [
      ("@@ -2,3 +4 @@ fn x", [2, 3, 4, 1] as [UInt64]), ("@@ -0,0 +1,2 @@", [0, 0, 1, 2]),
    ] {
      let hdr = try #require(DiffHunk.ranges(raw))
      #expect([hdr.oldStart, hdr.oldCount, hdr.newStart, hdr.newCount] == exp)
    }
    let ins = DiffHunk(header: "@@ -3,0 +4,2 @@", lines: [])
    let (gaps, lines) = (DiffContext.gaps(twoHunks, lineCount: nil), (1...30).map { "line \($0)" })
    let gap = try #require(DiffContext.gaps(twoHunks, lineCount: 30).first { $0.index == 1 })
    let state = DiffContextState(lines: lines)
    let rev = try #require(state.expanding(gap, .below).expanding(gap, .above).reveals[1])
    let shown = DiffContext.revealed(gap, rev, lines: lines)
    let corpus = DiffFind.corpus([
      .init(diff: twoHunks), .init(path: "new.txt", previousPath: "old.txt", kind: .renamed),
    ])
    func find(_ qry: String, fold: Bool = false, regex: Bool = false, lim: Int = 500)
      -> DiffFindResult
    { DiffFind.matches(in: corpus, query: qry, matchCase: fold, regex: regex, limit: lim) }
    let all = find("t").matches
    let prev = DiffFindMatch(
      target: .init(path: "src/a.txt", kind: .line, side: .new, line: 21, text: "gone"),
      range: 0..<1)
    let flt = [
      StackedDiffFile(path: "src/A.rs", kind: .modified),
      .init(path: "lib/new.rs", previousPath: "lib/old.rs", kind: .renamed),
    ]
    let fpr = try #require(DiffFingerprint.of(twoHunks))
    let moved = mod(twoHunks) { $0.hunks[1].lines[2].text = "21" }
    let renamed = mod(Samples.mainDiff) { ($0.change, $0.oldPath) = (.renamed, "old.rs") }
    let file = StackedDiffFile(diff: renamed)
    chk(
      DiffHunk.ranges("bad") == nil, (ins.oldFirst, ins.oldEnd, ins.newFirst) == (4, 4, 4),
      gaps.map(\.index) == [0, 1, 2], gaps.map(\.count) == [1, 15, nil],
      DiffContext.gaps(twoHunks, lineCount: 30).last?.count == 8,
      DiffContext.gaps(twoHunks, lineCount: 22).count == 2,
      DiffContext.gaps(Samples.addedDiff, lineCount: 10).isEmpty, DiffContext.hidden(gap, rev) == 0,
      rev == .init(top: 10, bottom: 5), shown.top.first?.newNumber == 5,
      shown.bottom.last?.newNumber == 19, state.expanding(gap, .all).reveals[1]?.top == 15,
      DiffContextState.lines(of: "a\n\nb") == ["a", "", "b"],
      corpus.filter { $0.kind == .path }.map(\.text) == ["src/a.txt", "new.txt", "old.txt"],
      find("three").matches.count == 2, find("three", fold: true).matches.count == 1,
      find("^tw.*e$", regex: true).matches.map(\.target.text) == ["twentyone", "TWENTYONE"],
      find("(", regex: true).invalid, find("t", lim: 3).truncated,
      DiffFind.firstAtOrBelow(all, paths: ["src/a.txt", "new.txt"], top: "new.txt")
        == all.firstIndex { $0.target.path == "new.txt" },
      DiffFind.step(from: 3, forward: true, count: 4) == 0,
      all[DiffFind.refreshedIndex(all, previous: prev)].target.line == 21,
      ChangedPathFilter.filter(flt, query: " src\\a ").map(\.path) == ["src/A.rs"],
      ChangedPathFilter.filter(flt, query: "OLD").map(\.path) == ["lib/new.rs"],
      ChangedPathFilter.visible(flt, query: "", hiding: ["src/A.rs"]).map(\.path) == ["lib/new.rs"],
      DiffFingerprint.of(twoHunks) == fpr, DiffFingerprint.isVerified(fpr),
      DiffFingerprint.of(moved) != fpr, DiffFingerprint.of(Samples.tooLargeDiff) == nil,
      !DiffFingerprint.isVerified(DiffFingerprint.unverified(head: "abc")), file.kind == .renamed,
      file.renamedFrom == "old.rs", file.added == renamed.added)
  }
  @Test func projectionAnchorsPlacementsAndSelections() throws {
    let anc = { DiffLineAnchor(path: $0, side: $1, line: $2) }
    let (path, proj) = ("Sources/Worker.swift", StackedDiffProjection())
    let file = SampleDiffs.diff(path: path, hunks: [.init(old: 1, new: 1, lines: [.added("Ex")])])
    let anchor = anc(path, .new, 1)
    var content = StackedDiffContent(files: [.init(diff: file)])
    content.annotations.lines[anchor] = { _ in WorkspaceLabel("Open") }
    let orig = proj.layout(content, split: false, expands: false)
    let loc = try #require(
      orig.rows.compactMap { if case .annotation(let ann) = $0.row { ann } else { nil } }.first)
    (content.scroll, content.annotations.lines[anchor], content.annotations.selection) = (
      .init(token: 2, target: .file(path)), { _ in WorkspaceLabel("Resolved") },
      .init(path: path, side: .new, start: 1, end: 1, hunk: 0)
    )
    let kept = proj.layout(content, split: false, expands: false) === orig
    content.annotations.lines.removeValue(forKey: anchor)
    let rem = proj.layout(content, split: false, expands: false)
    let splitDiff = proj.layout(content, split: true, expands: false) !== rem
    content.collapsed.insert(path)
    let shut = proj.layout(content, split: true, expands: false)
    let ctxLine = DiffLine(
      kind: .context, oldNumber: 3, newNumber: 4, text: "x", missingNewline: false)
    let delLine = DiffLine(
      kind: .removed, oldNumber: 7, newNumber: nil, text: "y", missingNewline: false)
    let lib = Samples.libDiff.path
    let placed = StackedDiffView.placements(
      Samples.libDiff,
      among: [anc(lib, .new, 1), anc(lib, .old, 3), anc(lib, .new, 3), anc("other.rs", .new, 1)])
    let start = DiffLineSelection(path: "a", side: .new, start: 5, end: 5, hunk: 0)
    let down = start.extended(to: anc("a", .new, 8), hunk: 0)
    let upward = down.extended(to: anc("a", .new, 2), hunk: 0)
    let side = start.extended(to: anc("a", .old, 8), hunk: 0)
    let hunk = start.extended(to: anc("a", .new, 40), hunk: 1)
    chk(
      kept, loc.view(in: content) == nil, rem.rows.count == orig.rows.count - 1, splitDiff,
      shut.rows.count == 1, shut.lineIDs.isEmpty,
      DiffLineAnchor.all(ctxLine, path: "a") == [anc("a", .old, 3), anc("a", .new, 4)],
      DiffLineAnchor.of(delLine, path: "a") == anc("a", .old, 7), placed.values.joined().count == 3,
      placed[1] == [anc(lib, .new, 1)], placed[3] == [anc(lib, .old, 3), anc(lib, .new, 3)],
      (down.start, down.end) == (5, 8), (upward.start, upward.end) == (2, 8),
      (side.start, side.end, side.side) == (8, 8, .old), (hunk.start, hunk.hunk) == (40, 1),
      down.contains(anc("a", .new, 6)), !down.contains(anc("a", .old, 6)))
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
      var (nav, none) = (HunkNavigator(total: 2), HunkNavigator(total: 0))
      chk(
        [
          (DiffLayoutMode.automatic, CGFloat(859)), (.automatic, 860), (.unified, 2_000),
          (.split, 100),
        ].map { $0.0.resolved(width: $0.1) } == [.unified, .split, .unified, .split],
        (nav.label, nav.previous(), nav.next(), nav.next()) == ("2 changes", 0, 1, 1),
        (nav.label, none.label, none.next(), none.previous()) == (
          "Change 2 of 2", "No changes", nil, nil
        ))
      try await withWin(
        DiffViewerView(diff: Samples.libDiff, mode: .unified, source: SampleSrc(), actions: .none)
          .makeView(), 1_000, 420
      ) { diffWin in
        let total = Samples.libDiff.hunks.count
        chk(total >= 2, try diffWin.shows("\(total) changes"))
        let seg = try #require(diffWin.segmentedPickers.first)
        let box = seg.convert(seg.bounds, to: diffWin.host)
        let nextPt = CGPoint(x: box.maxX - box.width / 4, y: box.midY)
        let prevPt = CGPoint(x: box.minX + box.width / 4, y: box.midY)
        @MainActor func expectStep(_ idx: Int, _ act: () throws -> Void) async throws {
          _ = try await (act(), diffWin.settleTasks())
          #expect(try diffWin.shows("Change \(idx) of \(total)"))
        }
        try await expectStep(1) { try diffWin.click(nextPt) }
        try await diffWin.tap(CGRect(x: 400, y: 200, width: 0, height: 0))
        try await expectStep(2) { try diffWin.press(keyCode: 45, characters: "n") }
        try await expectStep(1) { try diffWin.click(prevPt) }
        try await diffWin.tapKey(45, "n")
        try await expectStep(1) { try diffWin.press(keyCode: 35, characters: "p") }
        let picker = try #require(diffWin.popUps.first { $0.numberOfItems == 3 })
        let tbl = try #require(
          try diffWin.view(MacFileDiffScroll.self).documentView as? NSTableView)
        let unifiedRows = tbl.numberOfRows
        try diffWin.choose("Side by Side", in: try #require(picker.menu))
        await diffWin.settleTasks()
        chk(tbl.numberOfRows == Samples.libDiff.splitRows.count, tbl.numberOfRows != unifiedRows)
      }
      let files = [Samples.mainDiff, Samples.addedDiff, Samples.tooLargeDiff]
      try await withWin(StackedDiffView(files: files).makeView(), 620, 520) { stacked in
        let hdrs = {
          stacked.controlFrames.filter { $0.minY > 20 && $0.height < 60 && $0.width > 400 }
        }
        let open = hdrs()
        try #require(open.count >= 2)
        let btn = try stacked.button(id: "workspace.diff.collapseAll")
        let btnBox = btn.convert(btn.bounds, to: stacked.host)
        try await stacked.tap(btnBox)
        let (shut, menu) = (hdrs(), try stacked.menu(ofPopUp: 0))
        _ = try await (stacked.choose(Samples.mainDiff.path, in: menu), stacked.settleTasks())
        let afterMenu = hdrs()[1].minY
        for _ in 0..<2 { try await stacked.tap(btnBox) }
        let afterToggle = hdrs()[1].minY
        try await stacked.tap(open[0])
        let oneShut = hdrs()
        chk(
          shut[1].minY < open[1].minY, menu.items.dropFirst().map(\.title) == files.map(\.path),
          afterMenu > shut[1].minY, afterToggle == open[1].minY, oneShut[1].minY < open[1].minY,
          oneShut[0].minY == open[0].minY)
      }
    }
    @Test func changedFilesSelectionReopenFailureAndComparisons() async throws {
      let (sample, browser) = (SampleSrc(), Browser(source: SampleSrc()))
      var opened: [String] = []
      let listWin = changesWin(browser.changes, src: sample) { opened.append($0.path) }
      defer { listWin.close() }
      await listWin.expectWait { browser.changes.state.value != nil }
      await listWin.settleTasks()
      let files = try #require(browser.changes.state.value?.files)
      let rows = listWin.allViews.compactMap { $0 as? NSTableRowView }.map {
        $0.convert($0.bounds, to: listWin.host)
      }.sorted { $0.minY < $1.minY }
      try #require(files.count >= 2 && rows.count == files.count)
      try listWin.click(rows[1])
      await listWin.expectWait {
        opened == [files[1].path] && browser.changes.selection == files[1].path
      }
      try listWin.click(rows[0])
      await listWin.expectWait { opened == [files[1].path, files[0].path] }
      await browser.open(.diff(path: files[0].path))
      let diffSel = browser.changes.selection
      await browser.open(.file(path: "readme.md", line: nil))
      let clearedSel = browser.changes.selection == nil
      await listWin.settleTasks()
      browser.changes.selection = files[0].path
      await listWin.expectWait { opened == [files[1].path, files[0].path, files[0].path] }
      let failing = ListedSource(fail: true)
      let failModel = ChangesModel(source: failing)
      let failWin = changesWin(failModel, src: failing)
      defer { failWin.close() }
      await failWin.expectWait { failModel.state.failure != nil }
      await failWin.settleTasks()
      let (brokeShown, reads) = (try failWin.shows("The server broke"), failing.changesReads)
      failing.changesFail = false
      try failWin.click(try #require(failWin.controlFrames.last))
      await failWin.expectWait { failing.changesReads > reads && failModel.state.failure == nil }
      let (src, key) = (ListedSource(), "test.workspace.comparison." + UUID().uuidString)
      defer { UserDefaults.standard.removeObject(forKey: key) }
      (src.comparisonPreferenceKey, src.features) = (
        key, .init(branchPoint: true, revisions: true, refs: true, commits: true)
      )
      (src.branches, src.commits) = (
        [.init(revision: "topic", subject: "")],
        [.init(revision: "12345678abcdef", subject: "Add a test")]
      )
      let compBrowser = Browser(source: src)
      let chg = compBrowser.changes
      let compWin = changesWin(chg, src: src)
      defer { compWin.close() }
      try #require(await compWin.wait { chg.snapshot != nil && !compWin.popUps.isEmpty })
      try compWin.pick("Last Commit")
      let chosen = WorkspaceComparisonChoice.revisions(base: "HEAD~1", head: "HEAD")
      await compWin.expectWait { src.choice == chosen }
      await compBrowser.open(.diff(path: "a.txt"))
      let reloaded = await arun(ChangesModel(source: src)) { await $0.reload() }
      src.comparisonFailure = .init(.server, message: "No common history")
      await chg.choose(.revisions(base: "other", head: "topic"))
      let (chgErr, diffErr) = (chg.state.failure?.message, compBrowser.diff.failure?.message)
      var closed = 0
      src.comparisonFailure = nil
      let formWin = OffscreenWindow(
        RevisionForm(model: chg) { closed += 1 }, width: 390, height: 200)
      defer { formWin.close() }
      try #require(await formWin.wait { formWin.popUps.count == 2 })
      let compare = try #require(formWin.appKitButtons.first { $0.title == "Compare" })
      let baseFld = try formWin.view(NSTextField.self, id: "workspace.revision.base")
      _ = try (formWin.click(baseFld), formWin.type("   "))
      let disabledBlank = !compare.isEnabled
      try formWin.pick("12345678  Add a test", popUp: 0)
      let pickedCommit = (compare.isEnabled, baseFld.stringValue)
      try formWin.pick("topic", popUp: 1)
      try await formWin.clickWait(compare) {
        src.choice == .revisions(base: "12345678abcdef", head: "topic")
      }
      let fallSrc = run(ListedSource()) {
        $0.features = .init(branchPoint: true)
        $0.comparisonFailure = .init(.unavailable, message: "No branch point")
      }
      let fallModel = await arun(ChangesModel(source: fallSrc)) { await $0.reload() }
      let fallback = (fallModel.state.value == fallSrc.changesList, fallModel.fallback)
      fallSrc.comparisonFailure = .init(.forbidden, message: "No file access")
      await fallModel.reload()
      chk(
        diffSel == files[0].path, clearedSel, brokeShown,
        compBrowser.diff.value == Samples.mainDiff, src.comparedPaths == ["a.txt"],
        reloaded.choice == chosen, chgErr == "No common history", diffErr == "No common history",
        disabledBlank, pickedCommit.0, pickedCommit.1 == "12345678abcdef", closed == 1, fallback.0,
        fallback.1 == "No branch point", fallModel.state.failure?.kind == .forbidden,
        fallSrc.changesReads == 1)
    }
  }
#endif

// swiftlint:disable legacy_objc_type
@Suite("Markdown editing, outline, tables, and media") struct MarkdownAndMediaTests {
  private func apply(_ fmt: MarkdownFormat, _ marked: String) -> String {
    let raw = marked as NSString
    let (start, end) = (raw.range(of: "«").location, raw.range(of: "»").location)
    let txt = marked.replacingOccurrences(of: "«", with: "").replacingOccurrences(of: "»", with: "")
    let edit = MarkdownFormatting.apply(
      fmt, to: txt, selection: NSRange(location: start, length: end - start - 1))
    let res = (txt as NSString).replacingCharacters(in: edit.range, with: edit.text) as NSString
    let after = res.replacingCharacters(
      in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "»")
    return (after as NSString).replacingCharacters(
      in: NSRange(location: edit.selection.location, length: 0), with: "«")
  }
  @Test func markdownBlocksFindFormattingOutlineAndClipboard() throws {
    let orig =
      "\n# Note 🐚\n\n| Field | Value |\n|---|---|\n| A | B |\n\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n\nEnd.\n"
    let doc = MDDoc(orig)
    let diag = try #require(doc.blocks.first { $0.isDiagram })
    let initOK = (doc.source == orig, doc.blocks.count == 4, diag.isCode, !diag.startsInSource)
    diag.source = diag.source.replacingOccurrences(of: "A --> B", with: "B --> C")
    let match = try #require(doc.matches("B -->").ordered.first)
    let sel = doc.rangeInDocument(match.range, block: diag)
    let cmt = FileCommentLine(id: "c", line: 10, body: "Check", anchor: "B -->")
    let rnd =
      "🐚 See **Café** [guide](https://example.org/target) and `code`\nnext &amp; final.\n\nSeparate."
    let (uni, rndDoc) = (MDDoc("🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~"), MDDoc(rnd))
    let tblDoc = MDDoc("| **First** cell | Next |\n| --- | --- |")
    let hits = { (qry: String) in
      rndDoc.matches(qry).ordered.map { (rnd as NSString).substring(with: $0.range) }
    }
    let spanHit = "guide](https://example.org/target) and `code`\nnext &amp; final"
    let prose = "«# Heading\n\n🐚 one\n\n- two»"
    let boldProse = "«# **Heading**\n\n**🐚 one**\n\n- **two**»"
    let out = MarkdownOutline(
      "Intro [ref][docs].\n\n# Setup ##\nInstall.\n\n```sh\n# not a heading\n```\n\n## Use **the** `cli`\n####### seven\n### [Links](https://example.com)\n\n[docs]: https://example.com/docs"
    )
    let clip = "🥝 **bold** and [docs](https://example.org)"
    let oldRng = NSRange(try #require(clip.range(of: "old")), in: clip)
    let docRng = NSRange(try #require(clip.range(of: "docs")), in: clip)
    let html = try #require(
      MarkdownClipboard.renderedHTML(
        "# Heading\n\n**bold**\n\n| a | b |\n|---|---|\n|1|2|\n\n<script>x()</script>"))
    chk(
      initOK.0, initOK.1, initOK.2, initOK.3,
      MDDoc("~~~mermaid\n~~~").blocks.first?.startsInSource == true,
      doc.source == orig.replacingOccurrences(of: "A --> B", with: "B --> C"),
      (doc.source as NSString).substring(with: sel) == "B -->", doc.selection(for: cmt) == match,
      uni.matches(" beta ").ordered.map(\.range.location) == [2, 7, 11],
      uni.matches("  \n").ordered.isEmpty,
      [
        ("&", ["&amp;"]), ("see café guide", ["See **Café** [guide"]), ("final. separate", []),
        ("GUIDE AND CODE NEXT & FINAL", [spanHit]),
      ].allSatisfy { hits($0.0) == $0.1 }, rndDoc.matches("target").sourceBlocks == [0],
      tblDoc.matches("first cell").ordered.count == 1, tblDoc.matches("cell next").ordered.isEmpty,
      [
        (MarkdownFormat.bold, "a «word» b", "a **«word»** b"),
        (.bold, "a **«word»** b", "a «word» b"), (.italic, "«x»", "*«x»*"),
        (.code, "run «ls»", "run `«ls»`"), (.strikethrough, "«»", "~~«»~~"),
        (.link, "see «docs» now", "see [docs](«https://») now"), (.bold, prose, boldProse),
        (.bold, boldProse, prose), (.heading2, "«Title»", "«## Title»"),
        (.heading2, "«## Title»", "«Title»"), (.bulletList, "«one\ntwo»", "«- one\n- two»"),
        (.numberedList, "«one\n\ntwo»", "«1. one\n\n2. two»"),
        (.taskList, "«- one»", "«- [ ] one»"), (.quote, "«one\n»two", "«> one»\ntwo"),
        (.paragraph, "«# a\n- b»", "«a\nb»"), (.heading1, "x\nab«»c\ny", "x\n# ab«»c\ny"),
      ].allSatisfy { apply($0.0, $0.1) == $0.2 },
      out.headings.map(\.title) == ["Setup", "Use the cli", "Links"],
      out.headings.map(\.level) == [1, 2, 3], MarkdownOutline("Just text.").headings.isEmpty,
      out.sections[1].text.contains("# not a heading"),
      out.sections[1].text.hasSuffix("[docs]: https://example.com/docs"),
      MarkdownClipboard.selectedSource(clip, range: oldRng) == "**old**",
      MarkdownClipboard.selectedSource(clip, range: docRng) == "[docs](<https://example.org>)",
      html.contains("<h1>Heading</h1>"), html.contains("<table>"), !html.contains("<script>"))
  }
  @Test func markdownTablesEditInsertAlignMoveAndUndo() async throws {
    let src = "\n| One  | Two |\n|:-----|----:|\n| 🐈  | `a\\|b` |\n\n"
    var edited = try #require(MDTable(src))
    let cell = MDTable.Cell(row: 1, column: 1)
    let rawCell = String(src[try #require(Range(edited.range(of: cell), in: src))])
    edited.set("**ok** | 値", at: cell)
    let txt = "前\n\nreplace me\n後"
    let repRng = NSRange(try #require(txt.range(of: "replace me")), in: txt)
    let chg = try #require(MDTable.insertion(rows: 3, columns: 2, into: txt, at: repRng))
    let insDoc = MDDoc(
      txt.replacingCharacters(in: try #require(Range(chg.range, in: txt)), with: chg.text))
    var pad = try #require(MDTable("| A | B |\n| --- |   -----  |"))
    for (align, suffix) in [
      (MDTable.ColumnAlignment.center, "| --- |   :-----:  |"), (.right, "| --- |   -----:  |"),
      (nil, "| --- |   -----  |"),
    ] {
      pad.align(column: 1, to: align)
      chk(pad.alignment(of: 1) == align, pad.source.hasSuffix(suffix))
    }
    var moved = try #require(MDTable("A | B\n:--- | ---:\nα | β\none"))
    moved.move(.column, from: 0, to: 1)
    let movedCol = (moved.rows.map { $0.text(0) }, moved.delimiter.text(0))
    _ = (moved.insert(.row, at: 1), moved.set("two", at: .init(row: 1, column: 0)))
    _ = (moved.move(.row, from: 1, to: 3), moved.remove(.column, at: 1))
    let tblTxt = "| A | B |\n|---|---|\n| 1 | 2 |"
    let doc = MDDoc(tblTxt)
    let block = try #require(doc.blocks.first)
    var tbl = try #require(MDTable(block.source))
    var writes: [String] = []
    let edit = FileEditor(
      path: "table.md", text: tblTxt.replacingOccurrences(of: "\n", with: "\r\n"), lineEnding: .crlf
    ) { content, _ in
      writes.append(content)
      return .saved
    }
    let undo = UndoManager()
    (edit.autosaveDelay, undo.groupsByEvent) = (nil, false)
    _ = (undo.beginUndoGrouping(), tbl.set("3", at: .init(row: 1, column: 1)))
    block.source = tbl.source
    edit.textEdited { doc.source }
    doc.rememberTableChange(from: tblTxt, editor: edit, undo: undo)
    undo.endUndoGrouping()
    let afterEdit = (edit.isDirty, edit.text.hasSuffix("3 |"))
    undo.undo()
    let afterUndo = (doc.source == tblTxt, !edit.isDirty)
    _ = await (undo.redo(), edit.save())
    chk(
      rawCell == "`a\\|b`",
      edited.source == src.replacingOccurrences(of: "`a\\|b`", with: "**ok** \\| 値"),
      MDTable(edited.source)?.text(at: cell) == "**ok** \\| 値", insDoc.blocks.count == 3,
      insDoc.blocks[1].isTable, MDTable.insertion(rows: 0, columns: 1, into: "", at: repRng) == nil,
      movedCol.0 == ["B", "β", ""], movedCol.1 == "---:", moved.rows[3].text(0) == "two",
      MDTable(moved.source)?.width == 1, afterEdit.0, afterEdit.1, afterUndo.0, afterUndo.1,
      doc.source == tbl.source, writes == [tbl.source.replacingOccurrences(of: "\n", with: "\r\n")])
  }
  @Test func mediaModelsPdfGeometryAndVideoStreaming() async throws {
    typealias VLoad = WorkspaceVideoLoader
    let bytes: (UInt32) -> [UInt8] = { word in
      [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
    }
    let vals: [Float32] = [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0]
    let stl =
      Data(count: 80) + bytes(1) + Data(vals.flatMap { bytes($0.bitPattern) }) + Data([0, 0])
    let meshes = ModelPreviewView.meshes(
      in: try #require(ModelPreviewView.scene(stl, format: .stl)))
    let obj = Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8)
    let box = CGRect(x: 0, y: 0, width: 600, height: 800)
    let line = CGRect(x: 60, y: 600, width: 300, height: 20)
    let frac = try #require(PDFCommentCoordinator.fraction(line, in: box))
    let pdfSpan = FileTextSpan.pdf("Total", mark: PdfMark(page: 3, rects: [frac]), path: "a.pdf")
    let (chunk, plan) = (VLoad.chunkLength, VLoad.Plan(start: 10, end: 20))
    let part = WorkspaceVideoChunk(
      data: Data("cdef".utf8), offset: 2, totalLength: 10, videoType: "video/mp4")
    let whole = WorkspaceVideoChunk(
      data: Data("0123456789".utf8), offset: 0, totalLength: 10, videoType: "video/mp4")
    let facts = try VLoad.facts(of: part)
    var ranges: [(UInt64, UInt64)] = []
    let play = WorkspaceVideoPlayback()
    play.play { offset, length throws(WSFail) in
      ranges.append((offset, length))
      throw WSFail(.runnerOffline, message: "asleep")
    }
    let (loading, deadline) = (play.phase == .loading, ContinuousClock.now + .seconds(20))
    while play.phase == .loading, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    let failed = (play.phase == .failed, !ranges.isEmpty)
    play.stop()
    chk(
      ModelPreviewView.canRead(.stl), ModelPreviewView.canRead(.obj), !meshes.isEmpty,
      ModelPreviewView.scene(obj, format: .obj) != nil,
      ModelPreviewView.scene(Data("bad".utf8), format: .obj) == nil,
      meshes.first?.geometry?.materials.first?.lightingModel == .physicallyBased,
      frac == CGRect(x: 0.1, y: 0.225, width: 0.5, height: 0.025), pdfSpan.linesTitle == "page 3",
      PDFCommentCoordinator.pageRect(frac, in: box) == line,
      PDFCommentCoordinator.fraction(.zero, in: box) == nil, plan.length(from: 10) == 10,
      plan.length(from: 20) == 0, VLoad.Plan(start: 0, end: nil).length(from: 5_000_000) == chunk,
      VLoad.Plan(start: 0, end: 5 * chunk).length(from: 0) == chunk,
      try VLoad.slice(part, from: 2, length: 3) == Data("cde".utf8),
      try VLoad.slice(whole, from: 7, length: 5) == Data("789".utf8), facts.type == "public.mpeg-4",
      facts.length == 10, loading, failed.0, failed.1, play.phase == .idle, play.player == nil)
    #expect(throws: VLoad.Failure.misplacedBytes) { try VLoad.slice(part, from: 1, length: 1) }
    #expect(throws: VLoad.Failure.unsupportedType) {
      try VLoad.facts(of: .init(data: Data(), offset: 0, totalLength: 10, videoType: nil))
    }
    #expect(throws: VLoad.Failure.unknownLength) {
      try VLoad.facts(
        of: .init(data: Data(), offset: 0, totalLength: nil, videoType: "video/quicktime"))
    }
  }
}  // swiftlint:enable legacy_objc_type
