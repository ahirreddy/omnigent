#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite(.serialized) struct MacExpandedTableTests {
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

      panel.setContentSize(NSSize(width: 565, height: 320))
      screen.settle()
      #expect(heading.isSelectable && !heading.isEditable)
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
      #expect(screen.activeWindow !== screen.window)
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
#endif
