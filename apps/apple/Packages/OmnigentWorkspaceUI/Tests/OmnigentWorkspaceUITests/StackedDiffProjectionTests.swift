import Testing

@testable import OmnigentWorkspaceUI

@MainActor
struct StackedDiffProjectionTests {
  @Test func reviewUpdatesReuseGeometryUntilRowsChange() throws {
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
}
