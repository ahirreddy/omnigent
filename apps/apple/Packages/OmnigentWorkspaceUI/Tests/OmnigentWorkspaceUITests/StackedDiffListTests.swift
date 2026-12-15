#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

  /// The stacked diff the Changes tab draws: side by side, gaps of unchanged lines that
  /// expand, controls beside headers, and the files a patch has no text for.
  @Suite("Stacked diff list", .serialized)
  @MainActor
  struct StackedDiffListTests {
    private let twoHunks = SampleDiffs.diff(
      path: "src/a.txt",
      hunks: [
        SampleDiffs.Hunk(
          old: 2, new: 2,
          lines: [.context("two"), .removed("three"), .added("THREE"), .context("four")]),
        SampleDiffs.Hunk(
          old: 20, new: 20,
          lines: [.context("twenty"), .removed("old 21"), .added("new 21"), .context("22")]),
      ])

    private func screen(_ content: StackedDiffContent, actions: StackedDiffActions = .init())
      -> OffscreenWindow<NSView>
    {
      OffscreenWindow(
        StackedDiffList(content: content, actions: actions).makeView(), width: 900, height: 600)
    }

    private func displayedLines(in shown: OffscreenWindow<NSView>) -> [String] {
      shown.allViews.compactMap { ($0 as? MacPatchLineView)?.code.stringValue }
    }

    @Test("Side by side, a changed line pairs its old and new text on one row")
    func sideBySide() throws {
      var content = StackedDiffContent(files: [StackedDiffFile(diff: twoHunks)])
      content.layout = .split
      let shown = screen(content)
      defer { shown.close() }
      for text in ["three", "THREE", "old 21", "new 21"] {
        #expect(displayedLines(in: shown).contains(text), "\(text)")
      }
    }

    @Test("Native patch lines retain full selectable text, Unicode matches and review gutters")
    func nativePatchLines() throws {
      let path = "Sources/Worker.swift"
      let text = "return 😀newValue"
      let long = String(repeating: "value ", count: 60)
      let diff = SampleDiffs.diff(
        path: path,
        hunks: [
          .init(
            old: 1, new: 1,
            lines: [.removed("return previous"), .added(text + "\r"), .context(long)])
        ])
      let target = DiffFindTarget(path: path, kind: .line, side: .new, line: 1, text: text)
      let found = NSRange(try #require(text.range(of: "new")), in: text)
      var content = StackedDiffContent(files: [.init(diff: diff)])
      content.highlight = DiffFindMatch(
        target: target, range: found.location..<(found.location + found.length))
      var chosen: [DiffLineSelection] = []
      content.annotations.select = { chosen.append($0) }
      let root = StackedDiffList(content: content).makeView()
      let shown = OffscreenWindow(root, width: 430, height: 250)
      defer { shown.close() }
      func face(_ value: String) throws -> MacPatchLineView {
        try #require(
          shown.allViews.compactMap { $0 as? MacPatchLineView }.first {
            $0.code.stringValue == value
          })
      }
      let added = try face(text)
      try checkHorizontalScroll(face(long), in: shown)
      #expect(added.bounds.width >= shown.host.bounds.width - 1)
      #expect(added.code.isSelectable && added.code.frame.minX == 52)
      #expect(isHighlighted(added, at: found.location))
      #expect(!isHighlighted(added, at: 0))
      try shown.click(added.convert(CGPoint(x: 8, y: added.bounds.midY), to: shown.host))
      #expect(chosen == [.init(path: path, side: .new, start: 1, end: 1, hunk: 0)])

      added.code.selectText(nil)
      let editor = try #require(added.code.currentEditor() as? NSTextView)
      editor.setSelectedRange(found)
      #expect(editor.selectedRange() == found)
      let selected = try #require(Range(editor.selectedRange(), in: editor.string))
      #expect(editor.string[selected] == "new")

      content.layout = .split
      content.highlight = nil
      StackedDiffList(content: content).update(root)
      shown.settle()
      let right = try face(text)
      #expect(right.code.frame.width < shown.host.bounds.width / 2)
      #expect(isHighlighted(right, at: found.location))
      try shown.click(right.convert(CGPoint(x: 8, y: right.bounds.midY), to: shown.host))
      #expect(chosen.count == 2 && chosen.last?.side == .new)
    }

    private func isHighlighted(_ face: MacPatchLineView, at offset: Int) -> Bool {
      // The range out-parameter is unused.
      unsafe face.code.attributedStringValue.attribute(
        .backgroundColor, at: offset, effectiveRange: nil) != nil
    }

    private func checkHorizontalScroll(
      _ line: MacPatchLineView, in screen: OffscreenWindow<NSView>
    ) throws {
      #expect(line.naturalWidth > screen.host.bounds.width)
      let scroll = try #require(line.enclosingScrollView)
      scroll.contentView.scroll(to: CGPoint(x: 800, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.host.layoutSubtreeIfNeeded()
      #expect(scroll.contentView.bounds.minX >= 800)
      #expect(line.code.bounds.width > 800)
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.host.layoutSubtreeIfNeeded()
    }

    @Test("A gap says how many lines it hides, and expanding shows them")
    func gaps() throws {
      var actions = StackedDiffActions()
      actions.expand = { _, _, _ in }
      let file = StackedDiffFile(diff: twoHunks)
      let shown = screen(StackedDiffContent(files: [file]), actions: actions)
      defer { shown.close() }
      #expect(try shown.shows("15 unchanged lines"))
      #expect(try shown.shows("1 unchanged line"))
      #expect(try shown.shows("Unchanged lines below"), "the last gap waits for the file's text")

      var expanded = StackedDiffContent(files: [file])
      let lines = (1...25).map { "line \($0)" }
      let gap = try #require(DiffContext.gaps(twoHunks, lineCount: 25).first { $0.index == 1 })
      expanded.context["src/a.txt"] = DiffContextState(lines: lines).expanding(gap, .below)
      let more = screen(expanded, actions: actions)
      defer { more.close() }
      #expect(displayedLines(in: more).contains("line 5"))
      #expect(try more.shows("5 unchanged lines"))
      #expect(try !more.shows("15 unchanged lines"))
      #expect(try more.shows("3 unchanged lines"), "the last gap's length is known")
      #expect(try !more.shows("line 16"))
    }

    @Test("Without an expander, hunks keep their headers; a file without text says so")
    func plainHeadersAndNotices() throws {
      var content = StackedDiffContent(files: [
        StackedDiffFile(diff: twoHunks),
        StackedDiffFile(path: "logo.png", kind: .added, added: nil, removed: nil),
      ])
      content.annotations.headers["logo.png"] = { _ in WorkspaceLabel("Viewed mark") }
      content.footer = { _ in WorkspaceLabel("Earlier conversations") }
      let shown = screen(content)
      defer { shown.close() }
      #expect(try shown.shows("@@ -20,3 +20,3 @@"))
      #expect(try !shown.shows("unchanged lines"))
      #expect(try shown.shows("No text diff available for this file."))
      #expect(try shown.shows("Viewed mark"))
      #expect(try shown.shows("Earlier conversations"))
    }
  }
#endif
