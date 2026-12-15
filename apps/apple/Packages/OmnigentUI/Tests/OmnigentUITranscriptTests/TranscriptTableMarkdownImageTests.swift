#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Markdown images in transcript history", .serialized)
  struct TranscriptTableMarkdownImageTests {
    private func content(_ source: String) -> Row {
      TranscriptFixture.answer("image", "Above\n\n![A chart](\(source))\n\nBelow")
    }

    private func imageReader(
      read: @escaping @MainActor (String) async throws -> Data,
      open: @escaping @MainActor (WorkspaceFileTarget) -> Void = { _ in }
    ) -> WorkspaceFileLinks {
      WorkspaceFileLinks(
        root: { "/repo" }, home: { "/home" },
        listFolder: { _ in .init(files: []) }, readImage: read, open: open)
    }

    private func measurements(_ cell: TranscriptTableTextCell) throws -> CGFloat? {
      let message = try #require(cell.message)
      let shown = try #require(cell.shown)
      return TranscriptTableTextCell.measuredHeight(
        of: message, style: cell.style, width: shown.width, version: shown.version,
        blockHeight: { _, _, _ in
          Issue.record("A workspace image requested the general Markdown host")
          return 0
        })
    }

    @Test(
      "A visible workspace image keeps its native controls, original bytes and neighboring text selection"
    )
    func loadedImage() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var pending: CheckedContinuation<Void, Never>?
      defer { pending?.resume() }
      var reads: [String] = []
      let reader = imageReader { path in
        reads.append(path)
        await withCheckedContinuation { pending = $0 }
        return bytes
      }
      let row = content("images/chart.png")
      let screen = try await textTableScreen([TranscriptFixture.user("Question"), row]) {
        $0.workspaceImageLinks = reader
        $0.workspaceFileLinks = reader
      }
      defer { screen.close() }
      let cell = try textCell(row.id, in: screen)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let shown = try #require(cell.shown)
      let block = try #require(cell.subviews.compactMap { $0 as? TranscriptTableImageView }.first)
      let view = try #require(block.subviews.compactMap { $0 as? MacChatImageView }.first)
      #expect(block.idealHeight == 120 && view.photo == nil)
      #expect(try measurements(cell) == cell.idealHeight)
      #expect(await screen.waitUntil { pending != nil })
      pending?.resume()
      pending = nil
      #expect(
        try await waitUntil(screen) {
          guard view.photo != nil else { return false }
          return try cell.idealHeight == measurements(cell)
        })
      #expect(block.idealHeight == 60 && reads == ["images/chart.png"])
      #expect(view.photo?.document?.data == bytes && view.photo?.document?.filename == "chart.png")
      #expect(view.preview.accessibilityLabel() == "A chart")
      #expect(cell.subviews.allSatisfy { !($0 is TranscriptTableBlockView) })
      try checkSelection(
        cell, row: controller.model.rows[index], version: shown.version, in: screen)
      #expect(try measurements(cell) == cell.idealHeight && block.idealHeight == 60)
      try await checkPreviewAndSave(view, bytes: bytes, screen: screen)
      #expect(view.preview.accessibilityPerformPress())
      cell.releaseContent()
      #expect(screen.window.attachedSheet == nil)
      cell.show(controller.model.rows[index], version: shown.version, width: 400)
      #expect(try measurements(cell) == cell.idealHeight)
      #expect(reads == ["images/chart.png"])
    }

    private func checkSelection(
      _ cell: TranscriptTableTextCell, row: TranscriptTableRow, version: Int,
      in screen: OffscreenWindow<NSView>
    ) throws {
      cell.style.surface = .textKit
      cell.show(row, version: version, width: 410)
      let editor = try #require(
        cell.runs.compactMap { run -> NSTextView? in
          if case .live(let content) = run { return content.textView }
          return nil
        }.first)
      #expect(screen.window.makeFirstResponder(editor))
      let word = NSRange(location: 0, length: 5)
      editor.setSelectedRange(word)
      cell.show(row, version: version, width: 380)
      #expect(screen.window.firstResponder === editor && editor.selectedRange() == word)
    }

    private func checkPreviewAndSave(
      _ view: MacChatImageView, bytes: Data, screen: OffscreenWindow<NSView>
    ) async throws {
      #expect(view.preview.accessibilityPerformPress())
      let panel = try #require(screen.window.attachedSheet as? MacChatImagePanel)
      #expect(panel.title == "A chart")
      panel.cancelOperation(nil)
      let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: target) }
      SystemSideEffects.answer(panel: .OK, panelURL: target)
      #expect(view.save.accessibilityPerformPress())
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: target.path) })
      #expect(try Data(contentsOf: target) == bytes)
    }

    @Test(
      "Late bytes from an old reader cannot replace the current failed file or open another workspace"
    )
    func readerScope() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var pending: CheckedContinuation<Data, Never>?
      defer { pending?.resume(returning: bytes) }
      let first = imageReader { _ in await withCheckedContinuation { pending = $0 } }
      var opened: [WorkspaceFileTarget] = []
      let second = imageReader(read: { _ in Data([0]) }, open: { opened.append($0) })
      let environment = textCellEnvironment {
        $0.workspaceImageLinks = first
        $0.workspaceFileLinks = first
      }
      let style = textCellStyle(environment)
      let cell = TranscriptTableTextCell(style: style)
      let screen = OffscreenWindow(NSView(), width: 510, height: 450)
      defer { screen.close() }
      cell.frame = screen.host.bounds
      screen.host.addSubview(cell)
      let row = textCellRow(content("images/chart.png"))
      cell.show(row, version: 0, width: 510)
      #expect(await screen.waitUntil { pending != nil })
      var values = try #require(environment.values)
      values.workspaceImageLinks = second
      values.workspaceFileLinks = second
      environment.values = values
      #expect(style.refresh())
      cell.show(row, version: 0, width: 510)
      #expect(try await screen.waitUntil { try screen.shows("chart.png") })
      pending?.resume(returning: bytes)
      pending = nil
      await screen.settleTasks(limit: .milliseconds(60))
      #expect(!screen.allViews.compactMap { $0 as? MacChatImageView }.contains { $0.photo != nil })
      #expect(try measurements(cell) == cell.idealHeight)
      let block = try #require(cell.subviews.compactMap { $0 as? TranscriptTableImageView }.first)
      let bounds = block.convert(block.bounds, to: screen.host)
      try screen.click(CGPoint(x: bounds.minX + 32, y: bounds.midY))
      #expect(opened == [WorkspaceFileTarget(path: "images/chart.png")])
      values.workspaceFileLinks = first
      environment.values = values
      #expect(style.refresh())
      cell.show(row, version: 0, width: 380)
      #expect(try await screen.waitUntil { try screen.shows("A chart") })
      #expect(try !screen.shows("chart.png"))
    }

    @Test("Moving the same reader to another workspace forgets its previous image dimensions")
    func workspaceChanges() async throws {
      let root = EditedValue("/first")
      var reads: [String] = []
      let bytes = try #require(TranscriptFixture.samplePNG)
      let reader = WorkspaceFileLinks(
        root: { root.value }, home: { nil },
        listFolder: { _ in .init(files: []) },
        readImage: { _ in
          reads.append(root.value)
          return root.value == "/first" ? bytes : Data([0])
        }, open: { _ in })
      let environment = textCellEnvironment {
        $0.workspaceImageLinks = reader
        $0.workspaceFileLinks = reader
      }
      let style = textCellStyle(environment)
      let cell = TranscriptTableTextCell(style: style)
      let screen = OffscreenWindow(NSView(), width: 500, height: 340)
      defer { screen.close() }
      screen.host.addSubview(cell)
      let row = textCellRow(content("images/chart.png"))
      cell.show(row, version: 0, width: 500)
      let image = try #require(cell.subviews.compactMap { $0 as? TranscriptTableImageView }.first)
      let preview = try #require(image.subviews.compactMap { $0 as? MacChatImageView }.first)
      #expect(await screen.waitUntil { preview.photo?.original == bytes })
      #expect(image.idealHeight == 60)
      root.value = "/second"
      #expect(style.refresh())
      cell.show(row, version: 0, width: 500)
      #expect(preview.photo == nil && image.idealHeight == 120)
      #expect(try measurements(cell) == cell.idealHeight)
      #expect(try await screen.waitUntil { try screen.shows("chart.png") })
      #expect(reads == ["/first", "/second"])
    }

    @Test(
      "An unscoped provider attachment opens the configured destination and keeps neighboring text selected"
    )
    func providerLink() async throws {
      let address =
        "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
      var opened: [URL] = []
      var actions = ConversationActions()
      actions.openURL = { opened.append($0) }
      let screen = try await textTableScreen([content(address)], actions: actions)
      defer { screen.close() }
      let cell = try textCell("image", in: screen)
      let shown = try #require(cell.shown)
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: "image"))
      let block = try #require(cell.subviews.compactMap { $0 as? MacPullRequestImage.Card }.first)
      let link = try #require(block.subviews.compactMap { $0 as? NSButton }.first)
      #expect(link.accessibilityRole() == .link && link.accessibilityLabel() == "A chart")
      #expect(block.idealHeight == ceil(cell.style.ramp.bodyLineHeight))
      #expect(cell.subviews.allSatisfy { !($0 is TranscriptTableBlockView) })
      #expect(try measurements(cell) == cell.idealHeight)
      try screen.click(link)
      #expect(opened.map(\.absoluteString) == [address])
      try checkSelection(
        cell, row: controller.model.rows[index], version: shown.version, in: screen)
      #expect(try measurements(cell) == cell.idealHeight)
      #expect(!block.subviews.contains { $0 is MacChatImageView })
    }

    @Test(
      "Embedded images retain their natural size, while provider attachments keep their scoped route"
    )
    func embedded() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      let source = "data:image/png;base64," + bytes.base64EncodedString()
      let screen = try await textTableScreen([content(source)])
      defer { screen.close() }
      let cell = try textCell("image", in: screen)
      #expect(
        await screen.waitUntil {
          screen.allViews.compactMap { $0 as? MacChatImageView }.contains {
            $0.photo?.original == bytes
          }
        })
      #expect(try measurements(cell) == cell.idealHeight)
      let attachment =
        "https://github.com/user-attachments/assets/6eec77c8-3240-45cd-8e86-69dd2cf798dc"
      #expect(
        TranscriptTableImageView.Image(.image(source: attachment, alt: "Private image")) == nil)
    }
  }
#endif
