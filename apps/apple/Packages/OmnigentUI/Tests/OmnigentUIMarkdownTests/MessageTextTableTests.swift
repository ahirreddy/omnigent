#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A TextKit message's table, as ``MarkdownTableBlock``'s: its cells, the scroll a wide one
  /// takes, and its Copy, Download and Expand.
  @MainActor
  @Suite("A TextKit message's tables", .serialized)
  struct MessageTextTableTests {
    @Test("A table's cells start where SwiftUI's grid puts them, inline code and all")
    func tableCells() throws {
      let markdown = MessageTextParityTests.table(rows: 2)
      let captured = CapturedBaselines()
      let swiftUI = OffscreenWindow(
        AnyView(
          MarkdownView(markdown)
            .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
              GeometryReader { proxy in
                Color.clear.onAppear {
                  captured.values = layouts.map { proxy[$0.origin].x }
                }
              }
            }
            .frame(width: 700, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)),
        width: 700, height: 400)
      defer { swiftUI.close() }
      let document = MessageTextFixture.document(markdown)
      let content = MessageTextContentView(document: document)
      _ = content.fittingSize(for: 700, fillsWidth: true)
      let layout = try #require(content.textView.textLayoutManager)
      var starts: [CGFloat] = []
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: [.ensuresLayout]
      ) { fragment in
        guard let paragraph = fragment.textElement as? NSTextParagraph,
          let line = fragment.textLineFragments.first
        else { return true }
        let string = paragraph.attributedString.string
        // Each cell starts the line or follows a tab.
        var index = string.startIndex
        var offsets = [0]
        while let tab = string[index...].firstIndex(of: "\t") {
          offsets.append(string.utf16.distance(from: string.startIndex, to: tab) + 1)
          index = string.index(after: tab)
        }
        if string.hasPrefix("\t") { offsets.removeFirst() }
        starts += offsets.map {
          fragment.layoutFragmentFrame.minX + line.typographicBounds.minX
            + line.locationForCharacter(at: $0).x
        }
        return true
      }
      #expect(starts.count == captured.values.count, "\(starts) vs \(captured.values)")
      for (textKit, swiftUIStart) in zip(starts, captured.values) {
        #expect(abs(textKit - swiftUIStart) < 1, "\(starts) vs \(captured.values)")
      }
    }

    @Test("A table wider than its column scrolls sideways; Download saves it; Expand shows it")
    func tableControls() async throws {
      SystemSideEffects.reset()
      let markdown = MessageTextParityTests.table(rows: 3)
      let screen = transcriptScreen(
        MessageMarkdown(text: markdown).environment(\.messageTextRenderer, .textKit)
          .frame(maxHeight: .infinity, alignment: .top),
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
      #expect(
        buttons.map { $0.accessibilityIdentifier() }
          == MarkdownTableControl.allCases.map(\.identifier))
      let root = try #require(screen.window.contentView)
      let downloadButton = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.download.identifier })
      let expand = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.expand.identifier })
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("message-text-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let csv = folder.appendingPathComponent("table.csv")
      SystemSideEffects.answer(panel: .OK, panelURL: csv)
      let frame = downloadButton.convert(downloadButton.bounds, to: root)
      let download = CGPoint(x: frame.midX, y: frame.midY)
      try screen.choose("Download CSV", in: try screen.openMenu(download))
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: csv.path) })
      #expect(try String(contentsOf: csv, encoding: .utf8).hasPrefix("Step,Owner,Status"))
      await screen.settleTasks()
      try screen.click(expand)
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      #expect(screen.window.attachedSheet != nil)
      #expect(try screen.shows("team-2"))
      let done = try #require(screen.controlFrames.last)
      try screen.click(CGPoint(x: done.midX, y: done.midY))
      _ = MainLoop.settle(until: { screen.window.attachedSheet == nil })
      #expect(screen.window.attachedSheet == nil)
    }
  }
#endif
