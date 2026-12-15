import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct QuestionReplyBody {
  let source: String
  func makeView(in context: NativeViewContext) -> NativeView {
    MessageMarkdown(text: source, fillsWidth: false).makeView(in: context).named("question-reply")
  }
}

struct QuestionReplyQuoteLine {
  let line: String
  func makeView(in context: NativeViewContext) -> NativeView {
    contentLabel(
      line, font: .systemFont(ofSize: context.typeRamp.questionQuote), color: .secondaryText,
      selectable: true
    ).named("question-reply-quote")
  }
}
