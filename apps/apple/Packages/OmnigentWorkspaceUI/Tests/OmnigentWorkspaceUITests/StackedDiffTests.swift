import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
@testable import OmnigentWorkspaceUI
import Testing

// MARK: - Review

/// Core rules for stacked diffs: hunk ranges, context expansion, find, path filtering, and
/// viewed fingerprints.
@Suite("Stacked diff review rules")
@MainActor
struct StackedDiffReviewTests {
  private let twoHunks = SampleDiffs.diff(
    path: "src/a.txt",
    hunks: [
      SampleDiffs.Hunk(
        old: 2, new: 2,
        lines: [.context("two"), .removed("three"), .added("THREE"), .context("four")]),
      SampleDiffs.Hunk(
        old: 20, new: 20,
        lines: [.context("twenty"), .removed("twentyone"), .added("TWENTYONE"), .context("22")]),
    ])

  @Test("Hunk headers parse ranges and omit implicit counts of one")
  func hunkRanges() throws {
    let header = try #require(DiffHunk.ranges("@@ -2,3 +4 @@ fn x"))
    #expect([header.oldStart, header.oldCount, header.newStart, header.newCount] == [2, 3, 4, 1])
    let added = try #require(DiffHunk.ranges("@@ -0,0 +1,2 @@"))
    #expect([added.oldStart, added.oldCount, added.newStart, added.newCount] == [0, 0, 1, 2])
    #expect(DiffHunk.ranges("not a header") == nil)
    let insertion = DiffHunk(header: "@@ -3,0 +4,2 @@", lines: [])
    #expect((insertion.oldFirst, insertion.oldEnd, insertion.newFirst) == (4, 4, 4))
  }

  @Test("Context gaps sit around hunks and expand in chunks from either end or in full")
  func gapsAndExpanding() throws {
    let gaps = DiffContext.gaps(twoHunks, lineCount: nil)
    #expect(gaps.map(\.index) == [0, 1, 2] && gaps.map(\.count) == [1, 15, nil])
    #expect(DiffContext.gaps(twoHunks, lineCount: 30).last?.count == 8)
    #expect(DiffContext.gaps(twoHunks, lineCount: 22).count == 2)
    #expect(DiffContext.gaps(WorkspaceSamples.addedDiff, lineCount: 10).isEmpty)

    let lines = (1...30).map { "line \($0)" }
    let gap = try #require(DiffContext.gaps(twoHunks, lineCount: 30).first { $0.index == 1 })
    let state = DiffContextState(lines: lines).expanding(gap, .below).expanding(gap, .above)
    let reveal = try #require(state.reveals[1])
    #expect(reveal == DiffGapReveal(top: 10, bottom: 5) && DiffContext.hidden(gap, reveal) == 0)
    let shown = DiffContext.revealed(gap, reveal, lines: lines)
    #expect(shown.top.first?.newNumber == 5 && shown.top.first?.oldNumber == 5)
    #expect(shown.bottom.last?.newNumber == 19)
    #expect(DiffContextState(lines: lines).expanding(gap, .all).reveals[1]?.top == 15)
    #expect(DiffContextState.lines(of: "a\n\nb") == ["a", "", "b"])
  }

  @Test("Find matches paths and lines with case, regex, limits, and refresh anchoring")
  func findAndNavigation() {
    let files = [
      StackedDiffFile(diff: twoHunks),
      StackedDiffFile(path: "new.txt", previousPath: "old.txt", kind: .renamed),
    ]
    let corpus = DiffFind.corpus(files)
    #expect(corpus.filter { $0.kind == .path }.map(\.text) == ["src/a.txt", "new.txt", "old.txt"])
    #expect(DiffFind.matches(in: corpus, query: "three", matchCase: false, regex: false).matches.count == 2)
    #expect(DiffFind.matches(in: corpus, query: "three", matchCase: true, regex: false).matches.count == 1)
    let pattern = DiffFind.matches(in: corpus, query: "^tw.*e$", matchCase: false, regex: true)
    #expect(pattern.matches.map(\.target.text) == ["twentyone", "TWENTYONE"])
    #expect(DiffFind.matches(in: corpus, query: "(", matchCase: false, regex: true).invalid)
    let capped = DiffFind.matches(in: corpus, query: "t", matchCase: false, regex: false, limit: 3)
    #expect(capped.matches.count == 3 && capped.truncated)

    let all = DiffFind.matches(in: corpus, query: "t", matchCase: false, regex: false).matches
    #expect(
      DiffFind.firstAtOrBelow(all, paths: ["src/a.txt", "new.txt"], top: "new.txt")
        == all.firstIndex { $0.target.path == "new.txt" })
    #expect(DiffFind.step(from: 3, forward: true, count: 4) == 0)
    let previous = DiffFindMatch(
      target: DiffFindTarget(path: "src/a.txt", kind: .line, side: .new, line: 21, text: "gone"),
      range: 0..<1)
    #expect(all[DiffFind.refreshedIndex(all, previous: previous)].target.line == 21)
  }

  @Test("Path filter handles slashes, case, old paths, and hidden files")
  func pathFilter() {
    let files = [
      StackedDiffFile(path: "src/A.rs", kind: .modified),
      StackedDiffFile(path: "lib/new.rs", previousPath: "lib/old.rs", kind: .renamed),
    ]
    #expect(ChangedPathFilter.filter(files, query: " src\\a ").map(\.path) == ["src/A.rs"])
    #expect(ChangedPathFilter.filter(files, query: "OLD").map(\.path) == ["lib/new.rs"])
    #expect(
      ChangedPathFilter.visible(files, query: "", hiding: ["src/A.rs"]).map(\.path)
        == ["lib/new.rs"])
  }

  @Test("Fingerprints track hunk content and patch files preserve diff metadata")
  func fingerprintsAndPatchFiles() throws {
    let print = try #require(DiffFingerprint.of(twoHunks))
    #expect(DiffFingerprint.of(twoHunks) == print && DiffFingerprint.isVerified(print))
    var moved = twoHunks
    moved.hunks[1].lines[2].text = "21"
    #expect(DiffFingerprint.of(moved) != print)
    #expect(DiffFingerprint.of(WorkspaceSamples.tooLargeDiff) == nil)
    #expect(!DiffFingerprint.isVerified(DiffFingerprint.unverified(head: "abc")))

    var renamed = WorkspaceSamples.mainDiff
    renamed.change = .renamed
    renamed.oldPath = "old.rs"
    let file = StackedDiffFile(diff: renamed)
    #expect(file.kind == .renamed && file.renamedFrom == "old.rs" && file.added == renamed.added)
  }
}

// MARK: - Projection & Annotations

@MainActor
@Suite("Stacked diff projection and anchors")
struct StackedDiffProjectionTests {
  @Test("Projection reuses layout across annotation updates until row structure changes")
  func reviewUpdatesReuseGeometryUntilRowsChange() throws {
    let path = "Sources/Worker.swift"
    let file = SampleDiffs.diff(
      path: path, hunks: [.init(old: 1, new: 1, lines: [.added("Example")])])
    let anchor = DiffLineAnchor(path: path, side: .new, line: 1)
    var content = StackedDiffContent(files: [.init(diff: file)])
    content.annotations.lines[anchor] = { _ in WorkspaceLabel("Open") }
    let projection = StackedDiffProjection()
    let original = projection.layout(content, split: false, expands: false)
    let location = try #require(
      original.rows.compactMap { entry -> StackedDiffAnnotation? in
        if case .annotation(let location) = entry.row { return location }
        return nil
      }.first)
    content.scroll = .init(token: 2, target: .file(path))
    content.annotations.lines[anchor] = { _ in WorkspaceLabel("Resolved") }
    content.annotations.selection = .init(path: path, side: .new, start: 1, end: 1, hunk: 0)
    #expect(projection.layout(content, split: false, expands: false) === original)
    content.annotations.lines.removeValue(forKey: anchor)
    #expect(location.view(in: content) == nil)
    let removed = projection.layout(content, split: false, expands: false)
    #expect(removed.rows.count == original.rows.count - 1)
    #expect(projection.layout(content, split: true, expands: false) !== removed)
    content.collapsed.insert(path)
    let collapsed = projection.layout(content, split: true, expands: false)
    #expect(collapsed.rows.count == 1 && collapsed.lineIDs.isEmpty)
  }

  @Test("Line anchors and placements map context and changed lines accurately")
  func anchorsAndPlacements() {
    let path = WorkspaceSamples.libDiff.path
    let context = DiffLine(
      kind: .context, oldNumber: 3, newNumber: 4, text: "x", missingNewline: false)
    #expect(
      DiffLineAnchor.all(context, path: "a")
        == [
          DiffLineAnchor(path: "a", side: .old, line: 3),
          DiffLineAnchor(path: "a", side: .new, line: 4),
        ])
    let removed = DiffLine(
      kind: .removed, oldNumber: 7, newNumber: nil, text: "y", missingNewline: false)
    #expect(DiffLineAnchor.of(removed, path: "a") == DiffLineAnchor(path: "a", side: .old, line: 7))

    let anchors: Set<DiffLineAnchor> = [
      DiffLineAnchor(path: path, side: .new, line: 1),
      DiffLineAnchor(path: path, side: .old, line: 3),
      DiffLineAnchor(path: path, side: .new, line: 3),
      DiffLineAnchor(path: "elsewhere.rs", side: .new, line: 1),
    ]
    let placements = StackedDiffView.placements(WorkspaceSamples.libDiff, among: anchors)
    #expect(placements[1] == [DiffLineAnchor(path: path, side: .new, line: 1)])
    #expect(
      placements[3]
        == [
          DiffLineAnchor(path: path, side: .old, line: 3),
          DiffLineAnchor(path: path, side: .new, line: 3),
        ])
    #expect(placements.values.joined().count == 3)
  }

  @Test("Shift-selection extends within side and hunk and resets across boundaries")
  func extendsSelections() {
    let start = DiffLineSelection(path: "a", side: .new, start: 5, end: 5, hunk: 0)
    let downward = start.extended(to: DiffLineAnchor(path: "a", side: .new, line: 8), hunk: 0)
    #expect((downward.start, downward.end) == (5, 8))
    let upward = downward.extended(to: DiffLineAnchor(path: "a", side: .new, line: 2), hunk: 0)
    #expect((upward.start, upward.end) == (2, 8))
    let otherSide = start.extended(to: DiffLineAnchor(path: "a", side: .old, line: 8), hunk: 0)
    #expect((otherSide.start, otherSide.end, otherSide.side) == (8, 8, .old))
    let otherHunk = start.extended(to: DiffLineAnchor(path: "a", side: .new, line: 40), hunk: 1)
    #expect((otherHunk.start, otherHunk.end, otherHunk.hunk) == (40, 40, 1))
    #expect(downward.contains(DiffLineAnchor(path: "a", side: .new, line: 6)))
    #expect(!downward.contains(DiffLineAnchor(path: "a", side: .old, line: 6)))
  }
}
