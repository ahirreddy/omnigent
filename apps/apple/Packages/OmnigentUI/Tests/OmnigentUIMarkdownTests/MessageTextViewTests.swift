import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("A message's TextKit view", .serialized)
  struct MessageTextViewTests {
    private static let long = String(
      repeating: "Words that wrap across the column when it narrows. ", count: 12)

    @Test("Each width lays the text out once; a narrower one is taller")
    func layoutPerWidth() {
      let view = MessageTextContentView(document: MessageTextFixture.document(Self.long))
      let wide = view.fittingSize(for: 600, fillsWidth: true)
      #expect(view.layoutPasses == 1)
      #expect(view.fittingSize(for: 600, fillsWidth: true) == wide)
      #expect(view.layoutPasses == 1, "the same width reads the kept size")
      let narrow = view.fittingSize(for: 300, fillsWidth: true)
      #expect(view.layoutPasses == 2)
      #expect(narrow.height > wide.height)
      #expect(wide.width == 600)
      #expect(view.fittingSize(for: 600, fillsWidth: true) == wide)
      #expect(view.layoutPasses == 2, "a width measured before keeps its size")
      #expect(view.fittingSize(for: 0, fillsWidth: true).width == 0, "a minimum lays out nothing")
      #expect(view.layoutPasses == 2)
    }

    @Test("A bubble hugs short text, and keeps its layout at the narrower width")
    func hugging() {
      let view = MessageTextContentView(document: MessageTextFixture.document("Short"))
      let size = view.fittingSize(for: 500, fillsWidth: false)
      #expect(size.width > 10 && size.width < 100, "\(size)")
      view.frame = CGRect(origin: .zero, size: size)
      view.layoutSubtreeIfNeeded()
      #expect(view.layoutPasses == 1, "the measured layout fits the hugged width")
      let code = MessageTextContentView(document: MessageTextFixture.document("```\nx\n```"))
      #expect(code.fittingSize(for: 500, fillsWidth: false).width == 500, "code spans the bubble")
    }

    @Test("A row shown again gets its laid-out view back instead of a new one")
    func viewsComeBack() throws {
      let document = MessageTextFixture.document(Self.long)
      let first = MessageTextHostView()
      first.show(document, fillsWidth: true) { _ in }
      let made = MessageTextViews.shared.made
      let content = try #require(first.content)
      _ = first.fittingSize(for: 500)
      first.releaseContent()
      #expect(first.content == nil)
      let second = MessageTextHostView()
      second.show(document, fillsWidth: true) { _ in }
      #expect(second.content === content)
      #expect(MessageTextViews.shared.made == made)
      _ = second.fittingSize(for: 500)
      #expect(content.layoutPasses == 1, "nothing typeset again")
      let other = MessageTextHostView()
      other.show(document, fillsWidth: true) { _ in }
      #expect(other.content !== content, "a view shows in one row at a time")
      other.releaseContent()
      second.releaseContent()
    }

    @Test("A new look drops the old one's idle views and documents; another display's keeps them")
    func staleLooks() {
      let light = MessageTextFixture.style
      var darkEnvironment = NativeViewContext()
      darkEnvironment.colorScheme = .dark
      let dark = MessageTextStyle(environment: darkEnvironment, code: MessageCodeFont())
      var scaled = light
      scaled.scale = light.scale + 1
      func document(_ style: MessageTextStyle) -> MessageTextDocument {
        var builder = MessageTextBuilder(palette: MessageTextPalette(style))
        return builder.document(MarkdownParser.parse("Words"))
      }
      let views = MessageTextViews(limit: 8)
      views.checkIn(views.checkOut(document(light)))
      views.checkIn(views.checkOut(document(scaled)))
      #expect(views.idleCount == 2, "a window on another display looks the same")
      _ = views.checkOut(document(dark))
      #expect(views.idleCount == 0, "the old theme's views go")
      let documents = MessageTextDocuments(limit: 8)
      for style in [light, scaled, dark] {
        let key = MessageTextDocumentKey(text: "a", piece: 0, style: style, linked: [])
        _ = documents.document(for: key) { document(style) }
        #expect(documents.count == (style == dark ? 1 : style == light ? 1 : 2))
      }
    }

    @Test("Code blocks and quotes share a text run beside the selectable table")
    func layersAndControls() throws {
      let markdown = """
        Intro.

        ```swift
        let a = 1
        let b = 2
        ```

        > Quoted line

        | A | B |
        | --- | --- |
        | 1 | 2 |
        | 3 | 4 |
        """
      let screen = transcriptScreen(
        MessageMarkdown(text: markdown).makeView(in: .init()),
        width: 600, height: 700)
      defer { screen.close() }
      let content = try #require(MessageTextFixture.contentViews(in: screen).first)
      let layers = try #require(content.subviews.compactMap { $0 as? MessageTextLayersView }.first)
      let codeBlocks = layers.shapes.compactMap { shape -> CGRect? in
        if case .codeBlock(let rect) = shape { return rect }
        return nil
      }
      let ramp = MessageTextFixture.ramp
      let code = try #require(codeBlocks.first)
      let expected =
        MessageTextBuilder.codeHeaderHeight + 1 + 2 * MessageTextBuilder.codePadding
        + 2 * ramp.codeLineHeight
      #expect(abs(code.height - expected) < 1, "\(code.height) vs \(expected)")
      #expect(code.width == content.bounds.width)
      let fills = layers.shapes.compactMap { shape -> MessageTextShape.Fill? in
        if case .fill(_, let fill) = shape { return fill }
        return nil
      }
      #expect(fills.filter { $0 == .quoteBar }.count == 1)
      #expect(!fills.contains(.border) && !fills.contains(.hover))
      #expect(try screen.shows("A"))
      #expect(try screen.shows("4"))
      let header = try #require(content.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      #expect(abs(header.frame.minY - code.minY) < 0.5)
      try screen.click(header.copyButton)
      #expect(copiedText() == "let a = 1\nlet b = 2")
      #expect(header.copyButton.title == "Copied")
      #expect(!content.subviews.contains { $0 is MessageTableControlsView })
      #expect(content.frame.height >= code.maxY)
    }

    @Test("A link opens through the app on a click and shows the hand under the pointer")
    func links() throws {
      let address = "https://example.com/first"
      let hosted = LinkedTextScreen({ values in
        let message = MessageMarkdown(
          text: "Plain words, then [the site](\(address)), then more plain words.")
        return NativeStack(insets: .init(40), views: [message.makeView(in: values)])
      })
      defer { hosted.screen.close() }
      let content = try #require(MessageTextFixture.contentViews(in: hosted.screen).first)
      let link = try #require(content.linkRects.first)
      #expect(link.url.absoluteString == address)
      let text = content.textView
      #expect(text.isSelectable && !text.isEditable)
      #expect(text.enabledTextCheckingTypes == 0)
      let center = text.convert(
        CGPoint(x: link.rect.midX, y: link.rect.midY), to: hosted.screen.host)
      #expect(try hosted.openedByClicking(center) == [address])
      let beside = text.convert(
        CGPoint(x: link.rect.minX - 30, y: link.rect.midY), to: hosted.screen.host)
      #expect(try hosted.openedByClicking(beside).isEmpty)
      NSCursor.arrow.set()
      text.mouseMoved(with: try hosted.moved(to: beside))
      #expect(NSCursor.current != NSCursor.pointingHand)
      text.mouseMoved(with: try hosted.moved(to: center))
      #expect(NSCursor.current == NSCursor.pointingHand)
    }

    @Test("A rich message draws with TextKit, streaming or settled, chosen or by default")
    func chooses() throws {
      let screen = transcriptScreen(
        { context in
          NativeStack(views: [
            MessageMarkdown(text: "Settled").makeView(in: context),
            MessageMarkdown(text: "Streaming", isStreaming: true).makeView(in: context),
            MarkdownView("Default").makeView(in: context),
            MessageMarkdown(text: "Plain").makeView(
              in: context.setting(\.markdownOutputRendering, .plain)),
          ])
        }, width: 400, height: 300)
      defer { screen.close() }
      let texts = MessageTextFixture.contentViews(in: screen).map(\.textView.string)
      #expect(texts == ["Settled", "Streaming", "Default", "Plain"])
    }
  }
#else
  import UIKit

  @MainActor
  @Suite("A live UIKit Markdown run")
  struct MobileMessageRunTests {
    @Test("The quote, rule and inline expression follow the laid-out lines across widths")
    func decorationGeometry() throws {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 18)).image { renderer in
        renderer.fill(CGRect(x: 0, y: 0, width: 20, height: 18))
      }
      let math = RenderedRichBlock(
        image: try #require(image.cgImage), scale: 1, size: image.size, baseline: 14)
      let markdown =
        "> A quoted sentence with enough words to wrap on a narrow screen.\n\n---\n\nArea \\(x^2\\)"
      let block = MessageTextBlocksView(
        source: nil, blocks: MarkdownParser.parse(markdown), linked: [], math: ["x^2": math],
        code: MessageCodeFont(), fillsWidth: true)
      let view = block.makeView(in: .init())
      func layout(width: CGFloat) throws -> (CGFloat, CGFloat) {
        view.frame.size = view.contentSizeThatFits(width: width)
        view.layoutIfNeeded()
        view.control.layoutIfNeeded()
        let layers = try #require(
          view.control.subviews.compactMap { $0 as? MessageTextLayersView }.first)
        #expect(!layers.isUserInteractionEnabled && layers.accessibilityElementsHidden)
        try #require(layers.shapes.count == 3)
        guard case .fill(let bar, .quoteBar) = layers.shapes[0],
          case .fill(let rule, .separator) = layers.shapes[1],
          case .image(_, let formula) = layers.shapes[2]
        else {
          Issue.record("Missing quote, separator or formula")
          return (0, 0)
        }
        #expect(bar.width == MessageTextMetrics.quoteBarWidth)
        #expect(rule.width == width && rule.minY >= bar.maxY)
        #expect(formula.minY > rule.maxY && formula.size == image.size)
        #expect(layers.bounds.contains(formula))
        return (bar.height, formula.minY)
      }
      let wide = try layout(width: 600)
      let narrow = try layout(width: 160)
      #expect(narrow.0 > wide.0 && narrow.1 > wide.1)
      let text = try #require(
        view.control.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      text.selectedRange = NSRange(location: 0, length: text.attributedText.length)
      #expect(text.copiedText.contains("Area x²"))
    }

    @Test("A streaming update keeps the selection in a completed paragraph")
    func selectedPrefix() throws {
      func block(_ tail: String) -> MessageTextBlocksView {
        MessageTextBlocksView(
          source: nil, blocks: MarkdownParser.parse("Select this.\n\n" + tail), linked: [],
          code: MessageCodeFont(), fillsWidth: true, isStreaming: true, lastBlockIsOpen: true)
      }
      let view = block("Next").makeView(in: .init())
      let initial = view.contentSizeThatFits(width: 180)
      let text = try #require(
        view.control.subviews.compactMap { $0 as? MessageTextSelectionView }.first)
      text.selectedRange = NSRange(location: 0, length: 6)
      view.apply(block(String(repeating: "More words ", count: 20)), in: .init())
      #expect(view.contentSizeThatFits(width: 180).height > initial.height)
      #expect(text.copiedText == "Select")
      view.control.releaseContent()
      #expect(text.text.isEmpty)
      #expect(view.control.fittingSize(for: 180) == nil)
    }
  }
#endif

/// The transcript settings a launch with nothing chosen gets, on the Mac, iPhone and iPad.
@Suite("Transcript launch defaults")
struct TranscriptLaunchDefaultsTests {
  @MainActor
  @Test("Chat defaults to TextKit and rasterized text runs")
  func launchDefaults() throws {
    #expect(NativeViewContext().markdownOutputRendering == .rich)
    let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    try #require(arguments[MessageTextSurface.key] == nil, "the run chose a text surface")
    #expect(MessageTextSurface(defaults: Self.defaults([:])) == .raster)
    #expect(
      MessageTextSurface(defaults: Self.defaults([MessageTextSurface.key: "textkit"]))
        == .textKit)
  }

  private static func defaults(_ values: [String: String]) -> UserDefaults {
    let suite = "message-text-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defaults.removePersistentDomain(forName: suite)
    for (key, value) in values { defaults.set(value, forKey: key) }
    return defaults
  }
}
