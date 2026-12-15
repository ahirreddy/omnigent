#if os(macOS)
  import AppKit
  import CoreGraphics
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentBrowser

  /// The design tools drawn over a sample page, light and dark, for checking their look.
  /// `OMNIGENT_UI_RENDER_DIR` keeps the PNGs; `OMNIGENT_LOOK_SCREENS` picks screens by prefix.
  @MainActor
  @Suite("Design tools drawn on a Mac", .serialized)
  struct DesignToolsRenderTests {
    nonisolated static let screens = [
      "sweep-f-browser-annotate", "sweep-f-browser-annotate-picked", "sweep-f-browser-draw",
      "sweep-f-browser-toolbar",
    ]
    private static let size = CGSize(width: 760, height: 420)

    @Test("draws the screen", arguments: screens)
    func render(screen: String) async throws {
      let environment = ProcessInfo.processInfo.environment
      if let list = environment["OMNIGENT_LOOK_SCREENS"], !list.isEmpty,
        !list.split(separator: ",").contains(where: { screen.hasPrefix($0) })
      {
        return
      }
      let view = try await Self.view(screen)
      for dark in [false, true] {
        let size =
          screen.hasSuffix("toolbar") ? CGSize(width: Self.size.width, height: 60) : Self.size
        let image = try BrowserRender.png(view, size: size, dark: dark)
        #expect(!image.isEmpty)
        guard let directory = environment["OMNIGENT_UI_RENDER_DIR"] else { continue }
        let url = URL(filePath: directory).appending(
          path: "\(screen)-mac\(dark ? "-dark" : "").png")
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try image.write(to: url)
      }
    }

    private static func view(_ screen: String) async throws -> NSView {
      let page = FakeDesignPage()
      page.hits = [Self.hit]
      let tools = BrowserDesignTools()
      page.install(in: tools)
      switch screen {
      case "sweep-f-browser-annotate": return annotate(tools)
      case "sweep-f-browser-annotate-picked": return await annotatePicked(tools)
      case "sweep-f-browser-draw": return draw(tools)
      default: return try toolbar()
      }
    }

    /// Annotate pointing at the page's button, and the notice of a request just sent.
    private static func annotate(_ tools: BrowserDesignTools) -> NSView {
      tools.open(.annotate)
      tools.show("Sent to agent.", isError: false)
      return DesignToolsSamplePage(tools: tools, hit: Self.hit)
    }

    /// The picked button and the popover's card asking what should change.
    private static func annotatePicked(_ tools: BrowserDesignTools) async -> NSView {
      tools.open(.annotate)
      await tools.pick(at: CGPoint(x: 0.1, y: 0.4))
      tools.request = "Make this button green, with more room around its label"
      // The popover, drawn where it opens: below the picked element.
      return DesignToolsSamplePage(tools: tools, hit: Self.hit)
    }

    /// Draw with one mark of each shape and a note in the dock.
    private static func draw(_ tools: BrowserDesignTools) -> NSView {
      tools.open(.draw)
      Self.mark(tools, .rectangle, [CGPoint(x: 24, y: 150), CGPoint(x: 210, y: 200)], .red)
      Self.mark(tools, .arrow, [CGPoint(x: 420, y: 260), CGPoint(x: 230, y: 185)], .blue)
      Self.mark(
        tools, .pen,
        (0..<20).map { CGPoint(x: 30 + Double($0) * 14, y: 98 + sin(Double($0)) * 4) },
        .orange)
      tools.shape = .text
      tools.addText("More space here", at: CGPoint(x: 430, y: 280))
      tools.note = "Tighten the header and move Buy up"
      return DesignToolsSamplePage(tools: tools, hit: Self.hit)
    }

    /// The tab's toolbar with Annotate on.
    private static func toolbar() throws -> NSView {
      let fixture = try TabFixture()
      fixture.environment.designRequestSender = { _, _ in }
      fixture.model.designTools.open(.annotate)
      return BrowserTabToolbar(
        model: fixture.model, environment: fixture.environment, sheet: { _ in })
    }

    private static let hit = BrowserDesignHit(
      element: BrowserDesignElement(tag: "button", text: "Buy now"),
      rect: CGRect(x: 24, y: 142, width: 186, height: 50), viewport: size, key: "e1")

    private static func mark(
      _ tools: BrowserDesignTools, _ kind: BrowserDesignMarkKind, _ points: [CGPoint],
      _ color: BrowserDesignMarkColor
    ) {
      tools.shape = kind
      tools.color = color
      tools.beginMark(at: points[0])
      for point in points.dropFirst() { tools.continueMark(to: point) }
      tools.endMark(at: nil)
    }

  }
#endif
