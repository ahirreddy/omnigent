import Accessibility
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
enum ComposerEditorCommand: Equatable {
  case dictate(listening: Bool)
  case expand(expanded: Bool)
  typealias Spec = (
    id: String, title: String.LocalizationValue, symbol: String, hint: String.LocalizationValue,
    help: String.LocalizationValue, shortcut: AppShortcut
  )
  var spec: Spec {
    switch self {
    case .dictate(let listening):
      (
        "composer-mic", listening ? "Stop Dictation" : "Dictate", listening ? "mic.fill" : "mic",
        "Types what you say into the message", "Dictate (Option-Command-V)", AppShortcuts.dictate
      )
    case .expand(let expanded):
      (
        "composer-expand", expanded ? "Collapse Editor" : "Expand Editor",
        expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
        expanded ? "Returns the editor to its usual height" : "Gives the editor more room",
        expanded ? "Collapse the editor (Shift-Command-E)" : "Expand the editor (Shift-Command-E)",
        AppShortcuts.expandEditor
      )
    }
  }
}
struct ComposerEditorActions {
  enum SendChord {
    case enter, commandEnter
    var title: String { self == .enter ? "↵" : "⌘↵" }
    var help: String { self == .enter ? "Return sends" : "Command-Return sends" }
  }
  typealias ButtonSpec = (
    command: ComposerEditorCommand, shortcutOnly: Bool, action: @MainActor () -> Void
  )
  var dictate: ButtonSpec?
  var expand: ButtonSpec?
  var dictateEnabled = true
  var beforeSend = false
  var spacing = Gap.extraSmall
  var sendChord: SendChord?
}
final class ComposerEditorButtonView: ContentButton {
  private struct Face: Equatable {
    let command: ComposerEditorCommand
    let fontSize: CGFloat
    let locale: Locale
    let phonePortrait, shortcutOnly: Bool
  }
  private var (face, perform): (Face?, (@MainActor () -> Void)?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      (title, imagePosition, bezelStyle) = ("", .imageOnly, .accessoryBarAction)
      (showsBorderOnlyWhileMouseInside, target, action) = (true, self, #selector(press))
    #else
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: CGSize {
    if face?.shortcutOnly == true { return .zero }
    let side = max(Theme.Control.target, ceil(face?.fontSize ?? 0) + 2 * Gap.extraSmall)
    return CGSize(width: side, height: side)
  }
  func update(
    _ command: ComposerEditorCommand, shortcutOnly: Bool = false,
    action: @escaping @MainActor () -> Void, env: NativeViewContext
  ) {
    perform = action
    if isEnabled != env.isEnabled { isEnabled = env.isEnabled }
    let next = Face(
      command: command, fontSize: env.font(.callout).pointSize, locale: env.locale,
      phonePortrait: env.usesPhonePortraitComposer, shortcutOnly: shortcutOnly)
    guard face != next else { return }
    let oldSize = intrinsicContentSize
    face = next
    let spec = next.command.spec
    let title = String(localized: spec.title, locale: next.locale)
    let hint = String(localized: spec.hint, locale: next.locale)
    setToolTip(String(localized: spec.help, locale: next.locale))
    #if os(macOS)
      image =
        next.shortcutOnly
        ? nil : NativeImage.symbol(spec.symbol, pointSize: next.fontSize, weight: .medium)
      contentTintColor = .secondaryLabelColor
      keyEquivalent = String(spec.shortcut.key.character)
      var mods = NSEvent.ModifierFlags.command
      if spec.shortcut.modifiers.contains(.option) { mods.insert(.option) }
      if spec.shortcut.modifiers.contains(.shift) { mods.insert(.shift) }
      keyEquivalentModifierMask = mods
      configureAccessibility(label: title, help: hint, isElement: !next.shortcutOnly)
      identify(next.shortcutOnly ? nil : spec.id)
      cell?.setAccessibilityElement(!next.shortcutOnly)
    #else
      var style = UIButton.Configuration.plain()
      (style.contentInsets, style.cornerStyle) = (.zero, .capsule)
      style.image = UIImage(systemName: spec.symbol)
      style.baseForegroundColor = next.command == .dictate(listening: true) ? nil : .secondaryLabel
      style.preferredSymbolConfigurationForImage = .init(pointSize: next.fontSize, weight: .medium)
      if next.phonePortrait {
        let pad = Gap.extraSmall
        style.background.backgroundInsets = .init(
          top: pad, leading: pad, bottom: pad, trailing: pad)
        style.background.backgroundColor = .quaternaryLabel
      }
      configuration = style
      configureAccessibility(id: spec.id, label: title, help: hint)
    #endif
    if oldSize != intrinsicContentSize { invalidateIntrinsicContentSize() }
  }
  @objc private func press() { if isEnabled, !isHidden { perform?() } }
}
final class ComposerEditorFocus {
  let binding = NativeValue.local(false)
  private var (request, scheduled): (Int?, Task<Void, Never>?) = (nil, nil)
  private var (isShowing, owesFocus, canEdit) = (false, false, false)
  private var keyboardIsFree: Bool {
    #if os(macOS)
      OwedFocus.isFree(firstResponder: NSApp.keyWindow?.firstResponder)
    #else
      true
    #endif
  }
  func update(attached: Bool, editable: Bool, focusRequest: Int, in ctx: NativeViewContext) {
    canEdit = editable
    let explicit = request != nil && request != focusRequest
    request = focusRequest
    let visible = attached && !ctx.isTabContentHidden
    let showing = visible && ctx.isActiveTabPane
    let appeared = !isShowing && showing
    isShowing = showing
    guard showing || (visible && explicit) else {
      scheduled?.cancel()
      (scheduled, owesFocus) = (nil, false)
      if binding.value { binding.value = false }
      return
    }
    if explicit {
      scheduled?.cancel()
      (owesFocus, binding.value) = (!editable, editable)
    } else if editable && owesFocus {
      owesFocus = false
      if keyboardIsFree { binding.value = true }
    } else if !editable && binding.value {
      owesFocus = true
      binding.value = false
    }
    guard appeared, !explicit else { return }
    #if os(macOS)
      let event = NSApp.currentEvent
      let keep = ComposerShowingKey.keepsFocusElsewhere(
        isKeyDown: event?.type == .keyDown,
        hasCommand: event?.modifierFlags.contains(.command) ?? false)
      guard !keep else { return }
      scheduled = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        guard !Task.isCancelled, let self, isShowing, !binding.value, keyboardIsFree else { return }
        if canEdit { binding.value = true } else { owesFocus = true }
      }
    #else
      if binding.value { binding.value = false }
    #endif
  }
}
struct ComposerKeyboard {
  let (state, actions, rules, completions, commandReturnOwner):
    (
      ComposerViewState, ComposerActions, ComposerSendRules, ComposerCompletions,
      CommandReturnOwner?
    )
  @NativeValue var draft: String
  @NativeValue var dismissedCompletionsDraft: String?
  @NativeValue var highlighted: Int
  @NativeValue var recall: PromptRecall
  @NativeValue var modeHUD: ApprovalModeOption?
  let perform: (ComposerSendIntent) -> Void
  func apply(_ item: ComposerCompletions.Item) {
    if item.isFolder { draft = completions.applying(item) } else { attach(item) }
  }
  func attach(_ item: ComposerCompletions.Item) {
    if let path = item.mentionPath, let attach = actions.extras.attachMention {
      draft = completions.removingToken()
      attach(path)
    } else {
      draft = completions.applying(item)
    }
  }
  func handleReturn(_ modifiers: ShortcutModifiers) -> ShortcutResult {
    if !modifiers.contains(.command), let item = completions.item(at: highlighted) {
      apply(item)
      return .handled
    }
    if platformValue(mac: false, ios: true), !modifiers.contains(.command) { return .ignored }
    if modifiers == .command, commandReturnOwner == .approve { return .ignored }
    if modifiers.contains(.command), modifiers.contains(.option) {
      if let alt = rules.alternative {
        perform(alt)
      } else if state.isRunning, rules.intent == .queue {
        perform(.queue)
      } else {
        return .ignored
      }
      return .handled
    }
    let altMods: ShortcutModifiers = state.submitWithCommandReturn ? [.command, .shift] : .command
    if modifiers == altMods, state.isRunning, rules.intent != .send {
      return alternateWhileRunning()
    }
    if modifiers.contains(.shift) || modifiers.contains(.option) { return .ignored }
    if state.submitWithCommandReturn, !modifiers.contains(.command) { return .ignored }
    perform(rules.intent)
    return .handled
  }
  private func alternateWhileRunning() -> ShortcutResult {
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
  func handleTab(_ modifiers: ShortcutModifiers) -> ShortcutResult {
    if modifiers == .shift {
      guard let next = state.approvalModes?.next, let select = actions.extras.selectApprovalMode
      else { return .ignored }
      select(next)
      modeHUD = next
      let suffix = next.detail.map { ", \($0)" } ?? ""
      AccessibilityNotification.Announcement("Approval mode \(next.label)\(suffix)").post()
      return .handled
    }
    guard modifiers.isEmpty, let item = completions.item(at: highlighted) else { return .ignored }
    attach(item)
    return .handled
  }
  var claimsEscape: Bool {
    (state.quickAnswer != nil && actions.extras.dismissQuickAnswer != nil)
      || (state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft))
      || !completions.items.isEmpty
      || (state.commandNotice != nil && actions.extras.dismissCommandNotice != nil)
      || (state.isRunning && actions.interrupt != nil && !state.isStopping)
  }
  func handleEscape() -> ShortcutResult {
    if state.quickAnswer != nil, let dismiss = actions.extras.dismissQuickAnswer {
      dismiss()
    } else if state.mcpPanel != nil, McpServersPanelState.isRequested(by: draft) {
      draft = ""
    } else if !completions.items.isEmpty {
      dismissedCompletionsDraft = draft
    } else if state.commandNotice != nil, let dismiss = actions.extras.dismissCommandNotice {
      dismiss()
    } else if state.isRunning, let interrupt = actions.interrupt, !state.isStopping {
      interrupt()
    } else {
      return .ignored
    }
    return .handled
  }
  func handleArrow(
    _ key: ShortcutKey, modifiers: ShortcutModifiers, atBoundary: Bool,
    editor: ComposerPasteReferences
  ) -> ShortcutResult {
    guard !editor.hasMarkedText, modifiers.isDisjoint(with: [.command, .control, .option]) else {
      return .ignored
    }
    let isUp = key == .upArrow
    if !completions.items.isEmpty {
      highlighted =
        (highlighted + (isUp ? completions.items.count - 1 : 1)) % completions.items.count
      return .handled
    }
    guard atBoundary, !modifiers.contains(.shift), state.quotes.isEmpty || recall.isBrowsing(draft)
    else { return .ignored }
    let history = actions.extras.history
    let next: String? =
      if isUp {
        if !rules.hasContent, !recall.isBrowsing(draft), let queued = history.takeLastQueued?() {
          queued
        } else if let prompts = history.prompts?() {
          recall.older(draft: draft, prompts: prompts)
        } else {
          draft.isEmpty ? actions.extras.recallPrevious?() : nil
        }
      } else if let prompts = history.prompts?() {
        recall.newer(draft: draft, prompts: prompts)
      } else { nil }
    guard let next else { return .ignored }
    draft = next
    return .handled
  }
}
