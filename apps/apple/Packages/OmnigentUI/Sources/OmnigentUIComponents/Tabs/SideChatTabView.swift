public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A side question opened from the transcript into its own tab.
nonisolated public struct SideChatTabState: Hashable, Sendable {
  /// Where the side chat stands.
  public enum Phase: Hashable, Sendable {
    /// The conversation is still loading.
    case loading
    /// The question and its answer.
    case loaded(question: String, answer: String?)
    /// The transcript no longer has the row.
    case unavailable
  }

  /// The question and answer, or why they are missing.
  public var phase: Phase
  /// The session the side chat belongs to.
  public var sessionTitle: String

  /// Creates the state.
  /// - Parameters:
  ///   - phase: The content.
  ///   - sessionTitle: The owning session's title.
  public init(phase: Phase, sessionTitle: String) {
    self.phase = phase
    self.sessionTitle = sessionTitle
  }
}

/// A side question and its answer as a page, with a way back to the conversation.
public struct SideChatTabView {
  private let state: SideChatTabState
  private let openConversation: @MainActor () -> Void

  /// Creates the view.
  /// - Parameters:
  ///   - state: The side chat.
  ///   - openConversation: Shows the owning conversation.
  public init(state: SideChatTabState, openConversation: @escaping @MainActor () -> Void) {
    self.state = state
    self.openConversation = openConversation
  }

  /// Creates the side question and answer page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SideChatSurface()
    update(view, in: context)
    return view
  }

  /// Refreshes the current question, answer and origin action.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SideChatSurface)?.show(state, in: context, open: openConversation)
  }
}

/// A read-only question and answer. Refreshing the tab keeps its scroll position.
private final class SideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let scroll = NativeScrollPane(content: NativeView())
  private var presentation: Presentation?
  private var open: (@MainActor () -> Void)?

  private struct Presentation: Equatable {
    let state: SideChatTabState
    let palette: NativeColor
    let font: NativeFont
    let dark: Bool
    let insets: ContentInsets
    let maximum: CGFloat
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(canvas)
    addSubview(scroll)
    identify("sidechat-tab")
  }

  func show(
    _ state: SideChatTabState, in context: NativeViewContext, open: @escaping @MainActor () -> Void
  ) {
    self.open = open
    canvas.configure(.canvas, in: context)
    let column = SideChatColumn(in: context, padding: Theme.Spacing.section)
    let next = Presentation(
      state: state, palette: context.controlAccent, font: context.font(.body),
      dark: context.isDark, insets: column.insets, maximum: column.maximum)
    guard presentation != next else { return }
    presentation = next
    _ = countsRenders("sidechat")
    let content: NativeView
    switch state.phase {
    case .loading:
      content = LoadingCaptionView(title: "Loading the side chat\u{2026}")
      scroll.centersShortContent = true
    case .unavailable:
      let stack = NativeStack(
        .vertical, spacing: Theme.Spacing.small, insets: .init(16), alignment: .center)
      stack.append(contentIcon(TabKind.sideChat.systemImage, size: 28))
      stack.append(
        contentLabel("Side Chat Unavailable", font: context.font(.title2, weight: .semibold)))
      stack.append(
        contentLabel(
          "This side question is no longer in the conversation's transcript.",
          font: context.font(.callout), color: .secondaryText))
      stack.append(ContentAction("Open Conversation", in: context) { [weak self] in self?.open?() })
      content = stack
      scroll.centersShortContent = true
    case .loaded(let question, let answer):
      content = column.wrap(
        answerView(state.sessionTitle, question: question, answer: answer, in: context))
      scroll.centersShortContent = false
    }
    scroll.replaceContent(content)
  }

  private func answerView(
    _ title: String, question: String, answer: String?, in context: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large, alignment: .start)
    let origin = ContentAction(
      "From \(title)", symbol: "arrow.turn.up.left", in: context
    ) { [weak self] in
      self?.open?()
    }
    origin.explain("Open the conversation")
    stack.append(origin.named("sidechat-tab-origin"))
    stack.append(
      contentLabel(question, font: context.font(.title2, weight: .semibold), selectable: true))
    if let answer {
      stack.append(SideAnswerMarkdown(answer: answer).makeView(in: context))
    } else {
      stack.append(contentLabel("No answer yet.", font: context.font(.body), color: .secondaryText))
    }
    return stack
  }
}

/// A folded display uses the conversation's own reading column.
struct SideChatColumn {
  let maximum: CGFloat
  let insets: ContentInsets

  init(in context: NativeViewContext, padding: CGFloat = 0) {
    if context.hasDeviceHinge {
      let gutter = TranscriptColumnInsets(layoutWidth: context.layoutWidth, hasHinge: true)
      maximum = context.transcriptAppearance.contentWidth.maxWidth
      insets = ContentInsets(
        top: padding, leading: gutter.leading, bottom: padding, trailing: gutter.trailing)
    } else {
      maximum = Theme.transcriptWidth
      insets = ContentInsets(padding)
    }
  }

  func wrap(_ content: NativeView) -> NativeView {
    ContentColumn(content, maximum: maximum, insets: insets)
  }
}
