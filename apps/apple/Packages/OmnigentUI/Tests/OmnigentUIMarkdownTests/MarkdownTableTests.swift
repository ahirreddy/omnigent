import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import Observation
  import OmnigentViewTesting
  import UIKit

  @testable import OmnigentUITestSupport
#endif

@Suite("Markdown table and code exports")
struct MarkdownTableExportTests {
  private let table = MarkdownTable(
    header: ["Name", "Note"],
    rows: [["a|b", "says \"hi\", twice"], ["tab\there", "two\nlines"], ["short"]],
    alignments: [.leading, .trailing])

  @Test("tables copy as Markdown with escaped pipes and their alignment")
  func markdown() {
    #expect(
      MarkdownTableText.markdown(table) == """
        | Name | Note |
        | --- | ---: |
        | a\\|b | says "hi", twice |
        | tab\there | two lines |
        | short |  |

        """)
  }

  @Test("CSV quotes cells with commas, quotes and line breaks; TSV flattens them")
  func delimited() {
    #expect(
      MarkdownTableText.csv(table) == """
        Name,Note
        a|b,"says ""hi"", twice"
        tab\there,"two
        lines"
        short,

        """)
    #expect(
      MarkdownTableText.tsv(table)
        == "Name\tNote\na|b\tsays \"hi\", twice\ntab here\ttwo lines\nshort\t\n")
  }

  @Test("code downloads take the language's extension")
  func extensions() {
    #expect(CodeFileExtension.for("Python") == "py")
    #expect(CodeFileExtension.for("c++") == "cpp")
    #expect(CodeFileExtension.for("swift title=a.swift") == "swift")
    #expect(CodeFileExtension.for(nil) == "txt")
  }
}

#if os(macOS)
  private func sampleMarkdownTable(rows: Int) -> String {
    let head = [
      "| Step | Owner | Status | Latency (ms) | Notes |", "| --- | :---: | --- | ---: | --- |",
    ]
    let body = (0..<rows).map { row in
      "| \(row + 1) | team-\(row % 4) | done | \(row * 37 % 900) | `item_\(row)` with **bold** |"
    }
    return (head + body).joined(separator: "\n")
  }

  @MainActor @Suite("Expanded Markdown tables", .serialized)
  struct MacExpandedTableTests {
    @Test("The table title stays above the scrolling rows and its link keeps the chat route")
    func pinnedHeader() throws {
      let url = try #require(URL(string: "https://example.org/guide"))
      var guide = AttributedString("Read the guide")
      guide.link = url
      let wide = AttributedString(String(repeating: "Context ", count: 12))
      let table = MarkdownTable(
        header: [wide, guide, "Result"],
        rows: (0..<30).map { [AttributedString("Row \($0)"), "Notes", "Ready"] },
        alignments: [.leading, .center, .trailing])
      let log = HostLog()
      let context = NativeViewContext().setting(\.openURL, { log.add($0.absoluteString) })
      let view = MarkdownTableBlock(table: table).makeView(in: context)
      let screen = OffscreenWindow(view, width: 480, height: 280)
      defer { screen.close() }
      let expand = try #require(button("expand", in: screen))
      try screen.click(expand)
      let panel = try #require(screen.activeWindow as? MacExpandedMarkdownTable)
      let scroll = try #require(screen.allViews.compactMap { $0 as? NSScrollView }.first)
      let fields = screen.allViews.compactMap { $0 as? NSTextField }
      let heading = try #require(fields.first { $0.stringValue == "Read the guide" })
      let row = try #require(fields.first { $0.stringValue == "Row 8" })
      let done = try #require(button("done", in: screen))
      let copy = try #require(button("copy", in: screen))
      let toolbar = copy.convert(copy.bounds, to: nil)
      let header = heading.convert(heading.bounds, to: nil)
      let previousRow = row.convert(row.bounds, to: nil)
      scroll.contentView.scroll(to: CGPoint(x: 400, y: 225))
      scroll.reflectScrolledClipView(scroll.contentView)
      screen.settle()
      #expect(scroll.contentView.bounds.minX > 50 && scroll.contentView.bounds.minY > 150)
      #expect(abs(heading.convert(heading.bounds, to: nil).minY - header.minY) < 1)
      #expect(abs(row.convert(row.bounds, to: nil).minY - previousRow.minY) > 150)
      #expect(copy.convert(copy.bounds, to: nil) == toolbar)
      try clickLink(url, in: heading, panel: panel, screen: screen)
      #expect(log.entries == [url.absoluteString])
      try screen.click(done)
      #expect(screen.activeWindow === screen.window)
      try screen.click(expand)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(screen.activeWindow === screen.window)
    }

    @Test("Copy and Download export the expanded table while it stays open")
    func expandedExports() async throws {
      SystemSideEffects.reset()
      let table = MarkdownTable(header: ["City"], rows: [["Portland, OR"]], alignments: [.leading])
      let screen = OffscreenWindow(MarkdownTableBlock(table: table).makeView(in: .init()))
      defer { screen.close() }
      let expand = try #require(button("expand", in: screen))
      try screen.click(expand)
      let panel = try #require(screen.activeWindow as? MacExpandedMarkdownTable)
      let root = try #require(panel.contentView)
      func menu(_ name: String) throws -> NSMenu {
        let control = try #require(button(name, in: screen))
        let rect = control.convert(control.bounds, to: root)
        return try screen.openMenu(CGPoint(x: rect.midX, y: rect.midY))
      }
      let expected = "City\n\"Portland, OR\"\n"
      try screen.choose("Copy as CSV", in: menu("copy"))
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == expected)
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: url) }
      SystemSideEffects.answer(panel: .OK, panelURL: url)
      try screen.choose("Download CSV", in: menu("download"))
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: url.path) })
      #expect(try String(contentsOf: url, encoding: .utf8) == expected)
      #expect(screen.activeWindow === panel)
    }

    @Test("Expanded tables preserve selectable file citations")
    func citationSelection() throws {
      var cite = AttributedString("Sources/Guide.swift")
      cite[WorkspacePathAttribute.self] = "Sources/Guide.swift"
      let table = MarkdownTable(header: ["File"], rows: [[cite]], alignments: [.leading])
      let screen = OffscreenWindow(MarkdownTableBlock(table: table).makeView(in: .init()))
      defer { screen.close() }
      let expand = try #require(button("expand", in: screen))
      try screen.click(expand)
      #expect(screen.activeWindow is MacExpandedMarkdownTable)
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Sources/Guide.swift"
        })
      #expect(field.isSelectable && !field.isEditable)
      try screen.press(keyCode: 53, characters: "\u{1b}")
    }

    private func clickLink(
      _ url: URL, in heading: NSTextField, panel: NSPanel, screen: OffscreenWindow<NSView>
    ) throws {
      let link = try #require(
        heading.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol }
          .first { $0.accessibilityURL() == url })
      let root = try #require(panel.contentView)
      let rect = root.convert(panel.convertFromScreen(link.accessibilityFrame()), from: nil)
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
    }

    private func button(_ name: String, in screen: OffscreenWindow<NSView>) -> NSButton? {
      screen.allViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == "markdown.table.\(name)"
      }
    }
  }

  @Suite("Linked Mac table cells")
  @MainActor
  struct MacMarkdownTableLinkTests {
    @Test("A reused scrolling table opens the new link before other fields mount")
    func scrollingLink() throws {
      let first = try #require(URL(string: "https://example.com/first"))
      let second = try #require(URL(string: "https://example.com/second"))
      let cells = MacMarkdownTable.Cells()
      var opened: [URL] = []
      cells.openURL = { opened.append($0) }
      func show(_ url: URL) {
        var caption = AttributedString("Read guide")
        caption.link = url
        let table = MarkdownTable(header: ["Reference"], rows: [[caption]], alignments: [.leading])
        cells.show(table, style: MessageTextFixture.style, deferFields: true)
      }
      show(first)
      let field = try #require(cells.subviews.first as? NSTextField)
      func link() throws -> any NSAccessibilityProtocol {
        try #require(field.cell?.accessibilityChildren()?.first as? any NSAccessibilityProtocol)
      }
      let original = try link()
      #expect(cells.canRecycle)
      show(second)
      let window = OffscreenWindow(cells, width: cells.frame.width, height: cells.frame.height)
      defer { window.close() }
      #expect(!original.accessibilityPerformPress())
      let rect = window.host.convert(
        window.window.convertFromScreen(try link().accessibilityFrame()), from: nil)
      try window.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(opened == [second] && cells.subviews.count == 1)
      cells.mountFields()
      #expect(!cells.canRecycle)
    }

    @Test("Edited cells keep the geometry and link destinations of a fresh table")
    func editedLayout() throws {
      let cells = MacMarkdownTable.Cells()
      var table = MarkdownTable(
        header: ["File", "Status"], rows: [["First", "Starting"]],
        alignments: [.leading, .trailing])
      var environment = NativeViewContext()
      let code = MessageCodeFont()
      cells.show(table, style: MessageTextStyle(environment: environment, code: code))
      let first = try #require(cells.subviews.first as? NSTextField)
      for (index, path) in ["initial", "updated", "wrapped", "short"].enumerated() {
        var label = AttributedString(
          index == 2 ? String(repeating: "long status ", count: 24) : "details")
        label.link = URL(string: "https://example.org/" + path)
        table.rows[0][1] = label
        if index == 2 {
          table.alignments[1] = .center
          table.rows.append(["Second", "Pending"])
        }
        if index == 3 {
          environment.colorScheme = .dark
          table.rows.removeLast()
        }
        let style = MessageTextStyle(environment: environment, code: code)
        let fresh = MacMarkdownTable.Cells()
        for grid in [cells, fresh] { grid.show(table, style: style) }
        for width: CGFloat in [280, 640, 310] {
          for grid in [cells, fresh] { grid.fit(minimumWidth: width) }
          #expect(cells.frame.size == fresh.frame.size && cells.headerHeight == fresh.headerHeight)
          let actual = cells.subviews.compactMap { $0 as? NSTextField }
          let expected = fresh.subviews.compactMap { $0 as? NSTextField }
          #expect(actual.count == expected.count && actual.first === first)
          for (left, right) in zip(actual, expected) {
            #expect(left.frame == right.frame && left.alignment == right.alignment)
            #expect(left.attributedStringValue == right.attributedStringValue)
          }
        }
      }
    }

    @Test("Linked cells keep distinct destinations, selection and the reading position")
    func linkedSelection() throws {
      let first = try #require(URL(string: "https://example.com/guide"))
      let second = try #require(URL(string: "http://example.org/notes"))
      var guide = AttributedString("guide")
      guide.link = first
      var notes = AttributedString("notes")
      notes.link = second
      let text = AttributedString("Read a ") + guide + AttributedString(" or the ") + notes + "."
      let table = MarkdownTable(
        header: ["Context", "Reference"],
        rows: [[AttributedString(String(repeating: "context ", count: 16)), text]],
        alignments: [.leading, .leading])
      let block = MarkdownTableBlock(table: table, measurement: MacMarkdownTable.Measurement())
      let linked = LinkedTextScreen({ block.makeView(in: $0) }, width: 280)
      let screen = linked.screen
      defer { screen.close() }
      let grid = try #require(screen.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let field = try #require(grid.cells.subviews.compactMap { $0 as? NSTextField }.last)
      field.scrollToVisible(field.bounds)
      screen.settle()
      let offset = grid.contentView.bounds.minX
      #expect(offset > 0)
      let links = try #require(
        field.cell?.accessibilityChildren()?.compactMap {
          $0 as? any NSAccessibilityProtocol
        })
      let guideLink = try #require(links.first { $0.accessibilityURL() == first })
      let notesLink = try #require(links.first { $0.accessibilityURL() == second })
      let rect = screen.host.convert(
        screen.window.convertFromScreen(guideLink.accessibilityFrame()), from: nil)
      try screen.dragSelection(
        from: CGPoint(x: rect.minX - 12, y: rect.midY),
        to: CGPoint(x: rect.maxX + 12, y: rect.midY))
      let editor = try #require(field.currentEditor() as? NSTextView)
      let range = try #require(Range(editor.selectedRange(), in: editor.string))
      #expect(editor.string[range].contains("guide") && linked.opened.isEmpty)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(notesLink.accessibilityPerformPress())
      #expect(linked.opened == [first.absoluteString, second.absoluteString])
      #expect(abs(offset - grid.contentView.bounds.minX) < 1)

      grid.cells.show(
        MarkdownTable(
          header: table.header, rows: [["Context", "No links"]], alignments: table.alignments),
        style: MessageTextFixture.style)
      #expect(!notesLink.accessibilityPerformPress() && linked.opened.count == 2)
    }
  }

  @MainActor
  @Suite("A TextKit message's tables", .serialized)
  struct MessageTextTableTests {
    @Test("The native table keeps each column aligned with its heading and styles inline code")
    func gridCells() throws {
      let markdown = sampleMarkdownTable(rows: 2)
      let screen = OffscreenWindow(
        MarkdownView(markdown).makeView(in: .init()), width: 700, height: 400)
      defer { screen.close() }
      let fields = screen.allViews.compactMap { $0 as? MacMarkdownTable.Field }.sorted {
        ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
      }
      try #require(fields.count == 15)
      #expect(
        fields.prefix(5).map(\.stringValue) == ["Step", "Owner", "Status", "Latency (ms)", "Notes"])
      #expect(fields.prefix(5).map(\.alignment) == [.left, .center, .left, .right, .left])
      for index in 5..<fields.count {
        let field = fields[index]
        let heading = fields[index % 5]
        #expect(field.frame.minX == heading.frame.minX && field.alignment == heading.alignment)
      }
      let code = fields[9].attributedStringValue
      #expect(code.string.hasPrefix("item_0"))
      let font = try #require(MessageTextFixture.value(.font, at: 0, in: code, as: NSFont.self))
      #expect(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    @Test("Appending rows preserves the grid, its toolbar and the reading position")
    func appendRows() throws {
      let view = MarkdownView(sampleMarkdownTable(rows: 2), isStreaming: true).makeView(in: .init())
      let screen = OffscreenWindow(view, width: 320, height: 400)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let toolbar = try #require(
        screen.allViews.compactMap { $0 as? MessageTableControlsView }.first)
      let label = try #require(
        scroll.cells.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "team-0" }
      )
      scroll.contentView.scroll(to: CGPoint(x: 42, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      let offset = scroll.contentView.bounds.minX
      try #require(offset > 0)
      MarkdownView(sampleMarkdownTable(rows: 3)).update(view, in: .init())
      screen.settle()
      #expect(screen.allViews.contains(scroll) && screen.allViews.contains(label))
      #expect(screen.allViews.contains(toolbar) && toolbar.table?.rows.count == 3)
      #expect(scroll.contentView.bounds.minX == offset)
      #expect(try screen.shows("team-2"))
    }

    @Test("A table with uneven rows pads them, and more columns than alignments still draws")
    func unevenTable() throws {
      let table = MarkdownTable(
        header: [AttributedString("A")],
        rows: [[AttributedString("1"), AttributedString("2"), AttributedString("3")], []],
        alignments: [.center])
      let view = transcriptScreen { MarkdownTableBlock(table: table).makeView(in: $0) }
      defer { view.close() }
      for text in ["A", "1", "3"] { #expect(try view.shows(text), "\(text)") }
    }

    @Test("A table wider than its column scrolls sideways; Download saves it; Expand shows it")
    func tableControls() async throws {
      SystemSideEffects.reset()
      let markdown = sampleMarkdownTable(rows: 3)
      let screen = transcriptScreen(
        { context in MessageMarkdown(text: markdown).makeView(in: context) },
        width: 320, height: 600)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? InnerScrollView }.first)
      let grid = try #require(scroll.documentView)
      #expect(grid.frame.width > scroll.contentView.bounds.width)
      scroll.contentView.scroll(to: CGPoint(x: 48, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      let offset = scroll.contentView.bounds.origin.x
      #expect(offset > 0)
      let cell = scroll.contentView.convert(CGPoint(x: offset + 16, y: 15), to: nil)
      try screen.click(cell)
      #expect(scroll.documentView === grid && scroll.contentView.bounds.origin.x == offset)
      let toolbar = try #require(
        screen.allViews.compactMap { $0 as? MessageTableControlsView }.first)
      let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
      let root = try #require(screen.window.contentView)
      let downloadButton = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.download.identifier })
      let expand = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.expand.identifier })
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("message-text-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let csv = folder.appendingPathComponent("table.csv")
      SystemSideEffects.answer(panel: .OK, panelURL: csv)
      let frame = downloadButton.convert(downloadButton.bounds, to: root)
      try screen.choose(
        "Download CSV", in: try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY)))
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: csv.path) })
      #expect(try String(contentsOf: csv, encoding: .utf8).hasPrefix("Step,Owner,Status"))
      await screen.settleTasks()
      try screen.click(expand)
      try #require(await screen.waitUntil { screen.activeWindow is MacExpandedMarkdownTable })
      #expect(try screen.shows("team-2"))
      let done = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.done"
        })
      try screen.click(done)
      #expect(await screen.waitUntil { screen.window.attachedSheet == nil })
    }
  }
#elseif os(iOS)
  @MainActor @Suite("Mobile markdown runs and tables", .serialized)
  struct MobileMarkdownTableTests {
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

    @Test("A drawn run opens its link on tap and lays selectable TextKit 2 over it on long press")
    func runTapAndSelection() throws {
      let url = try #require(URL(string: "https://example.com/docs"))
      let text = NSMutableAttributedString(
        string: "Read the docs before you start, then come back to this paragraph.",
        attributes: [.font: UIFont.systemFont(ofSize: 17), .foregroundColor: UIColor.label])
      let range = NSRange(try #require(text.string.range(of: "docs")), in: text.string)
      text.addAttribute(.link, value: url, range: range)
      let run = MessageTextRun(text: text, topInset: 6, links: [(range: range, url: url)])
      let style = MessageTextRasterStyle(
        codeSurface: UIColor.secondarySystemBackground.cgColor,
        codeHeader: UIColor.tertiarySystemBackground.cgColor,
        separator: UIColor.separator.cgColor, border: UIColor.separator.cgColor,
        quoteBar: UIColor.systemGray.cgColor, link: UIColor.link.cgColor, codeRadius: 6)
      let raster = MessageTextRaster.make(run, width: 280, scale: 3, style: style)
      let view = MessageTextRunView(run: run, raster: raster)
      let window = try InProcessWindow(view: view, width: 280, height: raster.size.height)
      defer { window.close() }
      var opened: [URL] = []
      view.openURL = { opened.append($0) }
      let area = try #require(raster.links.first)
      view.tap(at: CGPoint(x: area.rect.midX, y: area.rect.midY + raster.topInset))
      #expect(opened == [area.url])
      view.beginSelecting(at: CGPoint(x: 12, y: raster.topInset + 10))
      let live = try #require(view.live)
      let selected = Range(live.selectedRange, in: live.text).map { String(live.text[$0]) }
      #expect(selected == "Read")
      view.tap(at: CGPoint(x: 1, y: 1))
      #expect(view.live == nil)
    }

    @Test("Rich mobile table keeps the selected cell and scroll offset when rows change")
    func richTableKeepsTheSelectedCellWhenRowsChange() async throws {
      let report = Report()
      var label = AttributedString("First row")
      label.inlinePresentationIntent = .stronglyEmphasized
      report.table.rows[0][0] = label
      let window = try InProcessWindow(view: Screen(report: report), width: 390, height: 560)
      defer { window.close() }
      await window.settle()
      let grid = try #require(window.views(MobileRichTable.self).first)
      let cell = try #require(
        window.views(MobileMarkdownTable.Cell.self).first { $0.text == "First row" })
      #expect(cell.accessibilityActivate())
      let field = try #require(window.views(UITextView.self).first { $0.text == "First row" })
      #expect(field.isFirstResponder)
      let selected = NSRange(location: 0, length: 5)
      field.selectedRange = selected
      grid.setContentOffset(CGPoint(x: 64, y: 0), animated: false)
      report.table.rows.append(["New row"])
      await window.settle()
      #expect(window.views(MobileRichTable.self).first === grid)
      #expect(window.views(UITextView.self).contains { $0 === field })
      #expect(field.selectedRange == selected && abs(grid.contentOffset.x - 64) < 1)
      #expect(window.views(UILabel.self).contains { $0.text == "New row" })
    }

    @Test("Whole-cell mobile table links open on tap and remain selectable")
    func wholeCellLinksOpenAndStaySelectable() async throws {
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
      grid.scrollRectToVisible(link.frame, animated: false)
      await window.settle()
      let center = CGPoint(x: link.frame.midX, y: link.frame.midY)
      #expect(grid.openLink(at: center))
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
    }
  }
#endif
