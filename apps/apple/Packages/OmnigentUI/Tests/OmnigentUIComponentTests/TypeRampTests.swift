import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Suite("Type ramp and transcript rhythm")
struct TypeRampTests {
  nonisolated static let bodies: [CGFloat] = [12, 13, 15, 17, 19, 24, 31]

  @Test("chat headings follow all six web levels at the chosen reading size", arguments: bodies)
  func headings(body: CGFloat) {
    let ramp = TypeRamp(body: body)
    let scales: [CGFloat] = [1.65, 1.4, 1.2, 1.05, 1, 1]
    for (index, scale) in scales.enumerated() {
      let size = body * scale
      #expect(ramp.heading(index + 1) == size)
      #expect(ramp.headingLineHeight(index + 1) == size * 1.35)
    }
    #expect(ramp.heading(0) == ramp.heading(1))
    #expect(ramp.heading(7) == ramp.heading(6))
    #expect(ramp.bodyLineHeight == body * 1.6)
  }

  @Test("code follows the web Markdown ratio at every reading size", arguments: bodies)
  func code(body: CGFloat) {
    let ramp = TypeRamp(body: body)
    #expect(ramp.code == body * 0.875)
  }

  @Test(
    "Compact chat leading and paragraph spacing scale with the selected reading size",
    arguments: bodies)
  func compactLeading(body: CGFloat) {
    let ramp = TypeRamp(body: body, usesCompactLeading: true)
    let text = MarkdownBlock.paragraph(AttributedString("Text"))
    #expect(ramp.bodyLineHeight == body * 1.4)
    #expect(ramp.spacing(above: text, after: text) == body * 0.8)
  }

  @Test("the platform default keeps today's body size and line height")
  func platformDefault() {
    let ramp = TypeRamp(body: TypeRamp.defaultBody)
    #if os(macOS)
      #expect(ramp.body == 14)
      #expect(Theme.Typography.proseSize == 15, "the composer keeps its own size")
      #expect(ramp.code == 12.25)
    #else
      #expect(ramp.body == 17)
      #expect(ramp.code == 14.875)
    #endif
  }

  @Test(
    "heading margins use the heading's own em and collapse between adjacent headings",
    arguments: bodies)
  func headingRhythm(body: CGFloat) {
    let ramp = TypeRamp(body: body)
    let paragraph = MarkdownBlock.paragraph(AttributedString("Text"))
    let title = MarkdownBlock.heading(level: 1, text: AttributedString("Title"))
    let subtitle = MarkdownBlock.heading(level: 3, text: AttributedString("Subtitle"))
    #expect(ramp.spacing(above: title, after: nil) == 0)
    #expect(ramp.spacing(above: title, after: paragraph) == ramp.heading(1) * 1.6)
    #expect(ramp.spacing(above: subtitle, after: title) == ramp.heading(3) * 1.6)
    #expect(ramp.spacing(above: paragraph, after: subtitle) == ramp.heading(3) * 0.6)
    #expect(ramp.spacing(above: paragraph, after: paragraph) == TypeRamp.paragraphSpacing)
  }

  @Test("inline code takes the code size, keeping bold")
  func inlineCode() {
    var text = AttributedString("Run ")
    var code = AttributedString("make")
    code.inlinePresentationIntent = .code
    var bold = AttributedString("all")
    bold.inlinePresentationIntent = [.code, .stronglyEmphasized]
    text.append(code)
    text.append(bold)
    let palette = MessageTextPalette(
      MessageTextStyle(environment: .init(), code: MessageCodeFont()))
    let sized = MessageTextBuilder(palette: palette).inline(text, size: 15, color: .primaryText)
    func font(at index: Int) -> NativeFont? {
      unsafe sized.attribute(.font, at: index, effectiveRange: nil) as? NativeFont
    }
    let size = TypeRamp(body: 15).code
    #expect(font(at: 0)?.pointSize == 15)
    #expect(font(at: 4) == .monospacedSystemFont(ofSize: size, weight: .regular))
    #expect(font(at: 8) == .monospacedSystemFont(ofSize: size, weight: .semibold))
  }

  // MARK: Chat text size

  private func scratchDefaults() throws -> UserDefaults {
    let name = "type-ramp-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("the chat text size persists, reaches the appearance and is clamped")
  func chatFontSize() throws {
    let defaults = try scratchDefaults()
    let preferences = TranscriptPreferences(defaults: defaults)
    #expect(preferences.chatFontSize == TranscriptAppearance.defaultChatFontSize)
    preferences.chatFontSize = 19
    let reloaded = TranscriptPreferences(defaults: defaults)
    #expect(reloaded.chatFontSize == 19)
    #expect(reloaded.appearance().chatFontSize == 19)
    #expect(
      TranscriptAppearance(chatFontSize: 2).chatFontSize
        == TranscriptAppearance.chatFontSizes.lowerBound)
    #expect(
      TranscriptAppearance(chatFontSize: 80).chatFontSize
        == TranscriptAppearance.chatFontSizes.upperBound)
  }

  @Test("a malformed chat text size falls back and is reported")
  func malformedChatFontSize() throws {
    let defaults = try scratchDefaults()
    defaults.set("large", forKey: TranscriptPreferences.chatFontSizeKey)
    let preferences = TranscriptPreferences(defaults: defaults)
    #expect(preferences.chatFontSize == TranscriptAppearance.defaultChatFontSize)
    #expect(
      preferences.readErrors.map(\.description)
        == [ThemePreferences.ReadError.malformed(key: TranscriptPreferences.chatFontSizeKey)]
        .map(\.description))
  }
}

#if os(macOS)
  /// Measured layout: the rendered prose rhythm and the Mac action row's footprint.
  @Suite("Transcript rhythm, rendered", .serialized)
  @MainActor
  struct TranscriptRhythmRenderTests {
    /// The rendered height of `view` at `width`, in points.
    static func height(_ view: NSView, width: CGFloat = 600) throws -> CGFloat {
      let rendered = try RenderSupport.render(
        view, width: width, scheme: .light, layout: .regular)
      let scale = CGFloat(rendered.image.pixelsWide) / width
      return CGFloat(rendered.image.pixelsHigh) / scale
    }

    @Test("prose lines are the ramp's line height apart")
    func proseLineHeight() throws {
      let ramp = TypeRamp(body: TypeRamp.defaultBody)
      let one = try Self.height(
        MarkdownView("One line").makeView())
      let three = try Self.height(
        MarkdownView("One  \nTwo  \nThree").makeView())
      #expect(abs((three - one) - 2 * ramp.bodyLineHeight) < 1, "\(one) \(three)")
    }

    @Test("hidden Mac actions reserve no lane under an answer or a question")
    func noReservedLane() throws {
      let actions = ConversationActions(forkFrom: { _ in })
      let context = NativeViewContext().setting(\.conversationActions, actions)
      for role in [RowRole.assistant, .user] {
        let row = Row(id: "m1", role: role, text: "Done.", responseId: "resp_1")
        let message = try Self.height(
          MessageRowView(row: row, decoration: MessageDecoration())
            .makeView(in: context))
        let pinned = try Self.height(
          MessageRowView(row: row, decoration: MessageDecoration(showsActions: true))
            .makeView(in: context))
        // The row hangs into the transcript's gap: showing it changes nothing in the layout.
        #expect(message == pinned, "\(role): \(message) vs \(pinned)")
        // The gap to the next message: the message's spacing plus the row gap, at most 32 pt.
        let spacing = role == .user ? Theme.Spacing.extraSmall : Theme.Spacing.small
        #expect(spacing + Theme.Spacing.row <= 32)
      }
    }

    @Test("an answer, with or without its footer, sits at most 32 pt above the next question")
    func answerToQuestion() throws {
      let actions = ConversationActions(forkFrom: { _ in })
      let context = NativeViewContext().setting(\.conversationActions, actions)
      let answer = Row(id: "a1", role: .assistant, text: "Done.", responseId: "resp_1")
      let question = Row(id: "u1", role: .user, text: "Thanks", responseId: "turn_2")
      let questionOnly = try Self.height(
        MessageRowView(row: question, decoration: MessageDecoration()).makeView(in: context))
      let text = try Self.height(MarkdownView("Done.").makeView())
      let footer = try Self.height(WorkedForLabel(duration: 3, finished: nil).makeView(in: context))
      for workedFor in [nil, 3] as [TimeInterval?] {
        let decoration = MessageDecoration(showsActions: true, workedFor: workedFor)
        let pair = try Self.height(
          NativeStack(
            spacing: Theme.Spacing.row,
            views: [
              MessageRowView(row: answer, decoration: decoration).makeView(in: context),
              MessageRowView(row: question, decoration: MessageDecoration()).makeView(in: context),
            ]))
        // The answer's last visible line: its text, or the footer under it.
        let visible = workedFor == nil ? text : text + Theme.Spacing.small + footer
        let gap = pair - questionOnly - visible
        #expect(gap <= 32.5, "footer \(workedFor != nil): answer to question \(gap) pt")
      }
    }
  }
#endif
