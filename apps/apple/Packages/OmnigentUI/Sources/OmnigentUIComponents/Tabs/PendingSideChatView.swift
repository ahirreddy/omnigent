public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The side chat's words, shared by a new side chat and a started one (web `SideChatPane`).
nonisolated public enum SideChatCopy {
  /// The empty state's heading.
  public static let title = "Side chat"
  /// The empty state's line.
  public static let detail = "Ask a question here without affecting the main conversation."
  /// The composer's placeholder.
  public static let placeholder = "Ask a side question\u{2026}"
  /// The agent is taking long to start a side chat it was asked for.
  public static let stillStarting =
    "Still waiting for the agent to start the side chat. It opens here when it does."
}

/// A side chat with nothing in it yet: what it is for, under the side chat icon.
struct SideChatIntro {
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.section * 2), alignment: .center)
    stack.append(contentIcon(TabKind.sideChat.systemImage, size: 28))
    stack.append(contentLabel(SideChatCopy.title, font: context.font(.title2, weight: .semibold)))
    stack.append(
      contentLabel(SideChatCopy.detail, font: context.font(.callout), color: .secondaryText))
    return stack.named("sidechat-empty")
  }
}

struct SideChatAsked {
  let question: String
  var isLate = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium,
      insets: .init(
        horizontal: context.hasDeviceHinge ? 0 : Theme.Spacing.large, vertical: Theme.Spacing.large)
    )
    stack.append(
      MessageRowView(
        row: Row(id: "sidechat-asked", role: .user, text: question),
        decoration: MessageDecoration()
      ).makeView(in: context))
    stack.append(
      TurnStatusRow.make(
        glyph: TypingIndicator.makeView(in: context),
        label: contentLabel(
          isLate ? SideChatCopy.stillStarting : "Starting the side chat\u{2026}",
          font: context.font(.callout), color: .secondaryText)
      ).named("sidechat-starting"))
    return stack
  }
}

/// The model and effort a new side chat starts on, chosen in its composer before the first
/// message (web `SideChatSettings` on a pending tab).
public struct PendingSideChatSettings {
  /// The menus, from the session it forks, with the choice made here.
  public var configuration: ComposerConfiguration
  /// Choose a model (`nil` keeps the session's).
  public var selectModel: @MainActor (String?) -> Void
  /// Choose an effort (`nil` keeps the session's).
  public var selectEffort: @MainActor (String?) -> Void

  /// Creates the settings.
  /// - Parameters:
  ///   - configuration: The menus.
  ///   - selectModel: Choose a model.
  ///   - selectEffort: Choose an effort.
  public init(
    configuration: ComposerConfiguration, selectModel: @escaping @MainActor (String?) -> Void,
    selectEffort: @escaping @MainActor (String?) -> Void
  ) {
    self.configuration = configuration
    self.selectModel = selectModel
    self.selectEffort = selectEffort
  }
}

/// A new side chat before its first message: no session exists yet, so it has only a draft. The
/// first send creates the side chat (web pending side-chat tab).
public struct PendingSideChatView {
  @NativeValue private var draft: String
  private let parent: CreatingSession
  private let isStarting: Bool
  private let failure: String?
  private let asked: String?
  private let isLate: Bool
  private let send: @MainActor () -> Void
  private let dismissFailure: @MainActor () -> Void
  private let openParent: @MainActor (String) -> Void
  private let settings: PendingSideChatSettings?

  /// Creates the view.
  /// - Parameters:
  ///   - draft: The first message.
  ///   - parent: The session the side chat forks.
  ///   - isStarting: The side chat is being created.
  ///   - failure: Why creating it failed; the draft is kept.
  ///   - asked: The first message, once the session's own agent was asked to fork the side
  ///     chat for it and until it reports the fork.
  ///   - isLate: The agent is taking long to report that fork.
  ///   - send: Creates the side chat with the draft as its first message.
  ///   - dismissFailure: Hides the failure.
  ///   - openParent: Shows the parent's chat.
  ///   - settings: The model and effort it starts on; `nil` where the agent forks it itself.
  public init(
    draft: NativeValue<String>, parent: CreatingSession, isStarting: Bool, failure: String?,
    asked: String? = nil, isLate: Bool = false,
    send: @escaping @MainActor () -> Void, dismissFailure: @escaping @MainActor () -> Void,
    openParent: @escaping @MainActor (String) -> Void, settings: PendingSideChatSettings? = nil
  ) {
    _draft = draft
    self.parent = parent
    self.isStarting = isStarting
    self.failure = failure
    self.asked = asked
    self.isLate = isLate
    self.send = send
    self.dismissFailure = dismissFailure
    self.openParent = openParent
    self.settings = settings
  }

  /// Creates the first-message composer and its origin link.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = PendingSideChatSurface()
    update(page, in: context)
    return page
  }

  /// Updates delivery and model choices without replacing the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? PendingSideChatSurface else { return }
    let composer = TranscriptComposer(
      draft: ComposerDraft($draft), state: composerState,
      actions: ComposerActions(
        send: send, selectModel: settings?.selectModel, selectEffort: settings?.selectEffort,
        dismissDeliveryError: dismissFailure),
      focusRequest: 1, hasTextChanged: { _ in })
    page.show(
      origin: SessionOriginBar(relation: .sideChatOf, origin: parent, open: openParent),
      composer: composer, question: asked, late: isLate, in: context)
  }

  private var composerState: ComposerViewState {
    let delivery: DeliveryState =
      if isStarting { .sending } else if let failure { .failed(message: failure) } else { .idle }
    var state = ComposerViewState(
      delivery: delivery, acceptsAttachments: false, placeholder: SideChatCopy.placeholder)
    state.configuration = settings?.configuration
    return state
  }
}

private final class PendingSideChatSurface: NativeLayoutView {
  private let canvas = ThemeBackdrop(.canvas, in: .init())
  private let header = NativeSlot()
  private let composer = NativeSlot()
  private let scroll = NativeScrollPane(content: NativeView())
  private var scrollToQuestion = false
  private var question: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("sidechat-pending")
    addSubview(canvas)
    addSubview(header)
    addSubview(scroll)
    addSubview(composer)
  }

  func show(
    origin: SessionOriginBar, composer source: TranscriptComposer,
    question: String?, late: Bool, in context: NativeViewContext
  ) {
    canvas.configure(.canvas, in: context)
    header.content = origin.makeView(in: context)
    if let current = composer.content {
      source.update(current, in: context)
    } else {
      composer.content = source.makeView(in: context)
    }
    let column = SideChatColumn(in: context)
    if let question {
      let asked = SideChatAsked(question: question, isLate: late).makeView(in: context)
      scroll.replaceContent(column.wrap(asked))
      if self.question != question { scrollToQuestion = true }
    } else {
      scroll.replaceContent(column.wrap(SideChatIntro().makeView(in: context)))
    }
    self.question = question
    scroll.centersShortContent = question == nil
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    canvas.place(in: rect)
    let top = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    let bottom = min(rect.height - top, composer.contentSizeThatFits(width: rect.width).height)
    header.place(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: top))
    composer.place(
      in: CGRect(x: rect.minX, y: rect.maxY - bottom, width: rect.width, height: bottom))
    scroll.place(
      in: CGRect(
        x: rect.minX, y: rect.minY + top, width: rect.width, height: rect.height - top - bottom))
    if scrollToQuestion, !scroll.bounds.isEmpty {
      scrollToQuestion = false
      scroll.arrange(in: scroll.bounds)
      #if os(macOS)
        scroll.content.scrollToVisible(
          CGRect(x: 0, y: scroll.content.bounds.maxY - 1, width: 1, height: 1))
      #else
        let top = max(0, scroll.scrollView.contentSize.height - scroll.bounds.height)
        scroll.scrollView.setContentOffset(CGPoint(x: 0, y: top), animated: false)
      #endif
    }
  }
}
