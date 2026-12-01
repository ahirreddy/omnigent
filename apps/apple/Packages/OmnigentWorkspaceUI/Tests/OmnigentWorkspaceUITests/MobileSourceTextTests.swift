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
      #expect(list.visibleCells.count < 40)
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
      #expect(list.bounds.minY == top)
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
      let emoji = try #require(text.range(of: "🧩"))
      let anchor = try #require(FileTextSpan.selection(emoji, in: text, path: "Source.swift"))
      var first = FileCommentLine(id: "one", line: 2, body: "First comment")
      first.sourceRange = anchor.start..<anchor.end
      var second = first
      second.id = "two"
      second.body = "Second comment"
      var shown: [String] = []
      var attached: [FileTextSpan] = []
      let review = FileReviewContext(
        comments: [first, second], canComment: false, add: { _, _ in }, reveal: { _ in },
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
      // Read the attributed link without requesting its effective range.
      let url = try #require(
        unsafe editor.attributedText.attribute(
          .link, at: editor.selectedRange.location, effectiveRange: nil) as? URL)
      cell.openLink?(url)
      #expect(shown == ["one", "one"])
      let menu = try #require(
        cell.textView(editor, editMenuForTextIn: editor.selectedRange, suggestedActions: []))
      #expect(menu.children.map(\.title) == ["Show Comment", "Attach to Agent", "Copy Line"])
      let messages = try #require(menu.children.first as? UIMenu)
      #expect(messages.children.map(\.title) == ["First comment", "Second comment"])
      let attach = try #require(menu.children[1] as? UIAction)
      UIButton(primaryAction: attach).sendActions(for: .primaryActionTriggered)
      let expected = try #require(FileTextSpan.line(2, in: text, path: "Source.swift"))
      #expect(attached == [expected])
    }
  }
#endif
