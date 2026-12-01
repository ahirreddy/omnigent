import SwiftUI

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
struct ComposerSuggestions: View {
  let state: ComposerViewState
  let actions: ComposerActions
  let draft: String
  let dismissedDraft: String?
  let completions: ComposerCompletions
  let highlighted: Int
  /// Attaches an `@` folder row whole.
  var attachFolder: ((ComposerCompletions.Item) -> Void)?
  let apply: (ComposerCompletions.Item) -> Void

  var body: some View {
    if let answer = state.quickAnswer {
      QuickAnswerView(answer: answer, dismiss: actions.extras.dismissQuickAnswer)
    }
    if let notice = state.commandNotice {
      CommandNoticeView(text: notice, dismiss: actions.extras.dismissCommandNotice)
    }
    if let panel = state.mcpPanel, McpServersPanelState.isRequested(by: draft) {
      McpServersPanel(state: panel, actions: actions.extras.mcp)
    } else if !completions.items.isEmpty {
      CompletionList(
        items: completions.items, note: ComposerCompletions.note(draft: draft, state: state),
        highlighted: highlighted, mentionFolder: completions.mentionFolder,
        attachFolder: attachFolder, pick: apply)
    } else if let note = ComposerCompletions.failedMentionNote(
      draft: draft, dismissed: dismissedDraft, state: state)
    {
      CompletionList(items: [], note: note) { _ in }
    }
  }
}

/// What goes with the draft, over the editor in both styles: attached files, `@` paths and
/// quote blocks.
struct ComposerDraftAccessories: View {
  @Environment(\.undoManager) private var undoManager
  let state: ComposerViewState
  let actions: ComposerActions

  var body: some View {
    if !state.attachments.isEmpty {
      DraftAttachmentStrip(
        attachments: state.attachments, remove: actions.removeAttachment,
        retry: actions.retryAttachment)
    }
    if !state.mentions.isEmpty {
      if let remove = actions.extras.removeMentionWithUndo {
        MentionChips(paths: state.mentions) { remove($0, undoManager) }
      } else {
        MentionChips(paths: state.mentions, remove: actions.extras.removeMention)
      }
    }
    if !state.reviewComments.isEmpty {
      ComposerReviewChips(
        comments: state.reviewComments, open: actions.extras.openReviewComment,
        delete: actions.extras.deleteReviewComment)
    }
    if !state.quotes.isEmpty {
      QuoteBlocks(
        quotes: state.quotes, actions: actions.extras.quotes,
        isEnabled: state.availability.reason == nil)
    }
  }
}

/// Opens the pickers a command or menu asks for: `/permissions`'s approval-mode choice and
/// Choose Model (Control-Shift-M), which SwiftUI menus cannot open from code.
private struct ComposerPickerRequests: ViewModifier {
  let state: ComposerViewState
  let actions: ComposerActions
  @State private var showsApprovalPicker = false
  @State private var showsModelPicker = false

  func body(content: Content) -> some View {
    content
      .modifier(
        ApprovalModePicker(
          modes: state.approvalModes, request: state.approvalPickerRequest,
          isPresented: $showsApprovalPicker, select: actions.extras.selectApprovalMode)
      )
      .modifier(
        ModelPicker(
          configuration: state.configuration, request: state.modelPickerRequest,
          isPresented: $showsModelPicker, select: actions.selectModel)
      )
  }
}

extension View {
  /// Answers the composer's picker requests (approval mode, model) in either style.
  func composerPickerRequests(state: ComposerViewState, actions: ComposerActions) -> some View {
    modifier(ComposerPickerRequests(state: state, actions: actions))
  }
}

extension View {
  /// With an empty editor, Backspace removes the nearest tagged file ahead of it.
  func deletesLastMention(draft: String, state: ComposerViewState, actions: ComposerActions)
    -> some View
  {
    modifier(DeleteLastMention(draft: draft, state: state, actions: actions))
  }
}

private struct DeleteLastMention: ViewModifier {
  let draft: String
  let state: ComposerViewState
  let actions: ComposerActions
  @Environment(\.undoManager) private var undoManager

  func body(content: Content) -> some View {
    content.onKeyPress(.delete, phases: .down) { key in
      actions.deleteLastMention(
        draft: draft, state: state, modifiers: key.modifiers, undoManager: undoManager)
    }
  }
}

extension ComposerActions {
  func deleteLastMention(
    draft: String, state: ComposerViewState, modifiers: EventModifiers, undoManager: UndoManager?
  ) -> KeyPress.Result {
    guard modifiers.isEmpty, state.availability.reason == nil, draft.isEmpty,
      let path = state.mentions.last, let remove = extras.removeMentionWithUndo
    else { return .ignored }
    remove(path, undoManager)
    return .handled
  }
}
