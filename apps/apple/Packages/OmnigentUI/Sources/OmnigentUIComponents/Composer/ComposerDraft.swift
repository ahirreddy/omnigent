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
  private var makeBinding: (@MainActor () -> NativeValue<String>)?
  /// Creates a draft from its accessors.
  public init(get: @escaping @MainActor () -> String, set: @escaping @MainActor (String) -> Void) {
    (self.get, self.set) = (get, set)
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
  static func editorText(_ text: String) -> String {
    var draft = text
    draft.makeContiguousUTF8()
    return draft
  }
  var binding: NativeValue<String> { makeBinding?() ?? NativeValue(get: get, set: set) }
}
struct ComposerDraftStyle: Equatable {
  static let horizontalPadding: CGFloat = 5
  struct CLIColors: Equatable { let text, placeholder: SRGB }
  let fontSize, leading, lineHeight: CGFloat
  var cli: CLIColors?
  var nativeFont: NativeFont { cli == nil ? .systemFont(ofSize: fontSize) : monoFont(fontSize) }
  var paragraphStyle: NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = leading
    return style
  }
  var textColor: NativeColor { cli?.text.platformColor ?? .composerDraftText }
  var placeholderColor: NativeColor { cli?.placeholder.platformColor ?? .secondaryLabel }
  var placeholderAttributes: [NSAttributedString.Key: Any] {
    [.font: nativeFont, .foregroundColor: placeholderColor, .paragraphStyle: paragraphStyle]
  }
}
final class ComposerEditing {
  var input = ComposerView(draft: .local(""), state: .init(), actions: .init(send: {}))
  var context = NativeViewContext()
  let (pasted, focus) = (ComposerPasteReferences(), ComposerEditorFocus())
  let expanded = NativeValue.local(false)
  let (importing, pickingPhotos) = (NativeValue.local(false), NativeValue.local(false))
  let (warningsShown, hovering) = (NativeValue.local(false), NativeValue.local(false))
  let attachmentError = NativeValue<String?>.local(nil)
  let dismissed = NativeValue<String?>.local(nil)
  let mode = NativeValue<ApprovalModeOption?>.local(nil)
  let (highlighted, recall) = (NativeValue.local(0), NativeValue.local(PromptRecall()))
  private let completionCache = ComposerCompletionCache()
  private var previousDraft: String?
  func configure(_ input: ComposerView, in ctx: NativeViewContext) {
    (self.input, context) = (input, ctx)
  }
  var state: ComposerViewState { input.state }
  var actions: ComposerActions { input.actions }
  private var draft: String { input.draft.value }
  var isEditable: Bool { state.isEditable && !state.isReadOnly && context.isEnabled }
  var canAttach: Bool { isEditable && state.acceptsAttachments && actions.addAttachments != nil }
  struct Edit: Equatable {
    let draft: String
    let expanded, focused, hovered, listening: Bool
    let (highlighted, dismissed, error): (Int, String?, String?)
    let (pastedNames, shell, mode): ([String], ComposerShellHint?, ApprovalModeOption?)
  }
  func read() -> Edit {
    let text = draft
    return Edit(
      draft: text, expanded: expanded.value, focused: focus.binding.value,
      hovered: input.isCLI && hovering.value, listening: composerIsDictating,
      highlighted: highlighted.value, dismissed: dismissed.value, error: attachmentError.value,
      pastedNames: pasted.names(in: state.attachments, target: actions.extras.pasteTarget),
      shell: actions.extras.shellHint.map { $0(text) } ?? state.shellHint, mode: mode.value)
  }
  func sync(_ edit: Edit) {
    guard previousDraft != edit.draft else { return }
    previousDraft = edit.draft
    if highlighted.value != 0 { highlighted.value = 0 }
    if recall.value.offset != nil, !recall.value.isBrowsing(edit.draft) { recall.value = .init() }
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
  func keyboard(rules: ComposerSendRules) -> ComposerKeyboard {
    ComposerKeyboard(
      state: state, actions: actions, rules: rules, completions: completions,
      commandReturnOwner: context.commandReturnOwner, draft: input.draft,
      dismissedCompletionsDraft: dismissed, highlighted: highlighted, recall: recall,
      modeHUD: input.isCLI ? .constant(nil) : mode, perform: perform)
  }
  func refreshSuggestions(_ list: SuggestionList) {
    list.refresh(
      state: state, actions: actions, draft: draft, dismissedDraft: dismissed.value,
      completions: completions, highlighted: highlighted.value,
      attachFolder: { self.keyboard.attach($0) }, apply: { self.keyboard.apply($0) }, in: context)
  }
  #if os(macOS)
    typealias Editor = MacComposerTextEditor
  #else
    typealias Editor = TouchComposerTextEditor
  #endif
  func editor(_ edit: Edit, rules: ComposerSendRules) -> Editor {
    let source = ComposerTokenSource(
      commands: state.slashCommands, isShell: edit.shell != nil,
      mentions: state.mentions + edit.pastedNames)
    let touchLines = context.usesCompactHeightComposer ? 2 : ComposerBarMetrics.maxLines
    let minLines = edit.expanded ? 10 : (context.composerFillsWindow && !input.isCLI ? 3 : 1)
    let maxLines = edit.expanded ? 28 : (context.composerLayoutStyle == .touch ? touchLines : 8)
    let prompts = rules.prompts
    #if os(macOS)
      pasted.pasteOwner = actions.extras.pasteTarget?.owner
      pasted.retainFiles(state.attachments.map(\.id))
      return MacComposerTextEditor(
        text: input.draft, source: source, style: typography, placeholder: prompts.full,
        compactPlaceholder: prompts.compact, minLines: minLines, maxLines: maxLines,
        focus: focus.binding, expansion: expanded, paste: paste, shortcut: shortcut,
        references: pasted)
    #else
      return TouchComposerTextEditor(
        text: input.draft, source: source, style: typography, placeholder: prompts.full,
        minLines: minLines, maxLines: maxLines, focus: focus.binding, shortcut: shortcut)
    #endif
  }
  private func shortcut(
    _ key: ShortcutKey, _ mods: ShortcutModifiers, _ atBoundary: Bool, _ undo: UndoManager?
  ) -> ShortcutResult {
    switch key {
    case .return: keyboard.handleReturn(mods)
    case .tab: keyboard.handleTab(mods)
    case .upArrow, .downArrow:
      keyboard.handleArrow(key, modifiers: mods, atBoundary: atBoundary, editor: pasted)
    case .escape: keyboard.handleEscape()
    case .delete:
      actions.deleteLastMention(draft: draft, state: state, modifiers: mods, undoManager: undo)
    default: .ignored
    }
  }
  private var typography: ComposerDraftStyle {
    if input.isCLI {
      let (size, pal) = (CLIFontSize(context), context.cliPalette)
      return ComposerDraftStyle(
        fontSize: size.points, leading: size.lineSpacing, lineHeight: size.line,
        cli: .init(text: pal.userText, placeholder: pal.placeholder))
    }
    let scale = context.bodyScale
    return ComposerDraftStyle(
      fontSize: Theme.Typography.proseSize * scale, leading: Theme.Typography.leading * scale,
      lineHeight: Theme.Typography.editorLineHeight * scale)
  }
  func perform(_ intent: ComposerSendIntent) {
    if actions.perform(intent, rules: rules(read())) { dismissed.value = nil }
  }
  func apply(_ result: AttachmentLoading.Result) {
    if !result.inputs.isEmpty { actions.addAttachments?(result.inputs) }
    if !result.failures.isEmpty { attachmentError.value = result.failures.joined(separator: "\n") }
  }
  func load(_ providers: [NSItemProvider]) {
    guard canAttach else {
      attachmentError.value = AttachmentLoading.unavailable(state.availability.reason)
      return
    }
    let (target, state) = (actions.extras.pasteTarget, state)
    Task { [weak self, pasted] in
      let result = await pasted.load(providers, target: target, state: state)
      if let self, target?.owner == self.actions.extras.pasteTarget?.owner { self.apply(result) }
    }
  }
  func dictate() {
    guard isEditable else { return }
    #if os(iOS)
      let (base, binding) = (draft, input.draft)
      Task { [weak self] in
        let problem = await SpeechDictation.shared.toggle {
          binding.value = SpeechDictation.appending($0, to: base)
        }
        if let problem { self?.attachmentError.value = problem }
      }
    #else
      focus.binding.value = true
      Task { @MainActor [weak self] in
        await Task.yield()
        if !NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) {
          self?.attachmentError.value =
            "Dictation is unavailable. Turn it on in System Settings › Keyboard."
        }
      }
    #endif
  }
  var warnings: [String] {
    var list = [
      state.availability.reason, state.context?.unavailableReason,
      state.configuration?.errorMessage,
    ].compactMap(\.self)
    if case .failed(let msg) = state.delivery { list.append(msg) }
    list += state.attachments.compactMap { item in
      item.state.failureMessage.map { "\(item.title): \($0)" }
    }
    if let err = attachmentError.value { list.append(err) }
    return list
  }
}
nonisolated struct ComposerTokenSource: Hashable, Sendable {
  var commands: [SlashCommand] = []
  var isShell = false
  var mentions: [String] = []
}
nonisolated struct ComposerTokens: Hashable, Sendable {
  enum Kind: Hashable, Sendable { case command, shell, mention }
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
    } else if let cmd = Self.command(in: draft, commands: source.commands) {
      tokens.append(Token(kind: .command, range: cmd))
    }
    let taken = tokens.map(\.range)
    let mentions = Self.mentions(in: draft, paths: source.mentions).filter { rng in
      !taken.contains { $0.overlaps(rng) }
    }
    let all = tokens + mentions.map { Token(kind: .mention, range: $0) }
    self.tokens = all.sorted { $0.range.lowerBound < $1.range.lowerBound }
  }
  static func command(in draft: String, commands: [SlashCommand]) -> Range<Int>? {
    guard !commands.isEmpty else { return nil }
    let body = draft.drop(while: \.isWhitespace)
    guard let initial = body.unicodeScalars.first else { return nil }
    if initial != "/", initial != "$", commands.allSatisfy({ $0.prefix == "/" || $0.prefix == "$" })
    {
      return nil
    }
    let word = String(body.prefix { !$0.isWhitespace })
    let low = word.lowercased()
    guard commands.contains(where: { $0.isSkill ? $0.id == word : $0.id.lowercased() == low })
    else { return nil }
    let lead = draft.distance(from: draft.startIndex, to: body.startIndex)
    return lead..<lead + word.count
  }
  static func mentions(in draft: String, paths: [String]) -> [Range<Int>] {
    let bytes = draft.utf8
    guard !paths.isEmpty, let first = bytes.firstIndex(of: UInt8(ascii: "@")),
      let last = bytes.lastIndex(of: UInt8(ascii: "@"))
    else { return [] }
    let tokens = Set(paths.map { "@\($0)" }).map(Array.init).sorted { $0.count > $1.count }
    let firstIdx = String.Index(first, within: draft) ?? draft.startIndex
    let lastIdx = String.Index(last, within: draft) ?? draft.endIndex
    let lower = firstIdx == draft.startIndex ? firstIdx : draft.index(before: firstIdx)
    let span = (tokens.first?.count ?? 0) + 1
    let upper = draft.index(lastIdx, offsetBy: span, limitedBy: draft.endIndex) ?? draft.endIndex
    let chars = Array(draft[lower..<upper])
    let starts = chars.indices.filter {
      chars[$0].unicodeScalars.first == "@" && ($0 == 0 || chars[$0 - 1].isWhitespace)
    }
    guard !starts.isEmpty else { return [] }
    let offset = draft.distance(from: draft.startIndex, to: lower)
    var (occupied, ranges) = (Array(repeating: false, count: chars.count), [Range<Int>]())
    for needle in tokens {
      for start in starts where needle.count <= chars.count - start && !occupied[start] {
        let end = start + needle.count
        guard chars[start..<end].elementsEqual(needle), end == chars.count || endsToken(chars[end]),
          !occupied[start..<end].contains(true)
        else { continue }
        for idx in start..<end { occupied[idx] = true }
        ranges.append((start + offset)..<(end + offset))
      }
    }
    return ranges.sorted { $0.lowerBound < $1.lowerBound }
  }
  private static func endsToken(_ char: Character) -> Bool {
    char.isWhitespace || ".,;:!?)]}'\"".contains(char)
  }
}
struct ReplaceDraftPrompt {
  let isAsking: Bool
  let replace, keep: (@MainActor () -> Void)?
  @discardableResult func present(in ctx: NativeViewContext) -> Bool {
    guard isAsking, let replace else { return false }
    let msg =
      "The composer already has an unsent message. Editing this message replaces that text and its attachments."
    return ctx.confirm(
      "Replace your draft?", message: msg, accept: "Replace draft",
      identifier: "replace-draft-confirm", cancel: "Keep draft", onCancel: { keep?() },
      action: replace)
  }
}
final class ComposerDraftMeasurement {
  private struct Bounds: Hashable { let width, limit: CGFloat }
  private var (framesetter, length): (CTFramesetter?, Int) = (nil, 0)
  private var (previousFont, leading): (NativeFont?, CGFloat) = (nil, 0)
  private var (previousDraft, heights): (String?, [Bounds: CGFloat]) = (nil, [:])
  func size(
    of draft: String, proposedWidth: CGFloat?, style: ComposerDraftStyle, minLines: Int,
    maxLines: Int
  ) -> CGSize {
    let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? 320
    let limit = style.lineHeight * CGFloat(maxLines)
    let textW = max(1, width - 2 * ComposerDraftStyle.horizontalPadding)
    let height = height(
      of: draft, width: textW, limit: limit, font: style.nativeFont, leading: style.leading)
    return CGSize(
      width: width, height: min(limit, max(style.lineHeight * CGFloat(minLines), height)))
  }
  func height(of draft: String, width: CGFloat, limit: CGFloat, font: NativeFont, leading: CGFloat)
    -> CGFloat
  {
    if previousDraft != draft || previousFont != font || self.leading != leading {
      (previousDraft, previousFont, self.leading, framesetter) = (draft, font, leading, nil)
      heights.removeAll(keepingCapacity: true)
    }
    let bounds = Bounds(width: width, limit: limit)
    if let cached = heights[bounds] { return cached }
    let result = measure(draft, width: width, limit: limit, font: font, leading: leading)
    if heights.count == 4 { heights.removeAll(keepingCapacity: true) }
    heights[bounds] = result
    return result
  }
  private func measure(
    _ draft: String, width: CGFloat, limit: CGFloat, font: NativeFont, leading: CGFloat
  ) -> CGFloat {
    let fullLines = Int(ceil(limit / (font.ascender - font.descender))) + 1
    if Theme.lineCount(draft, upTo: fullLines) >= fullLines { return limit }
    if framesetter == nil {
      let style = NSMutableParagraphStyle()
      style.lineSpacing = leading
      let measured = draft.last.map { $0.isNewline ? draft + " " : draft } ?? " "
      let text = NSAttributedString(
        string: measured, attributes: [.font: font, .paragraphStyle: style])
      (framesetter, length) = (CTFramesetterCreateWithAttributedString(text), text.length)
    }
    guard let framesetter else { return 0 }
    var fitted = CFRange()
    let box = CGSize(width: width, height: limit)
    let bounds = unsafe CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRange(), nil, box, &fitted)
    return fitted.length < length ? limit : min(limit, ceil(bounds.height))
  }
}
final class ComposerTextStyler {
  private var (lastStyle, lastSource): (ComposerDraftStyle?, ComposerTokenSource?) = (nil, nil)
  private var (lastAccent, lastText, hadTokens): (NativeColor?, String?, Bool) = (nil, nil, false)
  private(set) var baseColor: NativeColor?
  func invalidateText() { lastText = nil }
  func invalidateAll() { (lastStyle, lastText) = (nil, nil) }
  func typographyChanged(for style: ComposerDraftStyle) -> Bool { lastStyle != style }
  func apply(
    draft: String, style: ComposerDraftStyle, source: ComposerTokenSource, accent: NativeColor,
    storage: NSMutableAttributedString,
    onTypography: (NativeFont, NativeColor, NSMutableParagraphStyle) -> Void
  ) {
    let typo = lastStyle != style
    let changed = typo || lastSource != source || lastAccent != accent
    guard changed || lastText != draft else { return }
    let base = style.textColor
    if typo {
      (baseColor, lastStyle) = (base, style)
      onTypography(style.nativeFont, base, style.paragraphStyle)
    }
    let tokens = ComposerTokens(draft: draft, source: source).tokens
    if hadTokens || !tokens.isEmpty || changed {
      Self.applyTint(tokens, to: storage, accent: accent, base: baseColor ?? base)
    }
    (hadTokens, lastSource, lastAccent, lastText) = (!tokens.isEmpty, source, accent, draft)
  }
  private static func applyTint(
    _ tokens: [ComposerTokens.Token], to storage: NSMutableAttributedString, accent: NativeColor,
    base: NativeColor
  ) {
    let draft = storage.string
    var (cursor, offset) = (draft.startIndex, 0)
    storage.beginEditing()
    defer { storage.endEditing() }
    for token in tokens {
      let start = draft.index(cursor, offsetBy: token.range.lowerBound - offset)
      let end = draft.index(start, offsetBy: token.range.count)
      color(storage, NSRange(cursor..<start, in: draft), base, nil)
      let fill = token.kind == .mention ? accent.withAlphaComponent(0.12) : nil
      color(storage, NSRange(start..<end, in: draft), accent, fill)
      (cursor, offset) = (end, token.range.upperBound)
    }
    color(storage, NSRange(cursor..<draft.endIndex, in: draft), base, nil)
  }
  private static func color(
    _ storage: NSMutableAttributedString, _ range: NSRange, _ ink: NativeColor, _ fill: NativeColor?
  ) {
    guard range.length > 0 else { return }
    unsafe storage.enumerateAttributes(in: range) { attrs, run, _ in
      if attrs[.foregroundColor] as? NativeColor != ink {
        storage.addAttribute(.foregroundColor, value: ink, range: run)
      }
      if attrs[.backgroundColor] as? NativeColor != fill {
        if let fill {
          storage.addAttribute(.backgroundColor, value: fill, range: run)
        } else {
          storage.removeAttribute(.backgroundColor, range: run)
        }
      }
    }
  }
}
