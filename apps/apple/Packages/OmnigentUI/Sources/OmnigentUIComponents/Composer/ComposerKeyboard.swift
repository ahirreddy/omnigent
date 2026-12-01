import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// The composer editor's own keys; they act only while it has focus.
///
/// - Completions: Up and Down move the highlight, Return and Tab apply it, Esc dismisses. A
///   Command-Return still sends.
/// - Return sends (or queues), as ``ComposerSendRules`` says; ⌥⌘Return does the other. ⌘Return
///   (⇧⌘Return with "Send with Command-Return") also sends every queued message now.
/// - ⇧Tab cycles the approval mode.
/// - Up in an empty field first pulls back the newest queued message, then walks earlier
///   prompts; Down walks back.
/// - Esc closes the completions, then a command's output; only then does it stop the running
///   turn.
struct ComposerKeyboard {
  let state: ComposerViewState
  let actions: ComposerActions
  let rules: ComposerSendRules
  let completions: ComposerCompletions
  let commandReturnOwner: CommandReturnOwner?
  @Binding var draft: String
  @Binding var dismissedCompletionsDraft: String?
  @Binding var highlighted: Int
  @Binding var recall: PromptRecall
  @Binding var modeHUD: ApprovalModeOption?
  let perform: (ComposerSendIntent) -> Void

  /// The alternate send chord, including when Command-Return is the primary chord.
  private func isSendAll(_ modifiers: EventModifiers) -> Bool {
    let chord: EventModifiers = state.submitWithCommandReturn ? [.command, .shift] : .command
    return modifiers == chord
  }

  /// Applies a completion: a command fills the field; a folder opens (`@folder/`); a file
  /// becomes a chip when the composer takes them (else `@path` stays in the text).
  func apply(_ item: ComposerCompletions.Item) {
    if item.isFolder {
      draft = completions.applying(item)
    } else {
      attach(item)
    }
  }

  /// Attaches a path row (a folder whole) as a chip; a command fills the field.
  func attach(_ item: ComposerCompletions.Item) {
    if let path = item.mentionPath, let attach = actions.extras.attachMention {
      draft = completions.removingToken()
      attach(path)
    } else {
      draft = completions.applying(item)
    }
  }

  func handleReturn(_ modifiers: EventModifiers) -> KeyPress.Result {
    if !modifiers.contains(.command), let item = completions.item(at: highlighted) {
      apply(item)
      return .handled
    }
    #if os(iOS)
      // Touch keyboards always insert a newline, as on the web; hardware keyboards use ⌘Return.
      if !modifiers.contains(.command) { return .ignored }
    #endif
    // A pending request's Approve owns Command-Return while there is nothing to send.
    if modifiers == .command, commandReturnOwner == .approve { return .ignored }
    if modifiers.contains(.command), modifiers.contains(.option) {
      if let alternative = rules.alternative {
        perform(alternative)
      } else if state.isRunning, rules.intent == .queue {
        perform(.queue)
      } else {
        return .ignored
      }
      return .handled
    }
    if isSendAll(modifiers), state.isRunning, rules.intent != .send {
      return alternateWhileRunning()
    }
    if modifiers.contains(.shift) || modifiers.contains(.option) { return .ignored }
    if state.submitWithCommandReturn, !modifiers.contains(.command) { return .ignored }
    perform(rules.intent)
    return .handled
  }

  private func alternateWhileRunning() -> KeyPress.Result {
    let hasDraft = rules.hasContent
    if hasDraft, state.prefersSteer || !state.canSteer {
      guard actions.extras.queueDraft != nil else { return .ignored }
      perform(.queue)
      return .handled
    }
    guard state.canSteer else { return .handled }
    if !state.queue.isEmpty, let sendAll = actions.extras.history.sendAllQueued {
      if hasDraft {
        guard rules.blockedReason(for: .queue) == nil, let queueDraft = actions.extras.queueDraft
        else { return .handled }
        queueDraft()
      }
      sendAll()
    } else if hasDraft {
      perform(.steer)
    }
    return .handled
  }

  /// What a keyboard sends for Shift-Tab: the backtab character, not a tab with Shift held.
  static let backtab = KeyEquivalent("\u{19}")
  /// The keys ``handleTab(_:)`` answers.
  static let tabKeys: Set<KeyEquivalent> = [.tab, backtab]

  /// Shift-Tab: moves to the next approval mode and says which.
  /// - Returns: Whether there was a mode to move to.
  func cycleApprovalMode() -> Bool {
    guard let modes = state.approvalModes, let next = modes.next,
      let select = actions.extras.selectApprovalMode
    else { return false }
    select(next)
    modeHUD = next
    AccessibilityNotification.Announcement(
      "Approval mode \(next.label)\(next.detail.map { ", \($0)" } ?? "")"
    ).post()
    return true
  }

  func handleTab(_ key: KeyEquivalent, modifiers: EventModifiers) -> KeyPress.Result {
    let isShiftTab = key == Self.backtab || modifiers.contains(.shift)
    if isShiftTab, cycleApprovalMode() { return .handled }
    if !isShiftTab, let item = completions.item(at: highlighted) {
      attach(item)
      return .handled
    }
    return .ignored
  }

  /// Esc closes a `/btw` answer first, then the completions, the `/mcp` panel (clearing its
  /// draft, as the web's menu does) and a command's output (`/help`); only then does it stop the
  /// turn.
  /// Whether Escape has something to close or stop here, so a window around the composer
  /// leaves it the key (the floating New Agent panel).
  var claimsEscape: Bool {
    (state.quickAnswer != nil && actions.extras.dismissQuickAnswer != nil)
      || (state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft))
      || !completions.items.isEmpty
      || (state.commandNotice != nil && actions.extras.dismissCommandNotice != nil)
      || (state.isRunning && actions.interrupt != nil && !state.isStopping)
  }

  func handleEscape() -> KeyPress.Result {
    if state.quickAnswer != nil, let dismiss = actions.extras.dismissQuickAnswer {
      dismiss()
      return .handled
    }
    if state.mcpPanel != nil, McpServersPanelState.isRequested(by: draft) {
      draft = ""
      return .handled
    }
    if !completions.items.isEmpty {
      dismissedCompletionsDraft = draft
      return .handled
    }
    if state.commandNotice != nil, let dismiss = actions.extras.dismissCommandNotice {
      dismiss()
      return .handled
    }
    guard state.isRunning, let interrupt = actions.interrupt, !state.isStopping else {
      return .ignored
    }
    interrupt()
    return .handled
  }

  func handleArrow(
    _ key: KeyEquivalent, modifiers: EventModifiers, atBoundary: Bool,
    editor: ComposerPasteReferences
  )
    -> KeyPress.Result
  {
    #if os(macOS)
      guard editor.activeEditor?.hasMarkedText() != true else { return .ignored }
    #endif
    guard modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    let isUp = key == .upArrow
    if !completions.items.isEmpty {
      let count = completions.items.count
      highlighted = (highlighted + (isUp ? count - 1 : 1)) % count
      return .handled
    }
    guard atBoundary, !modifiers.contains(.shift),
      state.quotes.isEmpty || recall.isBrowsing(draft)
    else { return .ignored }
    return isUp ? recallOlder() : recallNewer()
  }

  private func recallOlder() -> KeyPress.Result {
    if !rules.hasContent, !recall.isBrowsing(draft),
      let queued = actions.extras.history.takeLastQueued?()
    {
      draft = queued
      return .handled
    }
    if let prompts = actions.extras.history.prompts?() {
      guard let older = recall.older(draft: draft, prompts: prompts) else { return .ignored }
      draft = older
      return .handled
    }
    guard draft.isEmpty, let previous = actions.extras.recallPrevious?() else { return .ignored }
    draft = previous
    return .handled
  }

  private func recallNewer() -> KeyPress.Result {
    guard let prompts = actions.extras.history.prompts?(),
      let newer = recall.newer(draft: draft, prompts: prompts)
    else { return .ignored }
    draft = newer
    return .handled
  }
}
