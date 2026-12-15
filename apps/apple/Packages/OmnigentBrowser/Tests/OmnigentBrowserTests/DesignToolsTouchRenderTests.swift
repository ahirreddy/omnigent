#if os(iOS)
  import CoreGraphics
  import Testing
  import UIKit
  import OmnigentPlatform

  @testable import OmnigentBrowser

  /// The design tools on iPhone and iPad, light and dark, for checking their look.
  /// `OMNIGENT_UI_RENDER_DIR` keeps the PNGs; `OMNIGENT_LOOK_SCREENS` picks screens by prefix.
  @MainActor
  @Suite("Design tools drawn on iPhone and iPad", .serialized)
  struct DesignToolsTouchRenderTests {
    nonisolated static let screens = [
      "sweep-g-browser-touch-annotate", "sweep-g-browser-touch-draw",
      "sweep-g-browser-touch-buttons",
    ]

    @Test("draws the screen", arguments: screens, [false, true])
    func render(screen: String, pad: Bool) throws {
      let environment = ProcessInfo.processInfo.environment
      if let list = environment["OMNIGENT_LOOK_SCREENS"], !list.isEmpty,
        !list.split(separator: ",").contains(where: { screen.hasPrefix($0) })
      {
        return
      }
      let size =
        screen.hasSuffix("buttons")
        ? CGSize(width: pad ? 820 : 390, height: 120)
        : (pad ? CGSize(width: 820, height: 620) : CGSize(width: 390, height: 640))
      for dark in [false, true] {
        let view = Self.view(screen)
        let image = try BrowserRender.png(view, size: size, dark: dark, pad: pad)
        #expect(!image.isEmpty)
        guard let directory = environment["OMNIGENT_UI_RENDER_DIR"] else { continue }
        let device = pad ? "ipad" : "iphone"
        let url = URL(filePath: directory).appending(
          path: "\(screen)-\(device)\(dark ? "-dark" : "").png")
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try image.write(to: url)
      }
    }

    private static func view(_ screen: String) -> UIView {
      let page = FakeDesignPage()
      page.hits = [Self.hit]
      let tools = BrowserDesignTools()
      page.install(in: tools)
      switch screen {
      case "sweep-g-browser-touch-annotate": return annotate(tools)
      case "sweep-g-browser-touch-draw": return draw(tools)
      default: return buttons(tools)
      }
    }

    /// Annotate's bar over the page with the button outlined, and a sent request's notice.
    private static func annotate(_ tools: BrowserDesignTools) -> UIView {
      tools.open(.annotate)
      tools.show("Sent to agent.", isError: false)
      return DesignToolsSamplePage(tools: tools, hit: Self.hit)
    }

    /// Draw with a rectangle and words, its dock along the top on iPad and the bottom on iPhone.
    private static func draw(_ tools: BrowserDesignTools) -> UIView {
      tools.open(.draw)
      tools.shape = .rectangle
      tools.beginMark(at: CGPoint(x: 20, y: 150))
      tools.endMark(at: CGPoint(x: 220, y: 205))
      tools.shape = .text
      tools.addText("More space here", at: CGPoint(x: 30, y: 250))
      tools.note = "Move Buy up"
      return DesignToolsSamplePage(tools: tools, hit: Self.hit)
    }

    /// The tools' buttons as the iPad's address row shows them, Draw on.
    private static func buttons(_ tools: BrowserDesignTools) -> UIView {
      tools.open(.draw)
      let row = NativeStack(.horizontal, spacing: 14, insets: ContentInsets(16))
      row.appendSpace()
      row.append(BrowserDesignToolButtons(tools: tools), fixed: 88)
      for symbol in ["square.and.arrow.up", "ellipsis.circle"] {
        row.append(UIImageView(image: UIImage(systemName: symbol)))
      }
      return row
    }

    private static let hit = BrowserDesignHit(
      element: BrowserDesignElement(tag: "button", text: "Buy now"),
      rect: CGRect(x: 20, y: 150, width: 200, height: 54),
      viewport: CGSize(width: 390, height: 640),
      key: "e1")

  }
#endif
