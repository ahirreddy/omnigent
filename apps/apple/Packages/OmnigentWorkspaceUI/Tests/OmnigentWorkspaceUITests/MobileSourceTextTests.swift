#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Mobile read-only source", .serialized)
  struct MobileSourceTextTests {
    @Test("Horizontal extent follows the rendered font for complex source and embedded line breaks")
    func width() {
      for font in [
        UIFont.monospacedSystemFont(ofSize: 12, weight: .regular), UIFont.systemFont(ofSize: 15),
      ] {
        let measure = PatchLineMeasure(font: font)
        for value in [
          "plain  ", "let\tvalue = 🧩", "e\u{301}全", "אبت", "first\u{2028}second", "two\rlines",
        ] {
          let drawn = value.size(withAttributes: [.font: font]).width
          #expect(abs(measure.width(of: value) - drawn) < 0.01)
        }
      }
    }

    @Test(
      "Distant source jumps and horizontal panning keep the document windowed on a phone and a tablet",
      arguments: [430, 940])
    func navigation(width: Int) async throws {
      let text = (1...500).map { index in
        index == 321 ? String(repeating: "long🧩", count: 80) : "let value = \(index)"
      }.joined(separator: "\r\n")
      var viewer = CodeTextView(
        preview: TextPreview(text: text, lineCount: 500, language: .swift), markedLine: nil)
      let host = UIHostingController(rootView: viewer)
      let screen = try InProcessWindow(controller: host, width: CGFloat(width), height: 320)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileSourceList.self).first)
      #expect(list.numberOfItems(inSection: 0) == 500)
      let firstRow = try #require(list.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
      let visible = list.visibleCells.filter { $0.frame.intersects(list.bounds) }
      let viewportRows = Int(ceil(list.bounds.height / firstRow.size.height))
      #expect(!visible.isEmpty && visible.count <= viewportRows + 2)
      // UIKit can prepare a physical screen of cells before the hosting window settles at its test size.
      let screenHeight = try #require(list.window?.windowScene?.screen.bounds.height)
      let preparedRows = Int(ceil(max(screenHeight, list.bounds.height) / firstRow.size.height))
      #expect(list.visibleCells.count <= preparedRows + 2)
      #expect(screen.views(UITextView.self).isEmpty)
      viewer = CodeTextView(preview: viewer.preview, markedLine: 321)
      host.rootView = viewer
      await screen.settle()
      let index = IndexPath(item: 320, section: 0)
      let attributes = try #require(list.layoutAttributesForItem(at: index))
      #expect(abs(list.bounds.midY - attributes.center.y) < 2)
      #expect(list.contentSize.width > 1600)
      list.setContentOffset(CGPoint(x: 500, y: list.bounds.minY), animated: false)
      await screen.settle()
      #expect(list.bounds.minX == 500)
      #expect(
        screen.views(UILabel.self).contains {
          $0.accessibilityIdentifier == "workspace.code.line.321"
        })
      let top = list.bounds.minY
      host.view.frame.size.width = CGFloat(width == 430 ? 940 : 430)
      await screen.settle()
      #expect(abs(list.bounds.minY - top) <= 1 / list.traitCollection.displayScale)
      viewer = CodeTextView(preview: TextPreview(text: "new file\n", lineCount: 1), markedLine: nil)
      host.rootView = viewer
      await screen.settle()
      #expect(list.numberOfItems(inSection: 0) == 1)
      #expect(list.contentOffset == .zero)
      #expect(list.contentSize.width == list.bounds.width)
    }

    @Test(
      "Gutter, comment links, native text selection and review actions refer to the current line")
    func selectionAndReview() async throws {
      let text = "before\r\nlet value = \"🧩\"\r\n"
      var shown: [String] = []
      var attached: [FileTextSpan] = []
      let review = FileReviewContext(
        comments: try comments(in: text), canComment: false, add: { _, _ in }, reveal: { _ in },
        attach: { attached.append($0) }, ask: nil)
      let viewer = CodeTextView(
        preview: .init(text: text, lineCount: 2, language: .swift), markedLine: 2,
        path: "Source.swift", review: review, showComment: { shown.append($0) })
      let screen = try InProcessWindow(viewer, width: 430, height: 320)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileSourceList.self).first)
      let cell = try #require(
        list.cellForItem(at: IndexPath(item: 1, section: 0)) as? MobileSourceCell)
      let marker = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "workspace.code.comment.2"
        })
      #expect(marker.accessibilityLabel == "2 comments on line 2")
      marker.sendActions(for: .primaryActionTriggered)
      let label = try #require(
        screen.views(UILabel.self).first { $0.accessibilityIdentifier == "workspace.code.line.2" })
      #expect(label.accessibilityActivate())
      let editor = try #require(cell.editor)
      let range = try #require(editor.text.range(of: "🧩"))
      editor.selectedRange = NSRange(range, in: editor.text)
      let selected = try #require(editor.selectedTextRange)
      #expect(editor.text(in: selected) == "🧩")
      let secondAction = try activateComments(in: editor, cell: cell)
      #expect(shown == ["one", "one", "two"])
      let menu = try #require(
        cell.textView(editor, editMenuForTextIn: editor.selectedRange, suggestedActions: []))
      #expect(menu.children.map(\.title) == ["Show Comment", "Attach to Agent", "Copy Line"])
      let messages = try #require(menu.children.first as? UIMenu)
      #expect(messages.children.map(\.title) == ["First comment", "Second comment"])
      let attach = try #require(menu.children[1] as? UIAction)
      UIButton(primaryAction: attach).sendActions(for: .primaryActionTriggered)
      let expected = try #require(FileTextSpan.line(2, in: text, path: "Source.swift"))
      #expect(attached == [expected])
      cell.endSelection()
      UIButton(primaryAction: secondAction).sendActions(for: .primaryActionTriggered)
      #expect(shown == ["one", "one", "two"])
    }

    private func comments(in text: String) throws -> [FileCommentLine] {
      let samples = [("one", "First comment", "🧩"), ("two", "Second comment", "value")]
      return try samples.map { id, body, quoted in
        let range = try #require(text.range(of: quoted))
        let span = try #require(FileTextSpan.selection(range, in: text, path: "Source.swift"))
        var item = FileCommentLine(id: id, line: 2, body: body)
        item.sourceRange = span.start..<span.end
        return item
      }
    }

    private func activateComments(in editor: UITextView, cell: MobileSourceCell) throws -> UIAction
    {
      let firstLink = try link(in: editor, at: editor.selectedRange)
      let secondRange = NSRange(try #require(editor.text.range(of: "value")), in: editor.text)
      let secondLink = try link(in: editor, at: secondRange)
      #expect(firstLink != secondLink)
      let firstAction = try #require(
        cell.linkAction(firstLink, range: editor.selectedRange, in: editor))
      let secondAction = try #require(cell.linkAction(secondLink, range: secondRange, in: editor))
      UIButton(primaryAction: firstAction).sendActions(for: .primaryActionTriggered)
      UIButton(primaryAction: secondAction).sendActions(for: .primaryActionTriggered)
      #expect(cell.linkAction(secondLink, range: editor.selectedRange, in: editor) == nil)
      #expect(cell.linkAction(firstLink, range: editor.selectedRange, in: UITextView()) == nil)
      return secondAction
    }

    private func link(in editor: UITextView, at range: NSRange) throws -> URL {
      try #require(
        unsafe editor.attributedText.attribute(.link, at: range.location, effectiveRange: nil)
          as? URL)
    }
  }
#endif
