import PhotosUI
public import SwiftUI
import UniformTypeIdentifiers

/// The composer for the window's transcript style: ``CLIComposer`` or ``ComposerView``. It reads
/// the draft itself, so typing re-renders the composer and not the screen around it, and tells
/// the screen only when the draft gains or loses text (what Send and ⌘Return depend on).
struct TranscriptComposer: View {
  let draft: ComposerDraft
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let hasTextChanged: @MainActor (Bool) -> Void
  @Environment(\.transcriptAppearance) private var appearance

  var body: some View {
    let text = draft.binding
    Group {
      if appearance.isCLI {
        CLIComposer(draft: text, state: state, actions: actions, focusRequest: focusRequest)
      } else {
        ComposerView(draft: text, state: state, actions: actions, focusRequest: focusRequest)
      }
    }
    .onChange(of: ComposerDraftText.hasText(text.wrappedValue), initial: true) { _, hasText in
      hasTextChanged(hasText)
    }
  }
}

/// What the screen needs to know about the draft's text.
nonisolated enum ComposerDraftText {
  /// The draft has something to send besides whitespace.
  static func hasText(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

/// The CLI composer: a full-width band with a `›` prompt and a dim placeholder, then a status
/// line (model and effort · directory · branch, task indicators and warnings on the right). Only
/// the presentation differs from ``ComposerView``: it shares the keys (``ComposerKeyboard``), the
/// send rules, command output, completions and pickers (``ComposerSuggestions``,
/// ``View/composerPickerRequests(state:actions:)``). Queued messages, delivery problems, command
/// output, completions, attachments, `@` mentions and the connection row keep their native views.
/// The touch bar's controls (``ComposerControlParts``: Add with photos, files and paste, Mic,
/// Stop and Send) sit at the band's trailing edge: always on touch, in the thumb zone, and on
/// hover or focus on the Mac. Touch never mentions Esc.
public struct CLIComposer: View {
  @Binding private var draft: String
  private let state: ComposerViewState
  private let actions: ComposerActions
  private let focusRequest: Int

  @State private var pasted = ComposerPasteReferences()
  @State private var isImporting = false
  @State private var isPickingPhotos = false
  @State private var isExpanded = false
  @State private var photoItems: [PhotosPickerItem] = []
  @State private var isHovered = false
  @State private var attachmentError: String?
  @State private var dismissedCompletionsDraft: String?
  @State private var highlightedCompletion = 0
  @State private var recall = PromptRecall()
  @State private var showsWarnings = false
  @FocusState private var isFocused: Bool
  @Environment(\.cliPalette) private var palette
  @Environment(\.commandReturnOwner) private var commandReturnOwner
  @Environment(\.composerLayoutStyle) private var layout
  private let size = CLIFontSize()

  /// Creates the composer.
  /// - Parameters:
  ///   - draft: The draft, owned by the host.
  ///   - state: What to render.
  ///   - actions: Host actions.
  ///   - focusRequest: Increment to focus the editor.
  public init(
    draft: Binding<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0
  ) {
    _draft = draft
    self.state = state
    self.actions = actions
    self.focusRequest = focusRequest
  }

  /// Whether the field's text runs as a shell command.
  private var shellHint: ComposerShellHint? {
    actions.extras.shellHint.map { $0(draft) } ?? state.shellHint
  }

  private var rules: ComposerSendRules {
    // A refused shell command holds sending here too.
    ComposerSendRules(
      state: state.withShellHint(shellHint), draft: draft,
      canQueue: actions.extras.queueDraft != nil, layout: layout)
  }

  private var isEditable: Bool { state.availability.reason == nil }

  private var completions: ComposerCompletions {
    .offered(draft: draft, dismissed: dismissedCompletionsDraft, state: state)
  }

  /// The chat composer's keys; the CLI's status line shows the approval mode, so no HUD.
  private var keyboard: ComposerKeyboard {
    ComposerKeyboard(
      state: state, actions: actions, rules: rules, completions: completions,
      commandReturnOwner: commandReturnOwner, draft: $draft,
      dismissedCompletionsDraft: $dismissedCompletionsDraft, highlighted: $highlightedCompletion,
      recall: $recall, modeHUD: .constant(nil), perform: perform)
  }

  private var showsControls: Bool {
    layout == .touch || isHovered || isFocused
  }

  /// The composer.
  public var body: some View {
    if layout == .touch, state.isReadOnly {
      ReadOnlyComposerBar(
        reason: state.availability.reason, isCLI: true, fork: actions.extras.forkToContinue)
    } else {
      composer
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: Theme.Spacing.small) {
        DeliveryBanner(
          delivery: state.delivery, acknowledge: actions.acknowledgeUncertainDelivery,
          dismiss: actions.dismissDeliveryError,
          restore: state.offersUnsentMessage ? actions.extras.restoreUnsent : nil)
        if let attachmentError {
          ErrorBanner(
            message: attachmentError, dismiss: { self.attachmentError = nil },
            identifier: "composer-attachment-error")
        }
        if !state.designRequests.isEmpty {
          DesignRequestStrip(rows: state.designRequests, actions: actions.extras.designRequests)
        }
        HarnessInputStatus(state: state, actions: actions.extras)
        if !state.queue.isEmpty {
          QueueStrip(
            queue: state.queue, isRunning: state.isRunning, canSteer: state.canSteer,
            actions: actions.extras)
        }
        ComposerSuggestions(
          state: state, actions: actions, draft: draft, dismissedDraft: dismissedCompletionsDraft,
          highlighted: highlightedCompletion, attachFolder: { keyboard.attach($0) },
          apply: { keyboard.apply($0) })
        if state.isReadOnly, let fork = actions.extras.forkToContinue {
          ForkToContinueButton(action: fork)
        }
        ComposerDraftAccessories(state: state, actions: actions)
      }
      .transcriptColumn()
      .padding(.bottom, Theme.Spacing.small)
      band(rules: rules)
      CLIStatusLine(
        state: state, actions: actions, warnings: warnings, showsWarnings: $showsWarnings
      )
      .transcriptColumn()
      .padding(.vertical, layout == .touch ? Theme.Spacing.extraSmall : Theme.Spacing.small)
      connectionRow
    }
    .countsRenders("composer")
    .dropDestination(for: URL.self, isEnabled: canAttach) { urls, _ in
      add(urls.map { ComposerAttachmentInput.file(url: $0) })
    }
    .modifier(
      ComposerAttachmentPickers(
        isImporting: $isImporting, isPickingPhotos: $isPickingPhotos, photoItems: $photoItems,
        loaded: apply)
    )
    #if os(macOS)
      .onPasteCommand(of: [.fileURL, .image]) { providers in
        Task { await loadProviders(providers) }
      }
    #endif
    .readingPostureFocus($isFocused, focusRequest: focusRequest)
    .composerPickerRequests(state: state, actions: actions)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer")
  }

  private func band(rules: ComposerSendRules) -> some View {
    // Touch centers the text on the 44 pt control row; on the Mac, Add sits on the first line.
    HStack(alignment: layout == .touch ? .center : .top, spacing: Theme.Spacing.small) {
      editor(rules: rules)
      if showsControls { controls(rules: rules) }
    }
    .transcriptColumn()
    .padding(
      .vertical, layout == .touch ? ComposerBarMetrics.outerPadding : CLIMetrics.bandPadding
    )
    .background(palette.composerBand.color)
    .onHover { isHovered = $0 }
  }

  /// The text view's own insets, so the measuring copy and the placeholder line up with it.
  #if os(macOS)
    private static let inset = EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 5)
  #else
    private static let inset = EdgeInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
  #endif

  private func textEditor(isShell: Bool) -> some View {
    TintedTextEditor(
      text: $draft,
      source: ComposerTokenSource(
        commands: state.slashCommands, isShell: isShell,
        mentions: state.mentions
          + pasted.names(in: state.attachments, target: actions.extras.pasteTarget)),
      textColor: palette.userText.color,
      arrow: {
        keyboard.handleArrow($0.key, modifiers: $0.modifiers, atBoundary: $1, editor: pasted)
      }
    )
    .cliFont()
    .foregroundStyle(palette.userText.color)
    .scrollContentBackground(.hidden)
    .textEditorStyle(.plain)
    .accessibilityIdentifier("composer-input")
  }

  private func editor(rules: ComposerSendRules) -> some View {
    let inset = Self.inset
    let lines = layout == .touch ? ComposerBarMetrics.maxLines : 8
    return EditorHeightLayout(
      minHeight: size.line + inset.top + inset.bottom,
      maxHeight: size.line * CGFloat(lines) + inset.top + inset.bottom
    ) {
      Text(verbatim: EditorHeightLayout.measurementText(for: draft))
        .cliFont()
        .lineLimit(lines + 1)
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hidden()
      textEditor(isShell: rules.state.shellHint != nil)
    }
    .overlay(alignment: .topLeading) {
      if draft.isEmpty {
        Text(rules.placeholder)
          .cliFont()
          .foregroundStyle(palette.placeholder.color)
          .padding(inset)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
    // The text, not the text view's inset, sits on the column, with the prompt before it.
    .cliMarker(
      Text(verbatim: "\u{203A}").foregroundStyle(palette.prompt.color)
        .padding(.top, inset.top).padding(.leading, inset.leading)
    )
    .padding(.leading, -inset.leading)
    .focused($isFocused)
    .locksEditor(unless: isEditable, focus: $isFocused)
    .imagePaste(
      isActive: isFocused, state: state, actions: actions, references: pasted,
      paste: { providers in Task { await loadProviders(providers) } }
    )
    .deletesLastMention(draft: draft, state: state, actions: actions)
    .shiftTabKey(isActive: isFocused) { keyboard.cycleApprovalMode() }
    .onKeyPress(.return, phases: .down) { press in keyboard.handleReturn(press.modifiers) }
    .onKeyPress(keys: ComposerKeyboard.tabKeys, phases: .down) { press in
      keyboard.handleTab(press.key, modifiers: press.modifiers)
    }
    .onKeyPress(.escape, phases: .down) { _ in keyboard.handleEscape() }
    .onChange(of: draft) {
      if highlightedCompletion != 0 { highlightedCompletion = 0 }
      if recall.offset != nil, !recall.isBrowsing(draft) { recall = PromptRecall() }
    }
    .accessibilityLabel("Message")
    .accessibilityHint(
      isEditable
        ? (layout == .touch ? "Send sends" : "Return sends") : (state.availability.reason ?? ""))
  }

  /// The band's controls. Touch has Add (files, photos, paste), the Full access warning, Mic,
  /// then Send or Stop. The Mac has Add alone, no taller than a line of the text: Return sends
  /// and Esc stops, as in a terminal.
  private func controls(rules: ComposerSendRules) -> some View {
    let parts = ComposerControlParts(
      state: state, actions: actions, rules: rules,
      hasDraft: rules.hasContent,
      isEditable: isEditable,
      canAttach: canAttach, layout: layout,
      isImporting: $isImporting, isPickingPhotos: $isPickingPhotos, isExpanded: $isExpanded,
      loadProviders: { providers in Task { await loadProviders(providers) } }, perform: perform)
    return HStack(spacing: Theme.Spacing.tiny) {
      if layout == .touch {
        parts.collapsedLeading
        parts.collapsedTrailing
      } else {
        parts.collapsedLeading
          .imageScale(.small)
          .frame(height: size.line)
      }
    }
    .foregroundStyle(palette.userText.color)
    .transition(.opacity)
  }

  private var canAttach: Bool {
    isEditable && state.acceptsAttachments && actions.addAttachments != nil
  }

  /// Problems the status line counts, for its warnings popover.
  private var warnings: [String] {
    var warnings: [String] = []
    if let reason = state.availability.reason { warnings.append(reason) }
    if let reason = state.context?.unavailableReason { warnings.append(reason) }
    if let error = state.configuration?.errorMessage { warnings.append(error) }
    if case .failed(let message) = state.delivery { warnings.append(message) }
    for attachment in state.attachments {
      if let message = attachment.state.failureMessage {
        warnings.append("\(attachment.title): \(message)")
      }
    }
    if let attachmentError { warnings.append(attachmentError) }
    return warnings
  }

  private func perform(_ intent: ComposerSendIntent) {
    if actions.perform(intent, rules: rules) { dismissedCompletionsDraft = nil }
  }

}

extension CLIComposer {
  private func add(_ inputs: [ComposerAttachmentInput]) {
    guard !inputs.isEmpty, let addAttachments = actions.addAttachments else { return }
    addAttachments(inputs)
  }

  private func apply(_ result: AttachmentLoading.Result) {
    add(result.inputs)
    if !result.failures.isEmpty { attachmentError = result.failures.joined(separator: "\n") }
  }

  private func loadProviders(_ providers: [NSItemProvider]) async {
    guard canAttach else {
      attachmentError = AttachmentLoading.unavailable(state.availability.reason)
      return
    }
    apply(await pasted.load(providers, target: actions.extras.pasteTarget, state: state))
  }
}

extension CLIComposer {
  @ViewBuilder private var connectionRow: some View {
    if let connection = state.connection {
      ConnectionNoticeRow(notice: connection, reconnect: actions.extras.reconnect)
        .transcriptColumn()
        .padding(.bottom, Theme.Spacing.small)
    } else if let notice = state.liveness, notice.liveness.isUnreachable {
      SessionLivenessRow(notice: notice, actions: actions.extras.liveness)
        .transcriptColumn()
        .padding(.bottom, Theme.Spacing.small)
    }
  }
}
