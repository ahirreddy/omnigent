#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite(.serialized) struct MobileMarkdownTableTests {
    @Observable fileprivate final class Report {
      var table = MarkdownTable(
        header: (0..<8).map { AttributedString("Column \($0)") },
        rows: [
          (0..<8).map { AttributedString("Field \($0) " + String(repeating: "detail ", count: 4)) }
        ],
        alignments: [.leading, .center, .trailing])
    }

    private final class Screen: NativeSlot {
      private let observation = NativeObservation()
      init(report: Report, context: NativeViewContext = .init()) {
        super.init(frame: .zero)
        observation.start {
          report.table
        } deliver: { [weak self] table in
          guard let self else { return }
          content = MarkdownTableBlock(table: table).makeView(in: context, reusing: content)
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
    }

    @Test func richAndCompactTablesKeepTheirRenderer() {
      let environment = NativeViewContext()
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
      #expect(supported(table))
      table.rows[0][0] = AttributedString("See ") + link
      #expect(!supported(table))
      link.link = URL(string: "file:///example")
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

    @Test func wholeCellLinksOpenAndStaySelectable() async throws {
      let report = Report()
      let first = try #require(URL(string: "https://example.test/first"))
      let second = try #require(URL(string: "https://example.test/second"))
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: first)
      var visits: [URL] = []
      let context = NativeViewContext().setting(\.openURL, { visits.append($0) })
      let window = try InProcessWindow(
        view: Screen(report: report, context: context), width: 390, height: 520)
      defer { window.close() }
      await window.settle()
      let grid = try #require(window.views(MobileMarkdownTable.Scroll.self).first)
      let link = try #require(
        grid.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Read report" })
      #expect(link.accessibilityTraits.contains(.link))
      #expect(
        unsafe link.attributedText?.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int
          == NSUnderlineStyle.single.rawValue)
      grid.scrollRectToVisible(link.frame, animated: false)
      await window.settle()
      let center = CGPoint(x: link.frame.midX, y: link.frame.midY)
      #expect(grid.openLink(at: center))
      #expect(!grid.openLink(at: CGPoint(x: link.frame.minX + 2, y: center.y)))
      #expect(link.accessibilityActivate())
      report.table.rows[0][1] = MarkdownAutolink.link("Read report", to: second)
      await window.settle()
      #expect(link.becomeFirstResponder())
      let key = try #require(link.keyCommands?.first { $0.input == "\r" })
      let action = try #require(key.action)
      #expect(UIApplication.shared.sendAction(action, to: nil, from: key, for: nil))
      #expect(visits == [first, first, second])
      let select = try #require(link.accessibilityCustomActions?.first { $0.name == "Select Text" })
      #expect(select.actionHandler?(select) == true)
      let field = try #require(window.views(MessageTextSelectionView.self).first)
      #expect(field.isFirstResponder && field.copiedText == "Read report")
      report.table.rows[0][1] = "Read report"
      await window.settle()
      #expect(field.copiedText == "Read report")
      #expect(
        unsafe field.attributedText.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
      #expect(field.resignFirstResponder())
      #expect(!link.accessibilityTraits.contains(.link))
      #expect(!grid.openLink(at: center))
      #expect(visits.count == 3)
    }

    @Test func richTableKeepsTheSelectedCellWhenRowsChange() async throws {
      let report = Report()
      var label = AttributedString("First row")
      label.inlinePresentationIntent = .stronglyEmphasized
      report.table.rows[0][0] = label
      let window = try InProcessWindow(view: Screen(report: report), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let grid = try #require(window.views(MobileRichTable.self).first)
      #expect(window.views(UITextView.self).isEmpty)
      let cell = try #require(
        window.views(MobileMarkdownTable.Cell.self).first {
          $0.text == "First row"
        })
      #expect(cell.accessibilityActivate())
      let field = try #require(window.views(UITextView.self).first { $0.text == "First row" })
      #expect(field.isFirstResponder)
      #expect(field.attributedText == cell.attributedText)
      let selected = NSRange(location: 0, length: 5)
      field.selectedRange = selected
      grid.setContentOffset(CGPoint(x: 64, y: 0), animated: false)
      report.table.rows.append(["New row"])
      await window.settle()
      #expect(window.views(MobileRichTable.self).first === grid)
      #expect(window.views(UITextView.self).contains { $0 === field })
      #expect(field.selectedRange == selected)
      #expect(abs(grid.contentOffset.x - 64) < 1)
      #expect(window.views(UILabel.self).contains { $0.text == "New row" })
      report.table.rows.removeLast()
      await window.settle()
      #expect(!window.views(UILabel.self).contains { $0.text == "New row" })
    }
  }

  extension MobileMarkdownTableTests {
    @Test func richCellsOnlyMountEditorsForEmbeddedLinksOrSelection() async throws {
      let report = Report()
      let first = try #require(URL(string: "https://example.test/one"))
      let second = try #require(URL(string: "https://example.test/two"))
      let links =
        MarkdownAutolink.link("One", to: first) + " and "
        + MarkdownAutolink.link("Two", to: second)
      report.table = MarkdownTable(
        header: ["Title", "References"], rows: [["Short", links]], alignments: [.leading])
      let window = try InProcessWindow(view: Screen(report: report), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let fields = window.views(UITextView.self)
      #expect(fields.count == 1)
      let field = try #require(fields.first)
      #expect(MessageTextDocument.links(in: field.attributedText).map(\.url) == [first, second])
      report.table.rows[0] = [links, "Text"]
      await window.settle()
      let next = try #require(window.views(UITextView.self).first)
      #expect(next !== field)
      #expect(next.frame.minX < field.frame.minX)
      #expect(window.views(MobileMarkdownTable.Cell.self).contains { $0.text == "Text" })
    }

    @Test func richTableRoutesSingleLineLinksAndKeepsMixedLinksSelectable() async throws {
      let report = Report()
      let url = try #require(URL(string: "https://example.test/report"))
      let link = MarkdownAutolink.link("Read", to: url)
      report.table = MarkdownTable(
        header: ["Report", "Details"], rows: [[link, link + " more"]], alignments: [.center])
      var visits: [URL] = []
      let context = NativeViewContext().setting(\.openURL, { visits.append($0) })
      let window = try InProcessWindow(
        view: Screen(report: report, context: context), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let grid = try #require(window.views(MobileRichTable.self).first)
      #expect(window.views(UITextView.self).map(\.text) == ["Read more"])
      let cell = try #require(
        window.views(MobileMarkdownTable.Cell.self).first { $0.text == "Read" })
      #expect(cell.accessibilityTraits.contains(.link))
      let bounds = cell.convert(cell.bounds, to: grid)
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      #expect(grid.openLink(at: center))
      #expect(!grid.openLink(at: CGPoint(x: bounds.minX + 1, y: bounds.midY)))
      #expect(cell.accessibilityActivate())
      let select = try #require(cell.accessibilityCustomActions?.first { $0.name == "Select Text" })
      #expect(select.actionHandler?(select) == true)
      let editor = try #require(window.views(MessageTextSelectionView.self).first)
      #expect(editor.copiedText == "Read")
      #expect(MessageTextDocument.links(in: editor.attributedText).isEmpty)
      #expect(editor.resignFirstResponder())
      report.table.rows[0][0] = "Read"
      await window.settle()
      #expect(!cell.accessibilityTraits.contains(.link))
      #expect(!grid.openLink(at: center))
      #expect(visits == [url, url])
    }

    @Test func wideTableRetainsSelectionOffsetAndToolbar() async throws {
      let report = Report()
      let window = try InProcessWindow(view: Screen(report: report), width: 390, height: 560)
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
