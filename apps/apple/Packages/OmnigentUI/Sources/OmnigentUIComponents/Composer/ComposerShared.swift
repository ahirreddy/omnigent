import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What both transcript styles' composers (``ComposerView`` and ``CLIComposer``) share, so the
/// CLI style changes presentation only: completions, command output, picker requests, sending.

extension ComposerCompletions {
  /// The completions offered for `draft`; none once Esc dismissed them for this exact draft.
  static func offered(
    draft: String, dismissed: String?, state: ComposerViewState,
    cache: ComposerCompletionCache? = nil
  ) -> Self {
    // The `/mcp` panel takes the completions' place, so Return can't apply a hidden row.
    let showsMcpPanel = state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft)
    let hidden = draft == dismissed || showsMcpPanel
    let commands = hidden ? [] : state.slashCommands
    let mentions = hidden ? [] : state.mentionCandidates
    if let cache { return cache.result(draft: draft, commands: commands, mentions: mentions) }
    return Self(draft: draft, commands: commands, mentions: mentions)
  }

  /// A mention's note under its rows, or the skills note under commands.
  static func note(draft: String, state: ComposerViewState) -> String? {
    isTypingMention(draft) ? state.mentionsNote : state.slashCommandsNote
  }

  /// Why a mention being typed has no rows: the search failed.
  static func failedMentionNote(draft: String, dismissed: String?, state: ComposerViewState)
    -> String?
  {
    guard draft != dismissed, isTypingMention(draft) else { return nil }
    return state.mentionsNote
  }
}

extension ComposerActions {
  /// Sends now (idle or steering) or queues, as `intent` says.
  /// - Returns: Whether anything was sent; `false` while `rules` block the intent.
  @MainActor @discardableResult
  func perform(_ intent: ComposerSendIntent, rules: ComposerSendRules) -> Bool {
    guard rules.blockedReason(for: intent) == nil else { return false }
    if intent != .send, extras.submitToHarness?(intent) == true { return true }
    if intent == .queue, let queueDraft = extras.queueDraft {
      queueDraft()
    } else {
      send()
    }
    return true
  }
}

/// Over the editor in both styles: a local command's output (`/help`, `/context`), then the
/// `/mcp` panel, the `/` and `@` completions, or why a mention search found nothing.
struct ComposerSuggestions {
  let state: ComposerViewState
  let actions: ComposerActions
  let draft: String
  let dismissedDraft: String?
  let completions: ComposerCompletions
  let highlighted: Int
  /// Attaches an `@` folder row whole.
  var attachFolder: ((ComposerCompletions.Item) -> Void)?
  let apply: (ComposerCompletions.Item) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SuggestionList(frame: .zero)
    view.refresh(self, in: context)
    return view
  }
}

final class SuggestionList: NativeSlot {
  private let answer = NativeSlot(frame: .zero)
  private let notice = NativeSlot(frame: .zero)
  private let choices = NativeSlot(frame: .zero)
  private var showsServers = false
  private var currentAnswer: ComposerQuickAnswer?
  private var currentNotice: String?
  private var dismissAnswer: (@MainActor () -> Void)?
  private var dismissNotice: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [answer, notice, choices])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshChoices(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let state = next.state
    if let panel = state.mcpPanel, McpServersPanelState.isRequested(by: next.draft) {
      let model = McpServersPanel(state: panel, actions: next.actions.extras.mcp)
      if showsServers, let existing = choices.content {
        model.update(existing, in: context)
      } else {
        choices.content = model.makeView(in: context)
      }
      showsServers = true
    } else {
      let items = next.completions.items
      let note =
        items.isEmpty
        ? ComposerCompletions.failedMentionNote(
          draft: next.draft, dismissed: next.dismissedDraft, state: state)
        : ComposerCompletions.note(draft: next.draft, state: state)
      if !items.isEmpty || note != nil {
        let list = CompletionList(
          items: items, note: note, highlighted: next.highlighted,
          mentionFolder: next.completions.mentionFolder, attachFolder: next.attachFolder,
          pick: next.apply)
        if !showsServers, let existing = choices.content {
          list.update(existing, in: context)
        } else {
          choices.content = list.makeView(in: context)
        }
      } else {
        choices.content = nil
      }
      showsServers = false
    }
  }

  func refresh(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let state = next.state
    let extras = next.actions.extras
    if currentAnswer != state.quickAnswer
      || (dismissAnswer == nil) != (extras.dismissQuickAnswer == nil)
    {
      currentAnswer = state.quickAnswer
      answer.content = currentAnswer.map { value in
        var close: (@MainActor () -> Void)?
        if extras.dismissQuickAnswer != nil { close = { [weak self] in self?.dismissAnswer?() } }
        return QuickAnswerView(answer: value, dismiss: close).makeView(in: context)
      }
    }
    dismissAnswer = extras.dismissQuickAnswer
    if currentNotice != state.commandNotice
      || (dismissNotice == nil) != (extras.dismissCommandNotice == nil)
    {
      currentNotice = state.commandNotice
      notice.content = currentNotice.map { value in
        var close: (@MainActor () -> Void)?
        if extras.dismissCommandNotice != nil { close = { [weak self] in self?.dismissNotice?() } }
        return CommandNoticeView(text: value, dismiss: close).makeView(in: context)
      }
    }
    dismissNotice = extras.dismissCommandNotice
    refreshChoices(next, in: context)
    syncVisibility([answer, notice, choices])
  }
}

extension NativeSlot {
  func syncVisibility(_ regions: [NativeSlot]) {
    var visible = false
    var changed = false
    for region in regions {
      let hidden = region.content == nil
      if hidden != region.isHidden {
        region.isHidden = hidden
        changed = true
      }
      if !hidden { visible = true }
    }
    if visible == isHidden {
      isHidden = !visible
      changed = true
    }
    if changed { invalidateMeasurement() }
  }
}

struct ComposerDraftAccessories {
  let state: ComposerViewState
  let actions: ComposerActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = DraftAccessories(frame: .zero)
    view.refresh(self, in: context)
    return view
  }
}

final class DraftAccessories: NativeSlot {
  private let attachments = NativeSlot(frame: .zero)
  private let mentions = NativeSlot(frame: .zero)
  private let reviews = NativeSlot(frame: .zero)
  private let quotes = NativeSlot(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(
      spacing: Theme.Spacing.small, views: [attachments, mentions, reviews, quotes])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func refresh(_ next: ComposerDraftAccessories, in context: NativeViewContext) {
    let state = next.state
    let actions = next.actions
    if state.attachments.isEmpty {
      attachments.content = nil
    } else {
      attachments.mount(
        DraftAttachmentStrip(
          attachments: state.attachments, remove: actions.removeAttachment,
          retry: actions.retryAttachment), in: context)
    }
    if state.mentions.isEmpty {
      mentions.content = nil
    } else {
      var remove = actions.extras.removeMention
      if let withUndo = actions.extras.removeMentionWithUndo {
        remove = { [weak self] path in withUndo(path, self?.undoManager) }
      }
      mentions.content = MentionChips(paths: state.mentions, remove: remove).makeView(in: context)
    }
    reviews.content =
      state.reviewComments.isEmpty
      ? nil
      : ComposerReviewChips(
        comments: state.reviewComments,
        open: actions.extras.openReviewComment, delete: actions.extras.deleteReviewComment
      ).makeView(in: context)
    if state.quotes.isEmpty {
      quotes.content = nil
    } else {
      let blocks = QuoteBlocks(
        quotes: state.quotes, actions: actions.extras.quotes,
        isEnabled: state.availability.reason == nil)
      if let current = quotes.content {
        blocks.update(current, in: context)
      } else {
        quotes.content = blocks.makeView(in: context)
      }
    }
    syncVisibility([attachments, mentions, reviews, quotes])
  }
}

extension ComposerActions {
  func deleteLastMention(
    draft: String, state: ComposerViewState, modifiers: ShortcutModifiers, undoManager: UndoManager?
  ) -> ShortcutResult {
    guard modifiers.isEmpty, state.availability.reason == nil, draft.isEmpty,
      let path = state.mentions.last, let remove = extras.removeMentionWithUndo
    else { return .ignored }
    remove(path, undoManager)
    return .handled
  }
}
