#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow where Content == AnyView {
    var diagramControls: [CGRect] { controlFrames(including: { $0 is NSButton }) }

    func clickDiagramControl(at index: Int) throws {
      let frames = diagramControls
      try #require(frames.indices.contains(index))
      let rect = frames[index]
      try click(CGPoint(x: rect.midX, y: rect.midY))
    }
  }

  @MainActor
  @Suite("Native Mermaid card", .serialized)
  struct MacMermaidCardTests {
    @Test("An ideal history row fits a wide diagram; flexible Markdown reserves its natural height")
    func wideHeight() {
      let natural = CGSize(width: 2_739, height: 74)
      let width: CGFloat = 480
      let ideal = MacMermaidCard.Card.size(for: natural, width: width, scale: 1)
      let flexible = MacMermaidCard.Card.size(
        for: natural, width: width, scale: 1, proposedHeight: 800)
      #expect(flexible.height == 143)
      let available = width - 2 * Theme.Spacing.large
      #expect(
        abs(
          ideal.height
            - (flexible.height - natural.height + natural.height * available / natural.width))
          < 0.01)
    }

    @Test("The diagram and the toolbar open the same zoomable sheet with the current source")
    func previewAndCommands() async throws {
      let source = "graph LR; Start-->Finish"
      let request = RichBlockRequest(kind: .mermaid(dark: false), source: source)
      let diagram = try await RichBlockRenderer.shared.render(request)
      let markdown = "```mermaid\n\(source)\n```"
      let screen = transcriptScreen(MarkdownView(markdown).environment(\.colorScheme, .light))
      defer { screen.close() }
      let controls = screen.allViews.compactMap { $0 as? NSButton }
      let preview = try #require(controls.first { $0.accessibilityLabel() == "Mermaid diagram" })
      let enlarge = try #require(controls.first { $0.accessibilityLabel() == "View Full Size" })
      #expect(preview.accessibilityValue() as? String == source)
      #expect(!preview.frame.isEmpty)
      for button in [enlarge, preview] {
        #expect(button.accessibilityPerformPress())
        let panel = try #require(screen.window.attachedSheet as? MacChatImagePanel)
        #expect(panel.title == "Diagram")
        let scroll = try #require(
          panel.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        #expect(scroll.allowsMagnification)
        let picture = try #require(scroll.documentView as? NSImageView)
        #expect(picture.image?.size == diagram.size)
        panel.cancelOperation(nil)
        #expect(screen.window.attachedSheet == nil)
      }
    }

    @Test("An unfinished fence stays selectable code when its diagram has already rendered")
    func cachedStreamingFence() async throws {
      let source = "graph LR; A-->|Done|B"
      _ = try await RichBlockRenderer.shared.render(
        .init(kind: .mermaid(dark: false), source: source))
      let screen = transcriptScreen(
        MermaidBlockView(source: source).environment(\.colorScheme, .light).environment(
          \.markdownBlockIsOpen, true))
      defer { screen.close() }
      try await letTasksRun(screen)
      #expect(try screen.shows(source))
      #expect(try !screen.shows("Diagram"))
    }

    @Test("A disabled diagram keeps its source and cannot open its preview")
    func disabled() async throws {
      let source = "graph TD; Input-->Result"
      _ = try await RichBlockRenderer.shared.render(
        .init(kind: .mermaid(dark: true), source: source))
      let screen = transcriptScreen(
        MermaidBlockView(source: source).environment(\.colorScheme, .dark).disabled(true),
        width: 260)
      defer { screen.close() }
      let buttons = screen.allViews.compactMap { $0 as? MacPressButton }
      #expect(buttons.count == 4)
      #expect(buttons.allSatisfy { !$0.isEnabled && !$0.accessibilityPerformPress() })
      #expect(screen.window.attachedSheet == nil)
    }
  }
#endif
