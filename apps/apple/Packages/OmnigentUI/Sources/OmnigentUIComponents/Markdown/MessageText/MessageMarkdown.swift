import OmnigentPlatform

struct MessageMarkdown {
  let text: String
  var isStreaming = false
  var fillsWidth = true
  var linkedText: LinkedChatText?

  func makeView(in context: NativeViewContext) -> NativeView {
    MarkdownView(text, isStreaming: isStreaming, linkedText: linkedText)
      .makeView(in: context.setting(\.markdownFillsWidth, fillsWidth))
  }
}
