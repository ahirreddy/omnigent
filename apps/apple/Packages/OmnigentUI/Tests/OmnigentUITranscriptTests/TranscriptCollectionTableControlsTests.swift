#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionTextInputTests {
    private func inlineTable(_ transform: (inout EnvironmentValues) -> Void = { _ in }) throws
      -> (MessageTextTableControls, InProcessWindow)
    {
      let (row, window) = try shownTextRow(
        TranscriptFixture.answer("grid", "| A | B |\n| --- | --- |\n| 1 | 2 |"),
        style: textRowStyle(transform))
      let run = try #require(row.runView)
      let controls = try #require(run.chromeViews.values.first as? MessageTextTableControls)
      #expect(run.accessibilityElements?.contains { ($0 as? UIView) === controls } == true)
      #expect(!run.acceptsTextGesture(on: controls.buttons[.expand]))
      #expect(run.acceptsTextGesture(on: run))
      return (controls, window)
    }

    @Test("An expanded table keeps its two export controls and updates the copied content")
    func expandedExportControls() throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let copy = try #require(controls.buttons[.copy])
      let expand = try #require(controls.buttons[.expand])
      var expanded = false
      controls.onExpand = { expanded = true }
      expand.sendActions(for: .primaryActionTriggered)
      #expect(expanded)
      controls.showsExpand = false
      let exposed = try #require(controls.accessibilityElements as? [UIButton])
      #expect(
        exposed.map(\.accessibilityIdentifier) == [
          "markdown.table.copy", "markdown.table.download",
        ])
      #expect(expand.isHidden)
      controls.table = MarkdownTable(
        header: [AttributedString("Updated")], rows: [], alignments: [.leading])
      let actions = try #require(copy.menu?.children as? [UIAction])
      let tsv = try #require(actions.first { $0.title == "Copy as TSV" })
      copy.sendAction(tsv)
      #expect(UIPasteboard.general.string == "Updated\n")
      controls.showsExpand = true
      #expect(!expand.isHidden)
      #expect(controls.buttons[.copy] === copy)
    }

    @Test(
      "Narrow inline tables keep three full touch targets in reading order",
      arguments: [false, true])
    func tableTargets(rtl: Bool) throws {
      let (controls, window) = try inlineTable {
        $0.layoutDirection = rtl ? .rightToLeft : .leftToRight
      }
      defer { window.close() }
      let buttons = try #require(controls.accessibilityElements as? [UIButton])
      #expect(
        buttons.map(\.accessibilityLabel) == ["Copy table", "Download table", "Expand table"])
      #expect(
        buttons.map(\.accessibilityIdentifier) == MarkdownTableControl.allCases.map(\.identifier))
      #expect(controls.bounds.width >= 140)
      for button in buttons {
        #expect(button.bounds.size == CGSize(width: 44, height: 44))
        #expect(controls.bounds.contains(button.frame))
        #expect(
          controls.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil)
            === button)
      }
      #expect((buttons[0].frame.minX > buttons[2].frame.minX) == rtl)
      #expect(buttons[0].showsMenuAsPrimaryAction && buttons[1].showsMenuAsPrimaryAction)
      #expect(
        buttons[0].menu?.children.map(\.title) == [
          "Copy as Markdown", "Copy as CSV", "Copy as TSV",
        ])
      #expect(buttons[1].menu?.children.map(\.title) == ["Download CSV", "Download Markdown"])
    }

    @Test("A toolbar narrower than its targets scrolls and returns to normal after resizing")
    func narrowTableTargets() throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let expand = try #require(controls.buttons[.expand])
      controls.frame.size.width = 96
      controls.layoutIfNeeded()
      let scroll = try #require(expand.superview as? UIScrollView)
      #expect(scroll.contentSize.width >= 140)
      scroll.contentOffset.x = scroll.contentSize.width - scroll.bounds.width
      let point = expand.convert(CGPoint(x: 22, y: 22), to: controls)
      #expect(controls.bounds.contains(point))
      #expect(controls.hitTest(point, with: nil) === expand)
      controls.frame.size.width = 300
      controls.layoutIfNeeded()
      #expect(expand.superview === controls)
    }

    @Test("Every native Copy menu item copies its format; the symbols follow Dynamic Type")
    func tableCopyFormats() throws {
      let (normal, window) = try inlineTable()
      defer { window.close() }
      let copy = try #require(normal.buttons[.copy])
      let actions = try #require(copy.menu?.children as? [UIAction])
      let content = ["| A | B |\n| --- | --- |\n| 1 | 2 |\n", "A,B\n1,2\n", "A\tB\n1\t2\n"]
      #expect(actions.count == content.count)
      for (action, expected) in zip(actions, content) {
        copy.sendAction(action)
        #expect(UIPasteboard.general.string == expected)
      }
      let (larger, second) = try inlineTable { $0.dynamicTypeSize = .accessibility1 }
      defer { second.close() }
      let smallIcon = try #require(copy.currentImage)
      let largeIcon = try #require(larger.buttons[.copy]?.currentImage)
      #expect(largeIcon.size.height > smallIcon.size.height)
    }

    @Test(
      "Both Download items offer the expected file in Files and release it afterwards",
      arguments: [false, true])
    func tableDownload(markdown: Bool) async throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let button = try #require(controls.buttons[.download])
      let items = try #require(button.menu?.children as? [UIAction])
      button.sendAction(try #require(markdown ? items.last : items.first))
      await window.settle()
      let picker = try #require(
        window.controller.presentedViewController as? UIDocumentPickerViewController)
      let url = try #require((picker.delegate as? MessageTextExportFile)?.url)
      #expect(url.lastPathComponent == (markdown ? "table.md" : "table.csv"))
      let bytes = try String(contentsOf: url, encoding: .utf8)
      #expect(bytes == (markdown ? "| A | B |\n| --- | --- |\n| 1 | 2 |\n" : "A,B\n1,2\n"))
      if markdown {
        picker.delegate?.documentPickerWasCancelled?(picker)
      } else {
        picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [])
      }
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Expand opens the existing full-screen table and Done returns to the same toolbar")
    func expandNativeTable() async throws {
      let (controls, window) = try inlineTable()
      defer { window.close() }
      let expand = try #require(controls.buttons[.expand])
      #expect(window.controller.presentedViewController == nil)
      expand.sendActions(for: .primaryActionTriggered)
      await window.settle(.milliseconds(400))
      let presented = try #require(window.controller.presentedViewController)
      #expect(presented.modalPresentationStyle == .fullScreen)
      try await window.activate("markdown.table.done")
      await window.settle(.milliseconds(400))
      #expect(window.controller.presentedViewController == nil)
      #expect(controls.buttons[.expand] === expand)
    }
  }
#endif
