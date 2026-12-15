#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Native single-file diff", .serialized)
  struct MacFileDiffTests {
    @Test("Horizontal scrolling exposes full unified lines and resizing keeps the visible change")
    func resize() async throws {
      let long = String(repeating: "column.", count: 64)
      var hunks: [SampleDiffs.Hunk] = []
      for index in 0..<42 {
        let lines: [SampleDiffs.Line] = [
          .removed("old-\(index)"), .added("new-\(index)"), .context(long),
        ]
        hunks.append(.init(old: UInt64(index * 4 + 1), new: UInt64(index * 5 + 1), lines: lines))
      }
      let diff = SampleDiffs.diff(path: "Sources/Example.swift", hunks: hunks)
      let screen = OffscreenWindow(
        DiffViewerView(diff: diff, source: SampleWorkspaceDataSource()).makeView(), width: 640,
        height: 360)
      defer { screen.close() }
      await flush(screen)
      let scroll = try #require(screen.allViews.compactMap { $0 as? MacFileDiffScroll }.first)
      let table = try #require(scroll.documentView as? NSTableView)
      #expect(table.numberOfRows == 4 * hunks.count)
      #expect(table.bounds.width > scroll.documentVisibleRect.width)
      let removed = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? MacPatchLineView)
      #expect(removed.code.stringValue == "old-0")
      let point = removed.code.convert(CGPoint(x: 6, y: removed.code.bounds.midY), to: screen.host)
      try screen.click(point, clickCount: 2)
      await flush(screen)
      let editor = try #require(removed.code.currentEditor())
      let selection = try #require(Range(editor.selectedRange, in: editor.string))
      #expect(editor.string[selection] == "old")
      let targetHunk = 15
      let oldSideRow = targetHunk * 4 + 1
      scroll.contentView.scroll(to: CGPoint(x: 160, y: table.rect(ofRow: oldSideRow).minY + 3))
      scroll.reflectScrolledClipView(scroll.contentView)
      await flush(screen)
      #expect(scroll.documentVisibleRect.minX > 0)
      screen.window.setContentSize(CGSize(width: 980, height: 360))
      await flush(screen)
      #expect(table.numberOfRows == 3 * hunks.count)
      let pairedRow = targetHunk * 3 + 1
      #expect(abs(table.rect(ofRow: pairedRow).minY + 3 - scroll.documentVisibleRect.minY) < 2)
      #expect(scroll.documentVisibleRect.minX == 0)
      let pair = try #require(table.view(atColumn: 0, row: pairedRow, makeIfNecessary: true))
      let fields = pair.subviews.compactMap { ($0 as? MacPatchLineView)?.code }
      #expect(fields.map(\.stringValue) == ["old-15", "new-15"])
      let selectable = fields.allSatisfy { $0.isSelectable }
      #expect(selectable)
      screen.window.setContentSize(CGSize(width: 480, height: 360))
      await flush(screen)
      let newSideRow = targetHunk * 4 + 2
      #expect(abs(table.rect(ofRow: newSideRow).minY + 3 - scroll.documentVisibleRect.minY) < 2)
    }

    @Test("The widest code line includes composed text and the missing newline marker")
    func width() {
      let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
      let measure = PatchLineMeasure(font: font)
      var line = DiffLine(kind: .added, oldNumber: nil, newNumber: 1, text: "let note = \"📌\"\r")
      let expected = DiffText.display(line.text).size(withAttributes: [.font: font]).width
      #expect(measure.width(of: line) == ceil(expected))
      line.missingNewline = true
      #expect(measure.width(of: line) == ceil(expected) + 16)
    }
  }
#endif
