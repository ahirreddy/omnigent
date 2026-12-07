public import SwiftUI
import UniformTypeIdentifiers

/// The composer. On the Mac: the queue strip, then one pill (Add, a growing editor, Stop or
/// Send, Mic) over a row of plain controls (where it runs; model and effort, approval mode,
/// context ring). Touch keeps a context tray over a bar that opens into an action row. Return sends and Shift- or Option-Return inserts a newline (or
/// ⌘Return sends with the "Submit with ⌘ + Enter" setting). While the agent works, Send says
/// what it will do ("Send now · steer" or "Queued · after this turn"), ⌥⌘Return does the other,
/// and Stop stays available. ⇧Tab cycles the approval mode with a brief HUD. Esc closes the
/// completions first, then stops the turn; it only acts while the editor has focus. `/` and `@`
/// open completions; Up recalls the previous prompt. Attachments by drop, paste, photo picker or
/// file importer. Disabled and uncertain-delivery states show their reasons.
public struct ComposerView: View {
  @Binding private var draft: String
  private let state: ComposerViewState
  private let actions: ComposerActions
  private let focusRequest: Int
  private let showsContextDetails: Bool

  @State private var pasted = ComposerPasteReferences()
  @State private var isExpanded = false
  @State private var isImporting = false
  @State private var isPickingPhotos = false
  @State private var isDropTargeted = false
  @State private var attachmentError: String?
  @State private var modeHUD: ApprovalModeOption?
  @State private var completionCache = ComposerCompletionCache()
  @State private var dismissedCompletionsDraft: String?
  @State private var highlightedCompletion = 0
  @State private var recall = PromptRecall()
  @ComposerEditorFocus private var isFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var editorFontSize = Theme.Typography.proseSize
  @ScaledMetric(relativeTo: .body) private var editorLeading = Theme.Typography.leading
  @ScaledMetric(relativeTo: .body) private var editorLineHeight = Theme.Typography.editorLineHeight
  @Environment(\.commandReturnOwner) private var commandReturnOwner
  @Environment(\.usesPhonePortraitComposer) private var phonePortrait
  @Environment(\.composerLayoutStyle) private var layout
  @Environment(\.composerFillsWindow) private var fillsWindow

  /// Creates the composer.
  /// - Parameters:
  ///   - draft: The draft text, owned by the host (drafts survive navigation and fold changes).
  ///   - state: What to render.
  ///   - actions: Host actions.
  ///   - focusRequest: Increment to focus the editor (for example from a menu command).
  ///   - showsContextDetails: Open the execution-context details (playground captures).
  public init(
    draft: Binding<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0, showsContextDetails: Bool = false
  ) {
    _draft = draft
    self.state = state
    self.actions = actions
    self.focusRequest = focusRequest
    self.showsContextDetails = showsContextDetails
  }

  private var isEditable: Bool { state.isEditable }

  private var rules: ComposerSendRules {
    ComposerSendRules(
      state: state.withShellHint(shellHint), draft: draft,
      canQueue: actions.extras.queueDraft != nil, layout: layout)
  }

  /// Whether the field's text runs as a shell command, read as the composer draws.
  private var shellHint: ComposerShellHint? {
    actions.extras.shellHint.map { $0(draft) } ?? state.shellHint
  }

  /// What the draft's tints follow.
  private func tokens(isShell: Bool) -> ComposerTokenSource {
    ComposerTokenSource(
      commands: state.slashCommands, isShell: isShell,
      mentions: state.mentions
        + pasted.names(in: state.attachments, target: actions.extras.pasteTarget))
  }

  /// The touch bar at rest: one row until the user focuses it or there is something to send. A
  /// new session stays open: the agent and model are chosen before the first send.
  private func collapsed(using rules: ComposerSendRules) -> Bool {
    layout == .touch && state.purpose == .session && !isFocused && !isExpanded
      && !rules.hasContent
  }

  /// The context tray: whenever the bar is open (always on the Mac and on a new session), or
  /// when it warns that nothing can run there.
  private func showsTray(isCollapsed: Bool) -> Bool {
    guard state.tray != nil || state.context != nil else { return false }
    return !isCollapsed || state.context?.unavailableReason != nil
  }

  /// The composer.
  public var body: some View {
    if layout == .touch, state.isReadOnly {
      ReadOnlyComposerBar(reason: state.availability.reason, fork: actions.extras.forkToContinue)
    } else {
      composer
    }
  }

  private var composer: some View {
    let rules = self.rules
    let isCollapsed = collapsed(using: rules)
    let singleRow = isCollapsed && !phonePortrait
    let parts = controls(rules: rules)
    return VStack(alignment: .leading, spacing: Theme.Spacing.small) {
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
      if layout == .touch, showsTray(isCollapsed: isCollapsed) {
        ComposerTrayView(
          tray: state.tray ?? ComposerTray(), context: state.context, actions: actions.extras,
          showsContextDetails: showsContextDetails
        )
        .tint(.secondary)
      }
      ComposerSuggestions(
        state: state, actions: actions, draft: draft, dismissedDraft: dismissedCompletionsDraft,
        completions: completions, highlighted: highlightedCompletion,
        attachFolder: { keyboard.attach($0) },
        apply: { keyboard.apply($0) })
      VStack(alignment: .leading, spacing: singleRow || phonePortrait ? 0 : Theme.Spacing.small) {
        if let reason = state.availability.reason {
          HStack {
            Label(reason, systemImage: "lock")
              .font(.caption)
              .foregroundStyle(.secondary)
              .accessibilityIdentifier("composer-unavailable")
            if let fork = actions.extras.forkToContinue { ForkToContinueButton(action: fork) }
          }
          .padding(.horizontal, Theme.Spacing.small)
          .padding(.top, Theme.Spacing.extraSmall)
        }
        ComposerDraftAccessories(state: state, actions: actions)
        if layout == .card {
          ComposerPillLayout(spacing: Theme.Spacing.extraSmall) {
            ZStack { parts.pillLeading }.frame(height: ComposerPillMetrics.row)
            editor(rules: rules)
              .padding(.vertical, Theme.Spacing.small - Theme.Spacing.tiny)
              .frame(minHeight: ComposerPillMetrics.row)
            parts.pillTrailing.frame(height: ComposerPillMetrics.row)
          }
        } else {
          // The editor keeps one place in the tree whether the bar is collapsed or open, so
          // focusing it (which opens the bar) never recreates it.
          HStack(alignment: .center, spacing: Theme.Spacing.tiny) {
            if singleRow { parts.collapsedLeading }
            editor(rules: rules)
            if singleRow { parts.collapsedTrailing }
          }
          if !singleRow { parts }
        }
      }
      .padding(cardPadding(isCollapsed: singleRow))
      .modifier(
        ComposerCardSurface(
          layout: layout, isTargeted: isDropTargeted, isFocused: isFocused,
          fillsWindow: fillsWindow)
      )
      .overlay {
        // A shell command rings the card in the accent, as the web's composer does.
        if rules.state.shellHint != nil { ComposerShellRing() }
      }
      .overlay(alignment: .top) {
        if let modeHUD {
          ApprovalModeHUD(option: modeHUD)
            .offset(y: -Theme.Spacing.extraLarge)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
            .allowsHitTesting(false)
        }
      }
      .animation(reduceMotion ? nil : Theme.Motion.feedback, value: modeHUD)
      if let hint = rules.state.shellHint {
        ComposerShellHintRow(hint: hint)
      }
      if layout == .card {
        // In a window of its own the footer sits apart, as the web panel's.
        if fillsWindow { Divider() }
        ComposerFooter(
          state: state, actions: actions, isEditable: isEditable,
          showsContextDetails: showsContextDetails)
      }
      if let connection = state.connection {
        ConnectionNoticeRow(notice: connection, reconnect: actions.extras.reconnect)
      } else if let liveness = state.liveness {
        SessionLivenessRow(notice: liveness, actions: actions.extras.liveness)
      }
    }
    .padding(.vertical, layout == .touch ? ComposerBarMetrics.outerPadding : Theme.Spacing.medium)
    .countsRenders("composer")
    .readingColumn()
    .dropDestination(for: URL.self, isEnabled: canAttach) { urls, _ in
      add(urls.map { ComposerAttachmentInput.file(url: $0) })
    }
    .modifier(DropTargetTracking(isTargeted: $isDropTargeted))
    .modifier(
      ComposerAttachmentPickers(
        isImporting: $isImporting, isPickingPhotos: $isPickingPhotos,
        loaded: apply)
    )
    #if os(macOS)
      .onPasteCommand(of: [.fileURL, .image]) { providers in
        Task { await loadProviders(providers) }
      }
    #endif
    .readingPostureFocus($isFocused.binding, focusRequest: focusRequest)
    .preference(key: ComposerClaimsEscape.self, value: keyboard(rules: rules).claimsEscape)
    .task(id: modeHUD) { await clearHUD() }
    .composerPickerRequests(state: state, actions: actions)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("composer")
  }

  private var canAttach: Bool {
    isEditable && state.acceptsAttachments && actions.addAttachments != nil
  }

  // MARK: Editor

  private func editor(rules: ComposerSendRules) -> some View {
    let source = tokens(isShell: rules.state.shellHint != nil)
    return ComposerDraftInput(
      draft: $draft, source: source, focus: $isFocused, pasted: pasted,
      state: state, actions: actions, keyboard: { keyboard }, placeholder: rules.placeholder,
      minLines: isExpanded ? 10 : (fillsWindow ? 3 : 1),
      maxLines: isExpanded ? 28 : (layout == .touch ? ComposerBarMetrics.maxLines : 8),
      style: ComposerDraftStyle(
        fontSize: editorFontSize, leading: editorLeading, lineHeight: editorLineHeight),
      expansion: $isExpanded
    )
    .locksEditor(unless: isEditable, focus: $isFocused.binding)
    .imagePaste(
      isActive: isFocused, state: state, actions: actions, references: pasted,
      paste: { providers in Task { await loadProviders(providers) } }
    )
    .onChange(of: draft) {
      if highlightedCompletion != 0 { highlightedCompletion = 0 }
      if recall.offset != nil, !recall.isBrowsing(draft) { recall = PromptRecall() }
    }
    .accessibilityLabel("Message")
    .accessibilityAction(named: isExpanded ? "Collapse Editor" : "Expand Editor") {
      isExpanded.toggle()
    }
    .accessibilityHint(
      isEditable
        ? (state.submitWithCommandReturn ? "Command-Return sends" : "Return sends")
        : (state.availability.reason ?? "")
    )
  }

  /// Sends now (idle or steering) or queues, as `intent` says.
  private func perform(_ intent: ComposerSendIntent) {
    if actions.perform(intent, rules: rules) { dismissedCompletionsDraft = nil }
  }

  // MARK: Attachment loading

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

extension ComposerView {
  // MARK: Keys

  /// The editor's keys over the current draft, completions and send rules.
  private var keyboard: ComposerKeyboard { keyboard(rules: rules) }

  private func keyboard(rules: ComposerSendRules) -> ComposerKeyboard {
    ComposerKeyboard(
      state: state, actions: actions, rules: rules, completions: completions,
      commandReturnOwner: commandReturnOwner, draft: $draft,
      dismissedCompletionsDraft: $dismissedCompletionsDraft, highlighted: $highlightedCompletion,
      recall: $recall, modeHUD: $modeHUD, perform: perform)
  }

  /// Hides the ⇧Tab HUD after a moment; a newer switch restarts the wait.
  private func clearHUD() async {
    guard modeHUD != nil else { return }
    do {
      try await Task.sleep(for: Theme.Timing.pause(.seconds(1.6)))
    } catch {
      // Cancelled by a newer switch, which shows its own HUD.
      return
    }
    modeHUD = nil
  }
}

extension ComposerView {
  // MARK: Toolbar

  /// The controls around the editor, for the open row and the collapsed bar.
  private func controls(rules: ComposerSendRules) -> ComposerControlParts {
    ComposerControlParts(
      state: state, actions: actions, rules: rules,
      hasDraft: rules.hasContent,
      isEditable: isEditable,
      canAttach: canAttach, layout: layout,
      isImporting: $isImporting, isPickingPhotos: $isPickingPhotos, isExpanded: $isExpanded,
      loadProviders: { providers in Task { await loadProviders(providers) } }, perform: perform,
      pillDictate: startSystemDictation, showsSendChord: fillsWindow)
  }

  /// Focuses the editor, then starts the Mac's dictation in it; touch dictates through speech
  /// recognition into the draft.
  private func startSystemDictation() {
    #if os(iOS)
      let base = draft
      Task {
        let problem = await SpeechDictation.shared.toggle { words in
          draft = SpeechDictation.appending(words, to: base)
        }
        if let problem { attachmentError = problem }
      }
    #else
      isFocused = true
      Task { @MainActor in
        await Task.yield()
        if !SystemDictation.start() {
          attachmentError =
            "Dictation is unavailable. Turn it on in System Settings \u{203A} Keyboard."
        }
      }
    #endif
  }
}

extension ComposerView {
  // MARK: Layout and completions

  private func cardPadding(isCollapsed: Bool) -> EdgeInsets {
    switch layout {
    case .card:
      EdgeInsets(
        top: ComposerPillMetrics.padding, leading: ComposerPillMetrics.padding,
        bottom: ComposerPillMetrics.padding, trailing: ComposerPillMetrics.padding)
    case .touch where isCollapsed:
      EdgeInsets(
        top: ComposerBarMetrics.collapsedVerticalPadding,
        leading: ComposerBarMetrics.collapsedHorizontalPadding,
        bottom: ComposerBarMetrics.collapsedVerticalPadding,
        trailing: ComposerBarMetrics.collapsedHorizontalPadding)
    case .touch: ComposerBarMetrics.openPadding
    }
  }

  private var completions: ComposerCompletions {
    .offered(
      draft: draft, dismissed: dismissedCompletionsDraft, state: state, cache: completionCache)
  }
}

/// Whether a composer inside answers Escape itself (its completion list is open, or a turn can
/// stop), for a window that otherwise closes on Escape.
public struct ComposerClaimsEscape: PreferenceKey {
  /// No composer claims it.
  public static let defaultValue = false

  /// Any composer that claims it.
  public static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}
