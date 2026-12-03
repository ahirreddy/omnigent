#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite struct MobileMarkdownTableTests {
    @Observable fileprivate final class Report {
      var table = MarkdownTable(
        header: (0..<8).map { AttributedString("Column \($0)") },
        rows: [
          (0..<8).map { AttributedString("Field \($0) " + String(repeating: "detail ", count: 4)) }
        ],
        alignments: [.leading, .center, .trailing])
    }

    private struct Screen: View {
      let report: Report
      var body: some View { MarkdownTableBlock(table: report.table).readingProseStyle() }
    }

    @Test func richAndCompactTablesKeepTheirRenderer() {
      var environment = EnvironmentValues()
      environment.lineHeight = .exact(points: environment.typeRamp.bodyLineHeight)
      func supported(_ table: MarkdownTable) -> Bool {
        MobileMarkdownTable(table, environment: environment) != nil
      }
      var table = Report().table
      #expect(supported(table))
      var large = table
      large.rows = Array(repeating: table.rows[0], count: 25)
      #expect(!supported(large))
      var link = AttributedString("Reference")
      link.link = URL(string: "https://example.test/report")
      table.rows[0][0] = link
      #expect(!supported(table))
      var citation = AttributedString("Sources/report.swift")
      citation[WorkspacePathAttribute.self] = "Sources/report.swift"
      table.rows[0][0] = citation
      #expect(!supported(table))
      table.rows[0][0] = AttributedString(String(repeating: "indivisible", count: 20))
      #expect(!supported(table))
      var emphasis = AttributedString("Detail")
      emphasis.inlinePresentationIntent = .stronglyEmphasized
      table.rows[0][0] = emphasis
      #expect(!supported(table))
      let compact = MarkdownTable(header: ["Name"], rows: [["Field"]], alignments: [.leading])
      #expect(!supported(compact))
    }

    @Test func wideTableRetainsSelectionOffsetAndToolbar() async throws {
      let report = Report()
      let window = try InProcessWindow(Screen(report: report), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let scroll = try #require(window.views(MobileMarkdownTable.Scroll.self).first)
      let originalWidth = scroll.bounds.width
      let cells = scroll.subviews.compactMap { $0 as? UILabel }
      #expect(cells.count == 16)
      #expect(window.views(UITextView.self).allSatisfy { !$0.isDescendant(of: scroll) })
      #expect(cells.allSatisfy { $0.isAccessibilityElement && $0.accessibilityLabel != nil })
      #expect(cells.contains { $0.accessibilityTraits.contains(.header) })
      let first = try #require(cells.first { $0.accessibilityLabel?.hasPrefix("Field 0 ") == true })
      #expect(first.accessibilityActivate())
      let field = try #require(
        window.views(MessageTextSelectionView.self).first { $0.isDescendant(of: scroll) })
      #expect(field.isFirstResponder && field.isSelectable && !field.isEditable)
      let withinWord = try #require(field.position(from: field.beginningOfDocument, offset: 2))
      let caret = field.caretRect(for: withinWord)
      #expect(field.selectWord(at: CGPoint(x: caret.midX, y: caret.midY)))
      #expect(field.copiedText == "Field")
      let toolbar = try #require(window.views(MessageTextTableControls.self).first?.buttons[.copy])
      let toolbarFrame = toolbar.convert(toolbar.bounds, to: window.window)
      scroll.setContentOffset(CGPoint(x: 100, y: 0), animated: false)
      await window.settle()
      #expect(toolbar.convert(toolbar.bounds, to: window.window) == toolbarFrame)
      report.table.rows[0][7] = "Revised last cell"
      report.table.rows.append(report.table.rows[0])
      await window.settle()
      #expect(
        abs(scroll.contentOffset.x - 100) <= 1, "Offset after appending: \(scroll.contentOffset.x)")
      window.window.frame.size.width = 670
      window.controller.view.frame = window.window.bounds
      await window.settle()
      #expect(window.views(MobileMarkdownTable.Scroll.self).first === scroll)
      #expect(scroll.bounds.width > originalWidth + 200)
      #expect(
        abs(scroll.contentOffset.x - 100) <= 1, "Offset after resizing: \(scroll.contentOffset.x)")

      #expect(field.isFirstResponder && field.selectedRange == NSRange(location: 0, length: 5))
      if Bundle.main.bundleURL.pathExtension == "app" {
        let old = UIPasteboard.general.items
        defer { UIPasteboard.general.items = old }
        field.copy(nil)
        #expect(UIPasteboard.general.string == "Field")
      }
      scroll.setContentOffset(
        CGPoint(x: scroll.contentSize.width - scroll.bounds.width, y: 0), animated: false)
      await window.settle()
      try verifyKeyboardSelection(in: scroll, window: window)
    }

    private func verifyKeyboardSelection(in scroll: UIScrollView, window: InProcessWindow)
      throws
    {
      let last = try #require(
        scroll.subviews.first { $0.accessibilityLabel == "Revised last cell" })
      #expect(last.becomeFirstResponder())
      let command = try #require(last.keyCommands?.first { $0.input == "\r" })
      let action = try #require(command.action)
      #expect(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
      let open = window.views(UITextView.self).filter { $0.isDescendant(of: scroll) }
      #expect(open.count == 1)
      let revised = try #require(open.first)
      #expect(
        revised.isFirstResponder && revised.isSelectable && revised.text == "Revised last cell")
      #expect(revised.selectedRange == NSRange(location: 0, length: 17))
      revised.selectedRange = NSRange(location: 0, length: 7)
      let selectAll = try #require(
        last.keyCommands?.first { $0.input == "a" && $0.modifierFlags == .command })
      let chooseAll = try #require(selectAll.action)
      #expect(UIApplication.shared.sendAction(chooseAll, to: nil, from: selectAll, for: nil))
      #expect(revised.selectedRange == NSRange(location: 0, length: 17))
      #expect(revised.resignFirstResponder())
      #expect(last.isAccessibilityElement && last.accessibilityLabel == "Revised last cell")
    }
  }
#endif
