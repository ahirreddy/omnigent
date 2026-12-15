#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentWorkspaceUI

  @Suite("Mobile stacked patch lines", .serialized)
  @MainActor
  struct MobileStackedDiffListTests {
    private let path = "Sources/Worker.swift"
    private let added = "let value = 😀newResult"
    private let removed = "let value = previous"
    private let long = String(repeating: "value ", count: 100)

    private func patch() -> StackedDiffContent {
      let diff = SampleDiffs.diff(
        path: path,
        hunks: [
          .init(old: 5, new: 5, lines: [.removed(removed), .added(added + "\r"), .context(long)])
        ])
      return StackedDiffContent(files: [.init(diff: diff)])
    }

    private func row(_ text: String, in screen: InProcessWindow) throws -> MobilePatchLineView {
      try #require(
        screen.views(MobilePatchLineView.self).first { row in
          row.accessibilityElements?.contains {
            ($0 as? UIAccessibilityElement)?.accessibilityLabel == text
          } == true
        })
    }

    private func select(_ text: String, in source: MobilePatchLineView) throws -> UITextView {
      let label = try #require(
        (source.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement })?.last)
      let rect = label.accessibilityFrameInContainerSpace
      let location = CGPoint(x: rect.minX + 5, y: rect.midY)
      let hit = try #require(source.hitTest(location, with: PatchTouchEvent()))
      let editor = try #require(source.editor)
      #expect(hit === editor || hit.isDescendant(of: editor))
      #expect(editor.isSelectable && !editor.isEditable)
      let range = try #require(editor.text.range(of: text))
      editor.selectedRange = NSRange(range, in: editor.text)
      let selected = try #require(editor.selectedTextRange)
      #expect(editor.text(in: selected) == text)
      return editor
    }

    private func review(_ row: MobilePatchLineView, line: Int) throws {
      let button = try #require(
        row.hitTest(CGPoint(x: 8, y: row.bounds.midY), with: nil) as? UIButton)
      #expect(button.accessibilityLabel == "Comment on line \(line)")
      button.sendActions(for: .primaryActionTriggered)
    }

    @Test("Phone diffs pan across long code, select Unicode source, and review the tapped line")
    func phone() async throws {
      var content = patch()
      let match = try #require(added.range(of: "new"))
      let offsets = NSRange(match, in: added)
      let target = DiffFindTarget(path: path, kind: .line, side: .new, line: 5, text: added)
      content.highlight = .init(
        target: target, range: offsets.location..<(offsets.location + offsets.length))
      var choices: [DiffLineSelection] = []
      content.annotations.select = { choices.append($0) }
      let screen = try InProcessWindow(
        view: StackedDiffList(content: content).makeView(), width: 390, height: 350)
      defer { screen.close() }
      await screen.settle()
      let line = try row(added, in: screen)
      let other = try row(long, in: screen)
      #expect(line.editor == nil && other.editor == nil)
      let scroll = try #require(
        screen.views(UIScrollView.self).first { $0.contentSize.width > 1000 })
      #expect(scroll.contentSize.width - scroll.bounds.width >= 800)
      scroll.setContentOffset(CGPoint(x: 800, y: 0), animated: false)
      await screen.settle()
      #expect(scroll.bounds.minX == 800)
      scroll.setContentOffset(.zero, animated: false)
      await screen.settle()
      try review(line, line: 5)
      #expect(choices == [.init(path: path, side: .new, start: 5, end: 5, hunk: 0)])
      let editor = try select("new", in: line)
      // No effective-range output is requested.
      #expect(
        unsafe editor.attributedText.attributes(at: offsets.location, effectiveRange: nil)[
          .backgroundColor] != nil)
      _ = try select("value", in: other)
      #expect(line.editor == nil)
    }

    @Test("Review controls update in place and a scroll request is acknowledged once")
    func revision() async throws {
      var content = patch()
      let next = "Sources/Helper.swift"
      let hunk = SampleDiffs.Hunk(
        old: 1, new: 1, lines: Array(repeating: .context("code"), count: 50))
      content.files.append(.init(diff: SampleDiffs.diff(path: next, hunks: [hunk])))
      var actions = StackedDiffActions()
      var expanded: [DiffExpansion] = []
      var visible: [String] = []
      var tokens: [Int] = []
      actions.expand = { _, _, direction in expanded.append(direction) }
      actions.topFileChanged = { visible.append($0) }
      actions.scrolled = { tokens.append($0) }
      content.annotations.files[path] = { $0 ?? UITextField() }
      let root = StackedDiffList(content: content, actions: actions).makeView()
      let screen = try InProcessWindow(view: root, width: 390, height: 350)
      defer { screen.close() }
      await screen.settle()
      #expect(visible.last == path)
      let field = try #require(screen.views(UITextField.self).first)
      field.text = "Draft"
      let button = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityLabel == "Show lines above"
        })
      button.sendActions(for: .primaryActionTriggered)
      #expect(expanded == [.above])
      content.annotations.headers[path] = { $0 ?? UILabel() }
      StackedDiffList(content: content, actions: actions).update(root)
      await screen.settle()
      #expect(screen.views(UITextField.self).first === field)
      #expect(field.text == "Draft")
      content.scroll = .init(token: 3, target: .file(next))
      for _ in 0..<2 {
        StackedDiffList(content: content, actions: actions).update(root)
        await screen.settle()
      }
      #expect(visible.last == next)
      #expect(tokens == [3])
    }

    @Test("iPad split cells keep their side, changed span, and separate review targets")
    func split() async throws {
      var content = patch()
      content.layout = .automatic
      var choices: [DiffLineSelection] = []
      content.annotations.select = { choices.append($0) }
      let screen = try InProcessWindow(
        view: StackedDiffList(content: content).makeView(), width: 960, height: 350,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let left = try row(removed, in: screen)
      let right = try row(added, in: screen)
      #expect(abs(left.frame.width - screen.window.bounds.width / 2) <= 1)
      #expect(abs(right.frame.width - screen.window.bounds.width / 2) <= 1)
      try review(left, line: 5)
      try review(right, line: 5)
      #expect(choices.map(\.side) == [.old, .new])
      let editor = try select("new", in: right)
      // No effective-range output is requested.
      #expect(
        unsafe editor.attributedText.attributes(
          at: editor.selectedRange.location, effectiveRange: nil)[.backgroundColor] != nil)
    }
  }
  private final class PatchTouchEvent: UIEvent {
    override var type: EventType { .touches }
  }
#endif
