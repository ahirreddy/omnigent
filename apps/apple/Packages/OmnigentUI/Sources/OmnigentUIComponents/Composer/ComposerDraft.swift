import CoreGraphics
import CoreText
import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The composer's text, passed without triggering outer view re-renders while typing.
public struct ComposerDraft {
  /// Reads the text.
  public let get: @MainActor () -> String
  /// Replaces the text.
  public let set: @MainActor (String) -> Void

  /// Creates a draft from its accessors.
  public init(get: @escaping @MainActor () -> String, set: @escaping @MainActor (String) -> Void) {
    self.get = get
    self.set = set
  }

  /// Creates a draft over a value binding.
  public init(_ binding: NativeValue<String>) {
    self.init(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0 })
  }

  /// Creates a draft whose binding is produced lazily on render.
  public init(binding makeBinding: @escaping @MainActor () -> NativeValue<String>) {
    self.init(get: { makeBinding().wrappedValue }, set: { makeBinding().wrappedValue = $0 })
    self.makeBinding = makeBinding
  }

  private var makeBinding: (@MainActor () -> NativeValue<String>)?

  static func editorText(_ text: String) -> String {
    var draft = text
    draft.makeContiguousUTF8()
    return draft
  }

  var binding: NativeValue<String> {
    makeBinding?() ?? NativeValue(get: get, set: set)
  }
}

struct ComposerDraftInput {
  @NativeValue var draft: String
  let source: ComposerTokenSource
  let focus: NativeValue<Bool>
  let pasted: ComposerPasteReferences
  let state: ComposerViewState
  let actions: ComposerActions
  let keyboard: () -> ComposerKeyboard
  let prompts: (full: String, compact: String?)
  let minLines: Int
  let maxLines: Int
  let style: ComposerDraftStyle
  var expansion: NativeValue<Bool>?
  var pasteProviders: @MainActor ([NSItemProvider]) -> Void

  #if os(macOS)
    typealias Editor = MacComposerTextEditor

    func editor() -> Editor {
      pasted.pasteOwner = actions.extras.pasteTarget?.owner
      pasted.retainFiles(state.attachments.map(\.id))
      return MacComposerTextEditor(
        text: $draft, source: source, style: style, placeholder: prompts.full,
        compactPlaceholder: prompts.compact,
        minLines: minLines, maxLines: maxLines, focus: focus, expansion: expansion,
        paste: paste, shortcut: shortcut, references: pasted)
    }
  #else
    typealias Editor = TouchComposerTextEditor

    func editor() -> Editor {
      TouchComposerTextEditor(
        text: $draft, source: source, style: style, placeholder: prompts.full,
        minLines: minLines, maxLines: maxLines, focus: focus, shortcut: shortcut)
    }
  #endif

  private func shortcut(
    _ key: ShortcutKey, _ modifiers: ShortcutModifiers,
    _ atBoundary: Bool, _ undoManager: UndoManager?
  ) -> ShortcutResult {
    switch key {
    case .return: keyboard().handleReturn(modifiers)
    case .tab: keyboard().handleTab(modifiers)
    case .upArrow, .downArrow:
      keyboard().handleArrow(
        key, modifiers: modifiers, atBoundary: atBoundary, editor: pasted)
    case .escape: keyboard().handleEscape()
    case .delete:
      actions.deleteLastMention(
        draft: draft, state: state, modifiers: modifiers, undoManager: undoManager)
    default: .ignored
    }
  }
}

struct ComposerDraftStyle: Equatable {
  static let horizontalPadding: CGFloat = 5

  struct CLIColors: Equatable {
    let text: SRGB
    let placeholder: SRGB
  }

  let fontSize: CGFloat
  let leading: CGFloat
  let lineHeight: CGFloat
  var cli: CLIColors?

  var nativeFont: NativeFont {
    cli == nil
      ? NativeFont.systemFont(ofSize: fontSize)
      : NativeFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
  }

  var paragraphStyle: NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = leading
    return style
  }

  var textColor: NativeColor {
    #if os(macOS)
      cli?.text.platformColor ?? .textColor
    #else
      cli?.text.platformColor ?? .label
    #endif
  }

  var placeholderColor: NativeColor {
    cli?.placeholder.platformColor ?? .secondaryLabel
  }

  var placeholderAttributes: [NSAttributedString.Key: Any] {
    [.font: nativeFont, .foregroundColor: placeholderColor, .paragraphStyle: paragraphStyle]
  }
}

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
    let text = draft
    return Edit(
      draft: text, expanded: expanded.value, focused: focus.binding.value,
      hovered: input.isCLI && hovering.value, listening: composerIsDictating,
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

/// Inputs that determine draft token tinting.
nonisolated public struct ComposerTokenSource: Hashable, Sendable {
  /// The `/` menu's commands and skills.
  public var commands: [SlashCommand]
  /// Whether the draft runs as a shell command.
  public var isShell: Bool
  /// Workspace paths tagged with `@`.
  public var mentions: [String]

  /// Creates a token source.
  public init(commands: [SlashCommand] = [], isShell: Bool = false, mentions: [String] = []) {
    self.commands = commands
    self.isShell = isShell
    self.mentions = mentions
  }
}

nonisolated struct ComposerTokens: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case command
    case shell
    case mention
  }

  struct Token: Hashable, Sendable {
    var kind: Kind
    var range: Range<Int>
  }

  let tokens: [Token]

  init(draft: String, source: ComposerTokenSource) {
    var tokens: [Token] = []
    if source.isShell, let bang = draft.firstIndex(of: "!") {
      let start = draft.distance(from: draft.startIndex, to: bang)
      tokens.append(Token(kind: .shell, range: start..<start + 1))
    } else if let command = Self.command(in: draft, commands: source.commands) {
      tokens.append(Token(kind: .command, range: command))
    }
    let taken = tokens.map(\.range)
    let mentions = Self.mentions(in: draft, paths: source.mentions).filter { range in
      !taken.contains { $0.overlaps(range) }
    }
    tokens += mentions.map { Token(kind: .mention, range: $0) }
    self.tokens = tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }
  }

  static func command(in draft: String, commands: [SlashCommand]) -> Range<Int>? {
    guard !commands.isEmpty else { return nil }
    let content = draft.drop(while: \.isWhitespace)
    guard let initial = content.unicodeScalars.first else { return nil }
    if initial != "/", initial != "$", commands.allSatisfy({ $0.prefix == "/" || $0.prefix == "$" })
    {
      return nil
    }
    let firstWord = content.prefix { !$0.isWhitespace }
    let word = String(firstWord)
    let lowercasedWord = word.lowercased()
    let known = commands.contains { command in
      command.isSkill ? command.id == word : command.id.lowercased() == lowercasedWord
    }
    guard known else { return nil }
    let leading = draft.distance(from: draft.startIndex, to: content.startIndex)
    return leading..<leading + word.count
  }

  static func mentions(in draft: String, paths: [String]) -> [Range<Int>] {
    let bytes = draft.utf8
    guard !paths.isEmpty, let first = bytes.firstIndex(of: UInt8(ascii: "@")),
      let last = bytes.lastIndex(of: UInt8(ascii: "@"))
    else { return [] }
    let tokens = Set(paths.map { "@\($0)" }).map(Array.init).sorted { $0.count > $1.count }
    let firstIndex = String.Index(first, within: draft) ?? draft.startIndex
    let lastIndex = String.Index(last, within: draft) ?? draft.endIndex
    // Keep the adjacent characters for word boundaries and match paths by whole graphemes.
    let lower = firstIndex == draft.startIndex ? firstIndex : draft.index(before: firstIndex)
    let upper =
      draft.index(
        lastIndex, offsetBy: (tokens.first?.count ?? 0) + 1, limitedBy: draft.endIndex
      ) ?? draft.endIndex
    let characters = Array(draft[lower..<upper])
    let starts = characters.indices.filter { index in
      characters[index].unicodeScalars.first == "@"
        && (index == 0 || characters[index - 1].isWhitespace)
    }
    guard !starts.isEmpty else { return [] }
    let offset = draft.distance(from: draft.startIndex, to: lower)
    var occupied = Array(repeating: false, count: characters.count)
    var ranges: [Range<Int>] = []
    for needle in tokens {
      for start in starts where needle.count <= characters.count - start && !occupied[start] {
        let end = start + needle.count
        guard characters[start..<end].elementsEqual(needle),
          end == characters.count || endsToken(characters[end]),
          !occupied[start..<end].contains(true)
        else { continue }
        for index in start..<end { occupied[index] = true }
        ranges.append((start + offset)..<(end + offset))
      }
    }
    return ranges.sorted { $0.lowerBound < $1.lowerBound }
  }

  private static func endsToken(_ character: Character) -> Bool {
    character.isWhitespace || ".,;:!?)]}'\"".contains(character)
  }
}

struct ReplaceDraftPrompt {
  let isAsking: Bool
  let replace: (@MainActor () -> Void)?
  let keep: (@MainActor () -> Void)?

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    guard isAsking, let replace else { return false }
    return context.confirm(
      "Replace your draft?",
      message:
        "The composer already has an unsent message. Editing this message replaces that text "
        + "and its attachments.", accept: "Replace draft", identifier: "replace-draft-confirm",
      cancel: "Keep draft", onCancel: { keep?() }, action: replace)
  }
}

final class ComposerDraftMeasurement {
  private var framesetter: CTFramesetter?
  private var length = 0
  private var previousFont: NativeFont?
  private var leading: CGFloat = 0
  private var previousDraft: String?

  func size(
    of draft: String, proposedWidth: CGFloat?, style: ComposerDraftStyle,
    minLines: Int, maxLines: Int
  ) -> CGSize {
    let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? 320
    let limit = style.lineHeight * CGFloat(maxLines)
    let height = height(
      of: draft, width: max(1, width - 2 * ComposerDraftStyle.horizontalPadding),
      limit: limit, font: style.nativeFont, leading: style.leading)
    return CGSize(
      width: width, height: min(limit, max(style.lineHeight * CGFloat(minLines), height)))
  }

  func height(
    of draft: String, width: CGFloat, limit: CGFloat, font: NativeFont, leading: CGFloat
  ) -> CGFloat {
    if previousDraft != draft || previousFont != font || self.leading != leading {
      previousDraft = draft
      previousFont = font
      self.leading = leading
      framesetter = nil
      heights.removeAll(keepingCapacity: true)
    }
    let bounds = Bounds(width: width, limit: limit)
    if let cached = heights[bounds] { return cached }
    let result = measure(draft, width: width, limit: limit, font: font, leading: leading)
    // A pane only needs its recent proposals, even during a long resize gesture.
    if heights.count == 4 { heights.removeAll(keepingCapacity: true) }
    heights[bounds] = result
    return result
  }

  private struct Bounds: Hashable {
    let width: CGFloat
    let limit: CGFloat
  }

  private var heights: [Bounds: CGFloat] = [:]

  /// A trailing empty line needs a glyph in the measuring copy to reserve room for the caret.
  private func measurementText(for draft: String) -> String {
    guard let last = draft.last else { return " " }
    return last.isNewline ? draft + " " : draft
  }

  private func measure(
    _ draft: String, width: CGFloat, limit: CGFloat, font: NativeFont, leading: CGFloat
  ) -> CGFloat {
    let fullLines = Int(ceil(limit / (font.ascender - font.descender))) + 1
    // A pasted log can fill the editor with hard breaks alone, at any width.
    if Theme.lineCount(draft, upTo: fullLines) >= fullLines { return limit }
    if framesetter == nil {
      let style = NSMutableParagraphStyle()
      style.lineSpacing = leading
      let text = NSAttributedString(
        string: measurementText(for: draft),
        attributes: [.font: font, .paragraphStyle: style])
      framesetter = CTFramesetterCreateWithAttributedString(text)
      length = text.length
    }
    guard let framesetter else { return 0 }
    var fitted = CFRange()
    let bounds = unsafe CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRange(), nil, CGSize(width: width, height: limit), &fitted)
    return fitted.length < length ? limit : min(limit, ceil(bounds.height))
  }
}

struct ComposerTextStyler {
  private var lastStyle: ComposerDraftStyle?
  private var lastSource: ComposerTokenSource?
  private var lastAccent: NativeColor?
  private var lastText: String?
  private var hadTokens = false
  private(set) var baseColor: NativeColor?

  mutating func invalidateText() { lastText = nil }
  mutating func invalidateAll() {
    lastStyle = nil
    lastText = nil
  }

  func typographyChanged(for style: ComposerDraftStyle) -> Bool { lastStyle != style }

  mutating func apply(
    draft: String, style: ComposerDraftStyle, source: ComposerTokenSource, accent: NativeColor,
    storage: NSMutableAttributedString,
    onTypography: (NativeFont, NativeColor, NSMutableParagraphStyle) -> Void
  ) {
    let typography = lastStyle != style
    let styleChanged = typography || lastSource != source || lastAccent != accent
    guard styleChanged || lastText != draft else { return }
    let base = style.textColor
    if typography {
      baseColor = base
      onTypography(style.nativeFont, base, style.paragraphStyle)
      lastStyle = style
    }
    let tokens = ComposerTokens(draft: draft, source: source).tokens
    if hadTokens || !tokens.isEmpty || styleChanged {
      ComposerTextTint.apply(tokens, to: storage, accent: accent, base: baseColor ?? base)
    }
    hadTokens = !tokens.isEmpty
    lastSource = source
    lastAccent = accent
    lastText = draft
  }
}

enum ComposerTextTint {
  /// Changes only mismatched color runs, preserving text, selection and typing attributes.
  static func apply(
    _ tokens: [ComposerTokens.Token], to storage: NSMutableAttributedString,
    accent: NativeColor, base: NativeColor
  ) {
    let draft = storage.string
    var cursor = draft.startIndex
    var offset = 0
    storage.beginEditing()
    defer { storage.endEditing() }
    for token in tokens {
      let start = draft.index(cursor, offsetBy: token.range.lowerBound - offset)
      let end = draft.index(start, offsetBy: token.range.count)
      color(storage, NSRange(cursor..<start, in: draft), base, nil)
      color(
        storage, NSRange(start..<end, in: draft), accent,
        token.kind == .mention ? accent.withAlphaComponent(0.12) : nil)
      cursor = end
      offset = token.range.upperBound
    }
    color(storage, NSRange(cursor..<draft.endIndex, in: draft), base, nil)
  }

  private static func color(
    _ storage: NSMutableAttributedString, _ range: NSRange, _ foreground: NativeColor,
    _ background: NativeColor?
  ) {
    guard range.length > 0 else { return }
    unsafe storage.enumerateAttributes(in: range) { attributes, run, _ in
      if attributes[.foregroundColor] as? NativeColor != foreground {
        storage.addAttribute(.foregroundColor, value: foreground, range: run)
      }
      if attributes[.backgroundColor] as? NativeColor != background {
        if let background {
          storage.addAttribute(.backgroundColor, value: background, range: run)
        } else {
          storage.removeAttribute(.backgroundColor, range: run)
        }
      }
    }
  }
}
