import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Shared text, completion and command state for the chat and terminal-style composers.
final class ComposerEditing {
  var input: ComposerView
  var context: NativeViewContext
  let pasted = ComposerPasteReferences()
  let focus = ComposerEditorFocus()
  let expanded = NativeValue.local(false)
  let importing = NativeValue.local(false)
  let pickingPhotos = NativeValue.local(false)
  let attachmentError = NativeValue<String?>.local(nil)
  let mode = NativeValue<ApprovalModeOption?>.local(nil)
  let dismissed = NativeValue<String?>.local(nil)
  let highlighted = NativeValue.local(0)
  let recall = NativeValue.local(PromptRecall())
  let warningsShown = NativeValue.local(false)
  let hovering = NativeValue.local(false)
  private let completionCache = ComposerCompletionCache()
  private var previousDraft: String?

  init(_ input: ComposerView, in context: NativeViewContext) {
    self.input = input
    self.context = context
  }

  private var state: ComposerViewState { input.state }
  private var actions: ComposerActions { input.actions }
  private var draft: String { input.draft.value }
  var isEditable: Bool { state.isEditable && !state.isReadOnly && context.isEnabled }

  var canAttach: Bool {
    isEditable && state.acceptsAttachments && actions.addAttachments != nil
  }

  struct Edit: Equatable {
    let draft: String
    let expanded: Bool
    let focused: Bool
    let hovered: Bool
    let listening: Bool
    let highlighted: Int
    let dismissed: String?
    let pastedNames: [String]
    let shell: ComposerShellHint?
    let mode: ApprovalModeOption?
    let error: String?
  }

  func read() -> Edit {
    #if os(iOS)
      let listening = SpeechDictation.shared.isListening
    #else
      let listening = false
    #endif
    let text = draft
    return Edit(
      draft: text, expanded: expanded.value, focused: focus.binding.value,
      hovered: input.isCLI && hovering.value, listening: listening,
      highlighted: highlighted.value, dismissed: dismissed.value,
      pastedNames: pasted.names(in: state.attachments, target: actions.extras.pasteTarget),
      shell: actions.extras.shellHint.map { $0(text) } ?? state.shellHint,
      mode: mode.value, error: attachmentError.value)
  }

  func sync(_ edit: Edit) {
    guard previousDraft != edit.draft else { return }
    previousDraft = edit.draft
    if highlighted.value != 0 { highlighted.value = 0 }
    if recall.value.offset != nil, !recall.value.isBrowsing(edit.draft) {
      recall.value = PromptRecall()
    }
  }

  func rules(_ edit: Edit) -> ComposerSendRules {
    ComposerSendRules(
      state: state.withShellHint(edit.shell), draft: edit.draft,
      canQueue: actions.extras.queueDraft != nil, layout: context.composerLayoutStyle)
  }

  private var completions: ComposerCompletions {
    .offered(draft: draft, dismissed: dismissed.value, state: state, cache: completionCache)
  }

  var keyboard: ComposerKeyboard { keyboard(rules: rules(read())) }

  /// Rendering already resolved any live shell hint. A later key press reads it afresh.
  func keyboard(rules: ComposerSendRules) -> ComposerKeyboard {
    ComposerKeyboard(
      state: state, actions: actions, rules: rules, completions: completions,
      commandReturnOwner: context.commandReturnOwner, draft: input.draft,
      dismissedCompletionsDraft: dismissed, highlighted: highlighted, recall: recall,
      modeHUD: input.isCLI ? .constant(nil) : mode, perform: perform)
  }

  var suggestions: ComposerSuggestions {
    ComposerSuggestions(
      state: state, actions: actions, draft: draft, dismissedDraft: dismissed.value,
      completions: completions, highlighted: highlighted.value,
      attachFolder: { self.keyboard.attach($0) }, apply: { self.keyboard.apply($0) })
  }

  func controls(_ rules: ComposerSendRules) -> ComposerControlParts {
    ComposerControlParts(
      state: state, actions: actions, rules: rules,
      hasDraft: rules.hasContent, isEditable: isEditable, canAttach: canAttach,
      layout: context.composerLayoutStyle, isImporting: importing, isPickingPhotos: pickingPhotos,
      isExpanded: expanded, loadProviders: load, perform: perform, pillDictate: dictate,
      showsSendChord: context.composerFillsWindow)
  }

  func editor(_ edit: Edit, rules: ComposerSendRules) -> ComposerDraftInput.Editor {
    let cli = input.isCLI
    let source = ComposerTokenSource(
      commands: state.slashCommands, isShell: edit.shell != nil,
      mentions: state.mentions + edit.pastedNames)
    let touchLines = context.usesCompactHeightComposer ? 2 : ComposerBarMetrics.maxLines
    let maxLines = context.composerLayoutStyle == .touch ? touchLines : 8
    return ComposerDraftInput(
      draft: input.draft, source: source, focus: focus.binding, pasted: pasted, state: state,
      actions: actions, keyboard: { self.keyboard }, prompts: rules.prompts,
      minLines: edit.expanded ? 10 : (context.composerFillsWindow && !cli ? 3 : 1),
      maxLines: edit.expanded ? 28 : maxLines, style: typography, expansion: expanded,
      pasteProviders: load
    ).editor()
  }

  private var typography: ComposerDraftStyle {
    if input.isCLI {
      let size = CLIFontSize(context)
      let palette = context.cliPalette
      return ComposerDraftStyle(
        fontSize: size.points, leading: size.lineSpacing, lineHeight: size.line,
        cli: .init(text: palette.userText, placeholder: palette.placeholder))
    }
    return ComposerDraftStyle(
      fontSize: Theme.Typography.proseSize * context.bodyScale,
      leading: Theme.Typography.leading * context.bodyScale,
      lineHeight: Theme.Typography.editorLineHeight * context.bodyScale)
  }

  func perform(_ intent: ComposerSendIntent) {
    if actions.perform(intent, rules: rules(read())) { dismissed.value = nil }
  }

  func apply(_ result: AttachmentLoading.Result) {
    if !result.inputs.isEmpty { actions.addAttachments?(result.inputs) }
    if !result.failures.isEmpty { attachmentError.value = result.failures.joined(separator: "\n") }
  }

  private func load(_ providers: [NSItemProvider]) {
    guard canAttach else {
      attachmentError.value = AttachmentLoading.unavailable(state.availability.reason)
      return
    }
    let target = actions.extras.pasteTarget
    let state = state
    Task { [weak self, pasted] in
      let result = await pasted.load(providers, target: target, state: state)
      guard let self, target?.owner == self.actions.extras.pasteTarget?.owner else { return }
      self.apply(result)
    }
  }

  func dictate() {
    guard isEditable else { return }
    #if os(iOS)
      let base = draft
      let binding = input.draft
      Task { [weak self] in
        let problem = await SpeechDictation.shared.toggle { words in
          binding.value = SpeechDictation.appending(words, to: base)
        }
        if let problem { self?.attachmentError.value = problem }
      }
    #else
      focus.binding.value = true
      Task { @MainActor [weak self] in
        await Task.yield()
        if !SystemDictation.start() {
          self?.attachmentError.value =
            "Dictation is unavailable. Turn it on in System Settings › Keyboard."
        }
      }
    #endif
  }

  var warnings: [String] {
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
    if let error = attachmentError.value { warnings.append(error) }
    return warnings
  }

}
