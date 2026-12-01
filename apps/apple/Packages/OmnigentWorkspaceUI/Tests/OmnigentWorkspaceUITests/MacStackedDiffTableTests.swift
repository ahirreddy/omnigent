#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  @MainActor
  struct MacStackedDiffTableTests {
    @Test func editingAnInlineCommentSurvivesAHeaderUpdate() async throws {
      let path = "Source.swift"
      let file = SampleDiffs.diff(
        path: path, hunks: [.init(old: 1, new: 1, lines: [.added("Source")])])
      let anchor = DiffLineAnchor(path: path, side: .new, line: 1)
      var content = StackedDiffContent(files: [.init(diff: file)])
      content.annotations.lines[anchor] = AnyView(
        TextField("Review draft", text: .constant("Draft")))
      let window = OffscreenWindow(StackedDiffList(content: content), width: 600, height: 270)
      defer { window.close() }
      let field = try #require(
        window.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      #expect(window.window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 1, length: 3))
      content.annotations.headers[path] = AnyView(Text("Viewed"))
      window.host.rootView = StackedDiffList(content: content)
      await window.settleTasks()
      #expect(field.currentEditor() === editor)
      #expect(editor.selectedRange() == NSRange(location: 1, length: 3))
    }

    @Test func distantFilesRecycleRowsAndKeepReviewActionsCurrent() async throws {
      let files = (0..<40).map { index in
        StackedDiffFile(
          diff: SampleDiffs.diff(
            path: "Source\(index).swift",
            hunks: [
              .init(old: 1, new: 1, lines: (1...20).map { .added("File \(index) line \($0)") })
            ]))
      }
      var content = StackedDiffContent(files: files)
      var completed: [Int] = []
      var top: String?
      var selected: DiffLineSelection?
      var actions = StackedDiffActions()
      actions.scrolled = { completed.append($0) }
      actions.topFileChanged = { top = $0 }
      content.annotations.select = { _ in Issue.record("A reused row invoked its previous action") }
      let window = OffscreenWindow(
        StackedDiffList(content: content, actions: actions), width: 600, height: 270)
      defer { window.close() }
      let table = try #require(window.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(table.numberOfRows == 40 * 22)
      let target = files[30].path
      content.scroll = .init(token: 3, target: .file(target))
      content.annotations.select = { selected = $0 }
      window.host.rootView = StackedDiffList(content: content, actions: actions)
      await window.settleTasks()
      #expect(completed == [3] && top == target)
      let faces = window.allViews.compactMap { $0 as? MacPatchLineView }
      #expect(faces.count < 45)
      let face = try #require(faces.first { $0.code.stringValue == "File 30 line 1" })
      let gutter = try #require(face.subviews.compactMap { $0 as? NSButton }.first)
      #expect(gutter.accessibilityLabel() == "Comment on line 1")
      gutter.performClick(nil)
      #expect(selected == .init(path: target, side: .new, start: 1, end: 1, hunk: 0))
      content.scroll = nil
      content.annotations.selection = selected
      window.host.rootView = StackedDiffList(content: content, actions: actions)
      await window.settleTasks()
      let second = try #require(faces.first { $0.code.stringValue == "File 30 line 2" })
      try window.click(
        second.convert(CGPoint(x: 8, y: second.bounds.midY), to: window.host), modifiers: .shift)
      #expect(selected == .init(path: target, side: .new, start: 1, end: 2, hunk: 0))
      content.collapsed.insert(target)
      window.host.rootView = StackedDiffList(content: content, actions: actions)
      await window.settleTasks()
      #expect(table.numberOfRows == 40 * 22 - 21)
    }
  }
#endif
