import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A `/btw` side question and its answer (the web's "Claude Quick Answer" overlay).
nonisolated public struct ComposerQuickAnswer: Hashable, Sendable {
  /// The question.
  public var question: String
  /// The answer, as Markdown.
  public var answer: String
  /// The terminal cut the answer short.
  public var isTruncated: Bool

  /// Creates an answer.
  /// - Parameters:
  ///   - question: The question.
  ///   - answer: The answer.
  ///   - isTruncated: Cut short.
  public init(question: String, answer: String, isTruncated: Bool = false) {
    self.question = question
    self.answer = answer
    self.isTruncated = isTruncated
  }
}

/// The `/btw` answer over the composer, never in the transcript: the question, the answer, and
/// a close button (Esc on the Mac). Sending waits until it is closed, as on the web.
struct QuickAnswerView {
  let answer: ComposerQuickAnswer
  let dismiss: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    header.append(contentIcon("bubble.left.and.text.bubble.right", size: 14, color: .primaryText))
    header.append(
      contentLabel("Claude Quick Answer", font: context.font(.callout, weight: .semibold)), share: 1
    )
    if let dismiss {
      header.append(
        ContentAction("Close", symbol: "xmark", iconOnly: true, in: context, action: dismiss)
          .named("quick-answer-close"))
    }
    card.append(header)
    card.append(context.formDetail("Question"))
    card.append(contentLabel(answer.question, font: context.font(.body), selectable: true))
    card.append(context.formDetail("Answer"))
    card.append(SideAnswerMarkdown(answer: answer.answer).makeView(in: context))
    if answer.isTruncated { card.append(context.formDetail("Answer was truncated")) }
    if context.composerLayoutStyle != .touch {
      card.append(context.formDetail("Press Esc to close"))
    }
    return card.named("quick-answer")
  }
}
