import SwiftUI

/// The transcript's Markdown typography, scaled from the user's reading size.
nonisolated struct TypeRamp: Hashable, Sendable {
  /// Body prose, in points.
  var body: CGFloat
  /// Native text measurement and drawing use the same accessibility weight.
  var usesBoldText = false
  var usesCompactLeading = false

  /// The chat heading sizes in body ems, H1 through H6.
  private static let headingScales: [CGFloat] = [1.65, 1.4, 1.2, 1.05, 1, 1]
  /// Code, inline and in blocks, as a multiple of the body.
  static let codeScale: CGFloat = 0.875
  /// The gap between paragraphs and other blocks.
  static let paragraphSpacing: CGFloat = 16
  /// The gap between list items: a list reads as one block, tighter than paragraphs.
  static let listSpacing: CGFloat = 4
  /// Code and quoted-question line heights snap to the platform's grid.
  #if os(macOS)
    static let grid: CGFloat = 2
  #else
    static let grid: CGFloat = 4
  #endif

  /// The platform's body size before Dynamic Type.
  #if os(macOS)
    static let defaultBody: CGFloat = 14
  #else
    static let defaultBody: CGFloat = 17
  #endif

  /// A heading's size for `level` (1 is the largest).
  func heading(_ level: Int) -> CGFloat {
    let scale = Self.headingScales[min(max(level, 1), Self.headingScales.count) - 1]
    return body * scale
  }

  /// Code size: smaller than prose, so inline code never outgrows its line or a code block.
  var code: CGFloat { body * Self.codeScale }

  /// Chat body line height, including wrapped lines.
  var bodyLineHeight: CGFloat { body * (usesCompactLeading ? 1.4 : 1.6) }

  func headingLineHeight(_ level: Int) -> CGFloat { heading(level) * 1.35 }

  /// Code blocks keep their own platform rhythm.
  var codeLineHeight: CGFloat {
    #if os(macOS)
      Self.snapped(code * 1.6)
    #else
      Self.snapped(code * 1.5)
    #endif
  }

  /// Collapses adjacent heading margins. The outer edges of a message have no heading margin.
  func spacing(above block: MarkdownBlock, after previous: MarkdownBlock?) -> CGFloat {
    guard let previous else { return 0 }
    if case .paragraph(let text) = previous, text.isQuestionReplyQuote {
      return Self.questionQuoteBelow
    }
    if case .heading(let level, _) = block {
      return heading(level) * 1.6
    }
    if case .heading(let level, _) = previous { return heading(level) * 0.6 }
    return usesCompactLeading ? body * 0.8 : Self.paragraphSpacing
  }

  /// `text` with its inline code spans set in the monospaced face at `size`.
  func sizingCode(in text: AttributedString, size: CGFloat) -> AttributedString {
    var sized = text
    for run in text.runs {
      guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { continue }
      let weight: Font.Weight = intent.contains(.stronglyEmphasized) ? .semibold : .regular
      sized[run.range].swiftUI.font = .system(size: size, weight: weight, design: .monospaced)
    }
    return sized
  }

  /// `value` on the nearest grid line, at least one grid step.
  static func snapped(_ value: CGFloat) -> CGFloat {
    max(grid, (value / grid).rounded() * grid)
  }
}

extension EnvironmentValues {
  /// The reading type ramp for the prose below. Set by ``SwiftUICore/View/readingProseStyle()``.
  @Entry var typeRamp = TypeRamp(body: TypeRamp.defaultBody)
}

/// Editable prose (the composer): its own size with the editor's leading.
struct ProseStyle: ViewModifier {
  @ScaledMetric(relativeTo: .body) private var size = Theme.Typography.proseSize
  @ScaledMetric(relativeTo: .body) private var leading = Theme.Typography.leading

  func body(content: Content) -> some View {
    content.font(.system(size: size)).lineSpacing(leading)
  }
}

/// Transcript prose at the chat text size and its proportional line height.
struct ReadingProseStyle: ViewModifier {
  /// Dynamic Type's scale for body text, as a percentage.
  @ScaledMetric(relativeTo: .body) private var dynamicTypePercent: CGFloat = 100
  @Environment(\.transcriptAppearance) private var appearance
  @Environment(\.hasDeviceHinge) private var hasHinge

  func body(content: Content) -> some View {
    let ramp = TypeRamp(
      body: CGFloat(appearance.chatFontSize) * dynamicTypePercent / 100,
      usesCompactLeading: hasHinge)
    content
      .font(.system(size: ramp.body))
      .lineHeight(.exact(points: ramp.bodyLineHeight))
      .environment(\.typeRamp, ramp)
  }
}

struct ComposerChip: ViewModifier {
  @Environment(\.usesPhonePortraitComposer) private var phonePortrait

  func body(content: Content) -> some View {
    content
      .font(Theme.Typography.label)
      .padding(.horizontal, Theme.Spacing.extraSmall)
      .frame(minWidth: Theme.Control.target, minHeight: Theme.Control.target)
      .background {
        if phonePortrait { Capsule().inset(by: Theme.Spacing.extraSmall).fill(.quaternary) }
      }
      .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
      .hoverHighlight()
  }
}

extension View {
  /// The transcript, dock and composer share their outside edges: the configured
  /// ``TranscriptContentWidth`` (a reading column by default).
  func readingColumn() -> some View { transcriptColumn() }
  /// Editable prose at the body size (the composer).
  func proseStyle() -> some View { modifier(ProseStyle()) }
  /// Transcript prose from the ``TypeRamp``, which it also publishes for headings and code.
  func readingProseStyle() -> some View { modifier(ReadingProseStyle()) }
  func composerChip() -> some View { modifier(ComposerChip()) }
}
