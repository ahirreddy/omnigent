import Foundation

nonisolated extension TypeRamp {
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
}
