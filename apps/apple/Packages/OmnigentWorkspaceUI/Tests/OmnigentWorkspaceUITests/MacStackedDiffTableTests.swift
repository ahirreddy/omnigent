#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentWorkspaceUI

  @MainActor
  struct MacStackedDiffTableTests {
    @Test func horizontalRangeIncludesUnvisitedFilesAndShrinksAfterCollapse() async throws {
      let first = SampleDiffs.diff(
        path: "First.swift",
        hunks: [
          .init(old: 1, new: 1, lines: (1...350).map { .context("First line \($0)") })
        ])
      let last = SampleDiffs.diff(
        path: "Last.swift",
        hunks: [
          .init(old: 1, new: 1, lines: [.added(String(repeating: "wide 🌲 ", count: 180))])
        ])
      var content = StackedDiffContent(files: [.init(diff: first), .init(diff: last)])
      let root = StackedDiffList(content: content).makeView()
      let shown = OffscreenWindow(root, width: 430, height: 220)
      defer { shown.close() }
      let table = try #require(shown.allViews.compactMap { $0 as? NSTableView }.first)
      let measured = await shown.waitUntil(timeout: .seconds(3)) { table.bounds.width > 4_000 }
      #expect(measured)
      #expect(table.rows(in: table.visibleRect).location == 0)
      content.collapsed.insert(last.path)
      StackedDiffList(content: content).update(root)
      let narrowed = await shown.waitUntil(timeout: .seconds(3)) { table.bounds.width < 500 }
      #expect(narrowed)
      #expect(table.rows(in: table.visibleRect).location == 0)
    }

    @Test func contextButtonsKeepKeyboardFocusAndUseRefreshedActions() async throws {
      let path = "Review.swift"
      let hunks = [4, 21].map { index in
        SampleDiffs.Hunk(old: UInt64(index), new: UInt64(index), lines: [.added("Edited \(index)")])
      }
      let file = SampleDiffs.diff(path: path, hunks: hunks)
      var content = StackedDiffContent(files: [.init(diff: file)])
      content.context[path] = DiffContextState(lines: (1...50).map { "Line \($0)" })
      var actions = StackedDiffActions()
      var called: [DiffExpansion] = []
      actions.expand = { _, _, _ in Issue.record("A refreshed gap kept an old action") }
      let root = StackedDiffList(content: content, actions: actions).makeView()
      let window = OffscreenWindow(root, width: 360, height: 420)
      defer { window.close() }
      await window.settleTasks()
      let button = try #require(
        window.allViews.compactMap { $0 as? MacDiffExpansionButton }.first {
          $0.gap?.index == 1 && $0.direction == .below && !$0.isHidden
        })
      #expect(button.accessibilityLabel() == "Show lines below")
      #expect(button.accessibilityRole() == .button)
      #expect(button.toolTip == "Show 10 more lines below")
      #expect(window.window.makeFirstResponder(button))
      actions.expand = { clicked, gap, direction in
        #expect(clicked == path && gap.index == 1)
        called.append(direction)
      }
      content.annotations.selection = DiffLineSelection(
        path: path, side: .new, start: 4, end: 4, hunk: 0)
      StackedDiffList(content: content, actions: actions).update(root)
      await window.settleTasks()
      #expect(window.window.firstResponder === button)
      try window.press(keyCode: 49, characters: " ")
      #expect(called == [.below])
      #expect(button.accessibilityPerformPress())
      try window.click(button)
      #expect(called == [.below, .below, .below])
      content.context[path]?.isLoading = true
      StackedDiffList(content: content, actions: actions).update(root)
      await window.settleTasks()
      #expect(button.isHidden && !button.accessibilityPerformPress())
      #expect(window.allViews.contains { $0 is NSProgressIndicator && !$0.isHidden })
    }

    @Test func contextLabelsRemainSelectableAcrossARefreshAndNarrowResize() async throws {
      let path = "Source.swift"
      let diff = SampleDiffs.diff(
        path: path, hunks: [.init(old: 4, new: 4, lines: [.added("Code")])])
      var content = StackedDiffContent(files: [.init(diff: diff)])
      var actions = StackedDiffActions()
      actions.expand = { _, _, _ in }
      let root = StackedDiffList(content: content, actions: actions).makeView()
      let window = OffscreenWindow(root, width: 540, height: 200)
      defer { window.close() }
      await window.settleTasks()
      let label = try #require(
        window.allViews.compactMap { $0 as? NSTextField }.first {
          $0.isSelectable && $0.stringValue.contains("3 unchanged lines")
        })
      label.selectText(nil)
      let editor = try #require(label.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 0, length: 2))
      content.context[path] = DiffContextState()
      content.context[path]?.failure = "Could not read the file"
      window.window.setContentSize(NSSize(width: 280, height: 200))
      StackedDiffList(content: content, actions: actions).update(root)
      await window.settleTasks()
      #expect(
        label.currentEditor() === editor
          && editor.selectedRange() == NSRange(location: 0, length: 2))
      #expect(
        window.allViews.compactMap { $0 as? NSTextField }.contains {
          $0.stringValue == "Could not read the file" && !$0.isHidden && $0.frame.width > 0
        })
    }

    @Test func editingAnInlineCommentSurvivesAHeaderUpdate() async throws {
      let path = "Source.swift"
      let file = SampleDiffs.diff(
        path: path, hunks: [.init(old: 1, new: 1, lines: [.added("Source")])])
      let anchor = DiffLineAnchor(path: path, side: .new, line: 1)
      var content = StackedDiffContent(files: [.init(diff: file)])
      content.annotations.lines[anchor] = { previous in
        if let previous { return previous }
        let field = NSTextField(string: "Draft")
        field.placeholderString = "Review draft"
        return field
      }
      let root = StackedDiffList(content: content).makeView()
      let window = OffscreenWindow(root, width: 600, height: 270)
      defer { window.close() }
      let field = try #require(
        window.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      #expect(window.window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 1, length: 3))
      content.annotations.headers[path] = { _ in WorkspaceLabel("Viewed") }
      StackedDiffList(content: content).update(root)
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
      let root = StackedDiffList(content: content, actions: actions).makeView()
      let window = OffscreenWindow(root, width: 600, height: 270)
      defer { window.close() }
      let table = try #require(window.allViews.compactMap { $0 as? NSTableView }.first)
      #expect(table.numberOfRows == 40 * 22)
      let target = files[30].path
      content.scroll = .init(token: 3, target: .file(target))
      content.annotations.select = { selected = $0 }
      StackedDiffList(content: content, actions: actions).update(root)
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
      StackedDiffList(content: content, actions: actions).update(root)
      await window.settleTasks()
      let second = try #require(faces.first { $0.code.stringValue == "File 30 line 2" })
      try window.click(
        second.convert(CGPoint(x: 8, y: second.bounds.midY), to: window.host), modifiers: .shift)
      #expect(selected == .init(path: target, side: .new, start: 1, end: 2, hunk: 0))
      content.collapsed.insert(target)
      StackedDiffList(content: content, actions: actions).update(root)
      await window.settleTasks()
      #expect(table.numberOfRows == 40 * 22 - 21)
    }
  }
#endif
