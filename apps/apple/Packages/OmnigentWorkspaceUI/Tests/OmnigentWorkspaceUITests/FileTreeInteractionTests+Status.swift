#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentWorkspaceUI

  extension FileTreeInteractionTests {
    @Test("reusing a tree status cell changes its retry target and clears its previous controls")
    func statusReuse() async throws {
      let source = ListedSource([:])
      let model = FileTreeModel(source: source)
      let cell = FileTreeStatusCell(frame: CGRect(x: 0, y: 0, width: 126, height: 22))
      let failure = WorkspaceFailure(.forbidden, message: "Access denied")
      func row(_ path: String, _ content: FileTreeModel.RowContent) -> FileTreeModel.Row {
        .init(id: path, directory: path, depth: 2, content: content)
      }
      cell.show(row("first", .failure(failure)), model: model)
      cell.show(row("second", .failure(failure)), model: model)
      cell.layoutSubtreeIfNeeded()
      let button = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let label = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(button.title == "Retry" && !button.isHidden)
      #expect(button.frame.minX >= label.frame.maxX)
      button.performClick(nil)
      for _ in 0..<100 where source.requests.isEmpty { await Task.yield() }
      #expect(source.requests == ["list second"])
      cell.show(row("third", .loading), model: model)
      let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      #expect(button.isHidden && !spinner.isHidden)
      cell.show(row("third", .empty), model: model)
      #expect(spinner.isHidden && label.stringValue == "Empty folder")
      cell.show(row("third", .note("More results are available")), model: model)
      #expect(button.isHidden && label.stringValue == "More results are available")
    }
  }
#endif
