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

  var identifier: String {
    switch self {
    case .dictate: "composer-mic"
    case .expand: "composer-expand"
    }
  }

  var title: String.LocalizationValue {
    switch self {
    case .dictate(let listening): listening ? "Stop Dictation" : "Dictate"
    case .expand(let expanded): expanded ? "Collapse Editor" : "Expand Editor"
    }
  }

  var symbol: String {
    switch self {
    case .dictate(let listening): listening ? "mic.fill" : "mic"
    case .expand(let expanded):
      expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }
  }

  var hint: String.LocalizationValue {
    switch self {
    case .dictate: "Types what you say into the message"
    case .expand(let expanded):
      expanded ? "Returns the editor to its usual height" : "Gives the editor more room"
    }
  }

  var help: String.LocalizationValue {
    switch self {
    case .dictate: "Dictate (Option-Command-V)"
    case .expand(let expanded):
      expanded ? "Collapse the editor (Shift-Command-E)" : "Expand the editor (Shift-Command-E)"
    }
  }

  var shortcut: AppShortcut {
    switch self {
    case .dictate: AppShortcuts.dictate
    case .expand: AppShortcuts.expandEditor
    }
  }
}

/// The Mac's own dictation (Edit › Start Dictation), which Mic starts.
enum SystemDictation {
  @MainActor static func start() -> Bool {
    #if os(macOS)
      NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
    #else
      false
    #endif
  }
}

/// The secondary controls adjacent to Send. A shortcut-only Expand is available in the Mac pill.
struct ComposerEditorActions {
  var dictate: NativeComposerEditorButton?
  var dictateEnabled = true
  var expand: NativeComposerEditorButton?
  enum SendChord {
    case enter, commandEnter

    var title: String { self == .enter ? "↵" : "⌘↵" }
    var help: String { self == .enter ? "Return sends" : "Command-Return sends" }
  }

  var sendChord: SendChord?
  var beforeSend = false
  var spacing = Theme.Spacing.extraSmall
}

/// The secondary controls share the primary action group's native layout and responder chain.
final class ComposerEditorActionViews {
  private let dictate = ComposerEditorButtonView(frame: .zero)
  private let expand = ComposerEditorButtonView(frame: .zero)
  private let chord = NativeLabel(
    "", font: .preferredFont(forTextStyle: .callout), secondary: true, lines: 1)

  struct Metrics: Equatable {
    var chord = CGSize.zero
    var dictate = CGSize.zero
    var expand = CGSize.zero
    var beforeSend = false
    var spacing: CGFloat = 0

    var reservedWidth: CGFloat {
      func occupied(_ size: CGSize) -> CGFloat { size.width > 0 ? spacing + size.width : 0 }
      return occupied(chord) + occupied(dictate) + occupied(expand)
    }

    var height: CGFloat { max(chord.height, dictate.height, expand.height) }
  }

  private(set) var metrics = Metrics()

  init(in parent: NativeView) {
    for control in [chord, dictate, expand] as [NativeView] { parent.addSubview(control) }
    chord.configureAccessibility(id: "composer-send-chord", isElement: false)
    chord.hideControlCellAccessibility()
  }

  func remove() {
    for control in [chord, dictate, expand] as [NativeView] { control.removeFromSuperview() }
  }

  func update(_ controls: ComposerEditorActions, environment: NativeViewContext) {
    if let command = controls.dictate {
      dictate.update(
        command, environment: environment.setting(\.isEnabled, environment.isEnabled && controls.dictateEnabled))
    }
    if dictate.isHidden != (controls.dictate == nil) { dictate.isHidden = controls.dictate == nil }
    if let command = controls.expand { expand.update(command, environment: environment) }
    #if os(macOS)
      let hideExpand = controls.expand == nil
    #else
      let hideExpand = controls.expand?.shortcutOnly != false
    #endif
    if expand.isHidden != hideExpand { expand.isHidden = hideExpand }
    let hideChord = controls.sendChord == nil
    if chord.isHidden != hideChord { chord.isHidden = hideChord }
    if let sendChord = controls.sendChord, chord.value != sendChord.title {
      chord.value = sendChord.title
      chord.setToolTip(sendChord.help)
    }
    metrics = Metrics(
      chord: chord.isHidden ? .zero : chord.intrinsicContentSize,
      dictate: dictate.isHidden ? .zero : dictate.intrinsicContentSize,
      expand: expand.isHidden ? .zero : expand.intrinsicContentSize,
      beforeSend: controls.beforeSend, spacing: controls.spacing)
  }

  func placeChord(_ frame: (CGSize, CGFloat) -> CGRect) {
    if metrics.chord.width > 0 { chord.frame = frame(metrics.chord, metrics.spacing) }
  }

  func placeButtons(_ frame: (CGSize, CGFloat) -> CGRect) {
    for (button, size) in [(dictate, metrics.dictate), (expand, metrics.expand)] {
      button.frame = size.width == 0 ? .zero : frame(size, metrics.spacing)
    }
  }
}

struct NativeComposerEditorButton {
  let command: ComposerEditorCommand
  var shortcutOnly = false
  let action: @MainActor () -> Void
}

final class ComposerEditorButtonView: ContentButton {
  private struct Face: Equatable {
    let command: ComposerEditorCommand
    let fontSize: CGFloat
    let locale: Locale
    let phonePortrait: Bool
    let shortcutOnly: Bool
  }
  private var face: Face?
  private var perform: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      title = ""
      imagePosition = .imageOnly
      bezelStyle = .accessoryBarAction
      showsBorderOnlyWhileMouseInside = true
      target = self
      action = #selector(press)
    #else
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: CGSize {
    if face?.shortcutOnly == true { return .zero }
    let side = max(Theme.Control.target, ceil(face?.fontSize ?? 0) + 2 * Theme.Spacing.extraSmall)
    return CGSize(width: side, height: side)
  }

  private func apply(_ next: Face) {
    let command = next.command
    let title = String(localized: command.title, locale: next.locale)
    let hint = String(localized: command.hint, locale: next.locale)
    setToolTip(String(localized: command.help, locale: next.locale))
    #if os(macOS)
      // A zero-sized AppKit button can still paint its image outside its bounds.
      image =
        next.shortcutOnly
        ? nil : NativeImage.symbol(command.symbol, pointSize: next.fontSize, weight: .medium)
      contentTintColor = .secondaryLabelColor
      keyEquivalent = String(command.shortcut.key.character)
      var modifiers = NSEvent.ModifierFlags.command
      if command.shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
      if command.shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
      keyEquivalentModifierMask = modifiers
      configureAccessibility(
        label: title, help: hint, isElement: !next.shortcutOnly)
      identify(next.shortcutOnly ? nil : command.identifier)
      cell?.setAccessibilityElement(!next.shortcutOnly)
    #else
      var style = UIButton.Configuration.plain()
      style.contentInsets = .zero
      style.image = UIImage(systemName: command.symbol)
      style.preferredSymbolConfigurationForImage = .init(pointSize: next.fontSize, weight: .medium)
      style.baseForegroundColor = command == .dictate(listening: true) ? nil : .secondaryLabel
      style.cornerStyle = .capsule
      if next.phonePortrait {
        let inset = Theme.Spacing.extraSmall
        style.background.backgroundInsets = .init(
          top: inset, leading: inset, bottom: inset, trailing: inset)
        style.background.backgroundColor = .quaternaryLabel
      }
      configuration = style
      configureAccessibility(id: command.identifier, label: title, help: hint)
    #endif
  }

  func update(_ button: NativeComposerEditorButton, environment: NativeViewContext) {
    perform = button.action
    if isEnabled != environment.isEnabled { isEnabled = environment.isEnabled }
    let next = Face(
      command: button.command,
      fontSize: environment.font(.callout).pointSize,
      locale: environment.locale, phonePortrait: environment.usesPhonePortraitComposer,
      shortcutOnly: button.shortcutOnly)
    guard face != next else { return }
    let oldSize = intrinsicContentSize
    face = next
    apply(next)
    if oldSize != intrinsicContentSize { invalidateIntrinsicContentSize() }
  }

  @objc private func press() {
    guard isEnabled, !isHidden else { return }
    perform?()
  }
}

/// Focus belongs to the mounted editor. Kept tabs can hide without leaving their window.
final class ComposerEditorFocus {
  let binding = NativeValue.local(false)
  private var request: Int?
  private var isShowing = false
  private var owesFocus = false
  private var canEdit = false
  private var scheduled: Task<Void, Never>?

  func update(
    attached: Bool, editable: Bool, focusRequest: Int, in context: NativeViewContext
  ) {
    canEdit = editable
    let explicit = request != nil && request != focusRequest
    request = focusRequest
    // A menu command can target a visible secondary pane. Only automatic focus needs the active pane.
    let visible = attached && !context.isTabContentHidden
    let showing = visible && context.isActiveTabPane
    let appeared = !isShowing && showing
    isShowing = showing
    guard showing || (visible && explicit) else {
      scheduled?.cancel()
      scheduled = nil
      owesFocus = false
      if binding.value { binding.value = false }
      return
    }
    if explicit {
      scheduled?.cancel()
      owesFocus = !editable
      binding.value = editable
    } else if editable && owesFocus {
      owesFocus = false
      if keyboardIsFree { binding.value = true }
    } else if !editable && binding.value {
      binding.value = false
    }
    guard appeared, !explicit else { return }
    handleAppeared()
  }

  #if os(macOS)
    private func handleAppeared() {
      let event = NSApp.currentEvent
      guard
        !ComposerShowingKey.keepsFocusElsewhere(
          isKeyDown: event?.type == .keyDown,
          hasCommand: event?.modifierFlags.contains(.command) ?? false)
      else { return }
      scheduled = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        guard !Task.isCancelled, let self, self.isShowing, !self.binding.value, self.keyboardIsFree
        else { return }
        if self.canEdit {
          self.binding.value = true
        } else {
          self.owesFocus = true
        }
      }
    }

    private var keyboardIsFree: Bool {
      OwedFocus.isFree(firstResponder: NSApp.keyWindow?.firstResponder)
    }
  #else
    private func handleAppeared() {
      if binding.value { binding.value = false }
    }

    private var keyboardIsFree: Bool { true }
  #endif
}

/// The composer editor's own keys; they act only while it has focus.
struct ComposerKeyboard {
  let state: ComposerViewState
  let actions: ComposerActions
  let rules: ComposerSendRules
  let completions: ComposerCompletions
  let commandReturnOwner: CommandReturnOwner?
  @NativeValue var draft: String
  @NativeValue var dismissedCompletionsDraft: String?
  @NativeValue var highlighted: Int
  @NativeValue var recall: PromptRecall
  @NativeValue var modeHUD: ApprovalModeOption?
  let perform: (ComposerSendIntent) -> Void

  /// The alternate send chord, including when Command-Return is the primary chord.
  private func isSendAll(_ modifiers: ShortcutModifiers) -> Bool {
    let chord: ShortcutModifiers = state.submitWithCommandReturn ? [.command, .shift] : .command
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

  func handleReturn(_ modifiers: ShortcutModifiers) -> ShortcutResult {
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

  private func cycleApprovalMode() -> Bool {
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

  func handleTab(_ modifiers: ShortcutModifiers) -> ShortcutResult {
    if modifiers == .shift { return cycleApprovalMode() ? .handled : .ignored }
    if modifiers.isEmpty, let item = completions.item(at: highlighted) {
      attach(item)
      return .handled
    }
    return .ignored
  }

  /// Whether Escape has something to close or stop here before the enclosing window handles it.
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
    _ key: ShortcutKey, modifiers: ShortcutModifiers, atBoundary: Bool,
    editor: ComposerPasteReferences
  ) -> ShortcutResult {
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

  private func recallOlder() -> ShortcutResult {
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

  private func recallNewer() -> ShortcutResult {
    guard let prompts = actions.extras.history.prompts?(),
      let newer = recall.newer(draft: draft, prompts: prompts)
    else { return .ignored }
    draft = newer
    return .handled
  }
}
