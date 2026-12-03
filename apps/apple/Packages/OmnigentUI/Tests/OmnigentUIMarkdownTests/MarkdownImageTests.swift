#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Markdown images and diagrams", .serialized)
  @MainActor
  struct MarkdownImageTests {
    private static let pixelBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    private var pixel: Data { Data(base64Encoded: Self.pixelBase64) ?? Data() }

    @Test("Saving retains the loaded bytes and a filename with the actual image format")
    func saveOriginalImage() throws {
      let image = try #require(ChatImageExport(data: pixel, suggestedName: "/folder/chart.PNG"))
      #expect(image.data == pixel)
      #expect(image.filename == "chart.PNG")
      #expect(
        ChatImageExport(data: pixel, suggestedName: "diagram.html")?.filename == "diagram.html.png")
      #expect(ChatImageExport(data: pixel, suggestedName: nil)?.filename == "image.png")
      #expect(ChatImageExport(data: Data("invalid".utf8), suggestedName: "image.png") == nil)
    }

    private func links(
      readImage: (@MainActor (String) async throws -> Data)?,
      open: @escaping @MainActor (WorkspaceFileTarget) -> Void = { _ in }
    ) -> WorkspaceFileLinks {
      WorkspaceFileLinks(
        root: { "/repo" }, home: { "/home" },
        listFolder: { _ in WorkspaceFolderListing(files: []) },
        readImage: readImage, open: open)
    }

    private func imageScreen(
      _ source: String, alt: String = "A chart", links: WorkspaceFileLinks? = nil,
      viewer: WorkspaceFileLinks? = nil, direction: LayoutDirection = .leftToRight
    )
      -> OffscreenWindow<AnyView>
    {
      transcriptScreen(
        MarkdownImageView(source: source, alt: alt)
          .environment(\.workspaceImageLinks, links)
          .environment(\.workspaceFileLinks, viewer ?? links)
          .environment(\.layoutDirection, direction))
    }

    @Test(
      "Embedded Markdown and attached images can be enlarged and saved", arguments: [false, true])
    func dataImage(attachment: Bool) async throws {
      let screen: OffscreenWindow<AnyView>
      if attachment {
        let reference = "message-image/item/0"
        let part = Attachment(
          id: "part", kind: .image, title: "A chart", reference: reference, isEmbedded: true)
        let previews = AttachmentPreviews { address in
          #expect(address == reference)
          return pixel
        }
        screen = transcriptScreen(
          AttachmentStrip(attachments: [part]).environment(\.attachmentPreviews, previews))
      } else {
        screen = imageScreen("data:image/png;base64,\(Self.pixelBase64)")
      }
      defer { screen.close() }
      #expect(await screen.waitUntil { control("chat-image-preview", on: screen) != nil })
      #expect(try !screen.shows("A chart"))
      let preview = try #require(control("chat-image-preview", on: screen))
      let save = try #require(control("chat-image-save", on: screen))
      let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: output) }
      SystemSideEffects.answer(panel: .OK, panelURL: output)
      try screen.click(save)
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: output.path) })
      #expect(try Data(contentsOf: output) == pixel)
      try screen.click(preview)
      let sheet = try #require(screen.window.attachedSheet as? MacChatImagePanel)
      #expect(sheet.title == "A chart")
      let controls = screen.allViews.compactMap { $0 as? NSButton }
      for label in ["Save Image…", "Zoom Out", "Fit to Window", "Zoom In"] {
        #expect(controls.contains { $0.accessibilityLabel() == label })
      }
      try screen.click(try #require(control("chat-image-done", on: screen)))
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
    }

  }

  extension MarkdownImageTests {
    @Test("Bytes that aren't an image, or a read that fails, become the chip")
    func failures() async throws {
      struct ReadFailed: LocalizedError {
        var errorDescription: String? { "Disk on fire" }
      }
      let garbage = imageScreen("data:image/png;base64,AAAA")
      defer { garbage.close() }
      try await letTasksRun(garbage)
      #expect(try garbage.shows("A chart"))

      var opened: [WorkspaceFileTarget] = []
      let workspace = links(readImage: { _ in throw ReadFailed() }, open: { opened.append($0) })
      let unreadable = imageScreen("/repo/images/p.png", links: workspace)
      defer { unreadable.close() }
      try await letTasksRun(unreadable)
      #expect(try unreadable.shows("p.png"))
      #expect(opened.isEmpty)
      try unreadable.clickControl(at: 0)
      #expect(opened == [WorkspaceFileTarget(path: "images/p.png")])

      let child = imageScreen(
        "images/p.png", links: links(readImage: { _ in throw ReadFailed() }), viewer: workspace)
      defer { child.close() }
      try await letTasksRun(child)
      #expect(try child.shows("A chart"))
      #expect(child.controlFrames.isEmpty)

      let noReader = imageScreen("images/p.png", alt: "", links: links(readImage: nil))
      defer { noReader.close() }
      try await letTasksRun(noReader)
      #expect(try noReader.shows("Image"))

      let noLinks = imageScreen("images/p.png")
      defer { noLinks.close() }
      try await letTasksRun(noLinks)
      #expect(try noLinks.shows("A chart"))

      let refused = imageScreen("https://example.com/p.png", links: workspace)
      defer { refused.close() }
      try await letTasksRun(refused)
      #expect(try refused.shows("A chart"))
      #expect(refused.controlFrames.isEmpty)
    }

    @Test(
      "A worker image uses only the family reader; in-workspace images keep their relative paths")
    func workerImageScope() async throws {
      var reads: [String] = []
      @MainActor final class Access { var owner = false }
      let access = Access()
      var opened: [String] = []
      let links = WorkspaceFileLinks(
        root: { "/main" }, home: { "/home" }, canBrowseHost: { access.owner },
        listFolder: { _ in WorkspaceFolderListing(files: []) },
        readImage: {
          reads.append("workspace \($0)")
          return Data([1])
        },
        readFamilyImage: {
          reads.append("family \($0)")
          return Data([2])
        },
        open: { opened.append($0.path) })
      #expect(links.imageTarget("./chart.PNG") == WorkspaceFileTarget(path: "chart.PNG"))
      for path in ["../chart.png", "/worker/chart.png", "diagram.svg", "notes.md"] {
        #expect(links.imageTarget(path) == nil)
      }
      access.owner = true
      let target = try #require(links.imageTarget("/worker/chart.png"))
      links.open(target)
      access.owner = false
      links.open(target)
      #expect(opened == ["/worker/chart.png"])
      #expect(try await links.image(at: "/main/chart.png") == Data([1]))
      #expect(try await links.image(at: "./chart.png") == Data([1]))
      #expect(try await links.image(at: "/worker/chart.png") == Data([2]))
      #expect(try await links.image(at: "/worker/chart.png") == Data([2]))
      await #expect(throws: WorkspaceImageError.self) {
        try await links.image(at: "/worker/../chart.png")
      }
      #expect(reads == ["workspace chart.png", "family /worker/chart.png"])
    }

    @Test(
      "Protected PR attachments render from a scoped reader and preserve their surrounding text")
    func pullRequestImages() async throws {
      let address =
        "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
      let upper = address.uppercased()
      let html = #"<img width="100" alt="A chart" src="\#(upper)" />"#
      let markdown = "Before ![A chart](\(upper)) after"
      #expect(MarkdownParser.parse(html) == [.image(source: address, alt: "A chart")])
      #expect(
        MarkdownParser.parse(markdown) == [
          .paragraph(AttributedString("Before ")), .image(source: upper, alt: "A chart"),
          .paragraph(AttributedString(" after")),
        ])
      #expect(PullRequestMarkdownAttachment(address + "?view=1") == nil)
      #expect(
        PullRequestAttachmentTag.block(
          #"<img alt='src="\#(address)"' src="https://example.org/chart">"#) == nil)
      var reads: [String] = []
      let bytes = pixel
      func reader(denied: Bool) -> PullRequestImageReader {
        PullRequestImageReader(
          server: "https://example.org", user: "owner", session: "a", pullRequest: "7"
        ) { source in
          reads.append(source)
          if denied { throw MarkdownImageError.unavailable }
          return bytes
        }
      }
      let screen = transcriptScreen(
        MarkdownView(markdown).environment(\.pullRequestImageReader, reader(denied: false)))
      defer { screen.close() }
      try await letTasksRun(screen)
      #expect(reads == [address])
      #expect(control("chat-image-preview", on: screen) != nil)
      let refused = transcriptScreen(
        MarkdownView(html).environment(\.pullRequestImageReader, reader(denied: true)))
      defer { refused.close() }
      try await letTasksRun(refused)
      #expect(reads == [address, address])
      #expect(try refused.shows("Try Again"))
      #expect(try refused.shows("A chart"))
      let outside = transcriptScreen(MarkdownView("![A chart](\(address))"))
      defer { outside.close() }
      try await letTasksRun(outside)
      #expect(control("chat-image-preview", on: outside) == nil)
      #expect(try outside.shows("A chart"))
      #expect(reads == [address, address])
    }

    @Test("A workspace image reads through the host's links")
    func workspaceImage() async throws {
      var read: [String] = []
      let bytes = pixel
      let screen = imageScreen(
        "images/p.png",
        links: links(readImage: {
          read.append($0)
          return bytes
        }), direction: .rightToLeft)
      defer { screen.close() }
      #expect(await screen.waitUntil { control("chat-image-save", on: screen) != nil })
      #expect(read == ["images/p.png"])
      #expect(try !screen.shows("A chart"))
      let preview = try #require(control("chat-image-preview", on: screen))
      let save = try #require(control("chat-image-save", on: screen))
      #expect(save.x < preview.x)
    }

    private func control(_ id: String, on screen: OffscreenWindow<AnyView>) -> CGPoint? {
      guard let content = screen.activeWindow.contentView,
        let button = screen.allViews.compactMap({ $0 as? NSButton }).first(where: {
          $0.accessibilityIdentifier() == id && !$0.isHiddenOrHasHiddenAncestor
        })
      else { return nil }
      let rect = button.convert(button.bounds, to: content)
      return CGPoint(x: rect.midX, y: rect.midY)
    }

    @Test("A reused preview clears the old photo and ignores a superseded image read")
    func reusedImage() async throws {
      let bytes = pixel
      var resume: CheckedContinuation<Data, Never>?
      defer { resume?.resume(returning: bytes) }
      func content(_ id: String) -> AnyView {
        AnyView(
          LoadedImageView(id: id, alt: id) {
            if id == "pending" { return await withCheckedContinuation { resume = $0 } }
            return bytes
          } unavailable: {
            Text($0)
          })
      }
      let screen = OffscreenWindow(content("first"), width: 320, height: 160)
      defer { screen.close() }
      #expect(await screen.waitUntil { control("chat-image-preview", on: screen) != nil })
      try screen.click(try #require(control("chat-image-preview", on: screen)))
      #expect(screen.window.attachedSheet?.title == "first")
      screen.host.rootView = content("pending")
      #expect(await screen.waitUntil { resume != nil && screen.window.attachedSheet == nil })
      #expect(control("chat-image-save", on: screen) == nil)
      screen.host.rootView = content("latest")
      #expect(await screen.waitUntil { control("chat-image-preview", on: screen) != nil })
      resume?.resume(returning: Data())
      resume = nil
      try await letTasksRun(screen)
      try screen.click(try #require(control("chat-image-preview", on: screen)))
      #expect(screen.window.attachedSheet?.title == "latest")
    }

    @Test("A slow image shows its placeholder while it loads")
    func loadingPlaceholder() throws {
      let screen = transcriptScreen(
        LoadedImageView(
          id: "x", alt: "Slow",
          load: {
            try await Task.sleep(for: .seconds(30))
            return Data()
          },
          unavailable: { Text($0) }))
      defer { screen.close() }
      #expect(try !screen.shows("Slow"))
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("A diagram offers its code and copies it, and Show Diagram comes back")
    func mermaidDiagram() async throws {
      SystemSideEffects.reset()
      let screen = transcriptScreen(MermaidBlockView(source: "graph TD; A-->B"))
      defer { screen.close() }
      let drawn = try await screen.waitUntil { try screen.shows("Diagram") }
      #expect(drawn)
      let frames = screen.diagramControls
      #expect(frames.count == 4)
      try screen.clickDiagramControl(at: 2)
      #expect(copiedText() == "graph TD; A-->B")
      try screen.clickDiagramControl(at: 0)
      #expect(try screen.shows("graph TD; A-->B"))
      #expect(try screen.shows("Show Diagram"))
      try screen.clickDiagramControl(at: screen.diagramControls.count - 1)
      #expect(try !screen.shows("Show Diagram"))
      try screen.clickDiagramControl(at: 1)
      #expect(screen.window.attachedSheet != nil)
    }

    @Test("Clicking a drawn diagram opens it full size")
    func mermaidDiagramEnlarges() async throws {
      let screen = transcriptScreen(MermaidBlockView(source: "graph TD; C-->D"))
      defer { screen.close() }
      let drawn = try await screen.waitUntil { try screen.shows("Diagram") }
      #expect(drawn)
      #expect(screen.window.attachedSheet == nil)
      try screen.clickDiagramControl(at: screen.diagramControls.count - 1)
      #expect(screen.window.attachedSheet != nil)
    }

    @Test("A diagram Mermaid rejects says so, above its code; an open block stays code")
    func mermaidFailure() async throws {
      let source = "graph TD; A--"
      let screen = transcriptScreen(MermaidBlockView(source: source))
      defer { screen.close() }
      let failed = try await screen.waitUntil {
        try screen.shows("Mermaid couldn\u{2019}t render this diagram")
      }
      #expect(failed)
      #expect(try screen.shows(source))

      let open = transcriptScreen(
        MermaidBlockView(source: "graph TD; X-->Y").environment(\.markdownBlockIsOpen, true))
      defer { open.close() }
      try await letTasksRun(open)
      #expect(try open.shows("graph TD; X-->Y"))
      #expect(try !open.shows("Diagram"))
    }
  }
  extension MarkdownImageTests {
    @Test("Two PR pages share the loaded image until the last page closes")
    func pagesSharePullRequestImages() async {
      let address =
        "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
      let cache = ScopedImageCache()
      let bytes = pixel
      var reads: [String] = []
      func opened(user: String = "owner", session: String = "a", route: String = "") async
        -> OffscreenWindow<
          AnyView
        >
      {
        let reader = PullRequestImageReader(
          server: "https://example.org", user: user, session: session,
          pullRequest: "https://github.com/o/r/pull/7" + route
        ) { _ in
          reads.append(user + "/" + session)
          return bytes
        }
        let screen = transcriptScreen(
          MarkdownView("![Chart](\(address))").modifier(
            PullRequestImagePage(reader: reader, cache: cache)))
        let drawn = await screen.waitUntil { control("chat-image-preview", on: screen) != nil }
        #expect(drawn)
        return screen
      }
      let first = await opened()
      let second = await opened()
      first.close()
      let revisit = await opened(route: "/files?view=unified#discussion")
      #expect(reads == ["owner/a"])
      let otherAccount = await opened(user: "viewer")
      let otherSession = await opened(session: "b")
      #expect(reads == ["owner/a", "viewer/a", "owner/b"])
      second.close()
      revisit.close()
      let reopened = await opened()
      #expect(reads == ["owner/a", "viewer/a", "owner/b", "owner/a"])
      reopened.close()
      otherAccount.close()
      otherSession.close()
    }

  }
#endif
