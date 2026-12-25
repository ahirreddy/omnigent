import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct FileEditorView: SurfaceScreen {
  let editor: FileEditor, language: SyntaxLanguage?, isMarkdown: Bool, review: FileReviewContext?
  var citedLine: UInt64?, focusedComment: FileCommentLine?
  let comment: (FileTextSpan) -> Void
  func render(in surface: FileEditorPane) { surface.show(self) }
}
final class FileEditorPane: WorkspaceSurface {
  private let saveBar = EditorBar(frame: .zero), conflict = EditorBar(frame: .zero), selectionBar = EditorBar(frame: .zero)
  private let toolbar = MarkdownToolbar(frame: .zero), controller = CodeEditorController()
  private let toggle = WorkspaceButton("Edit Markdown Source", id: "workspace.editor.sourceMode")
  private let save = WorkspaceButton("Save", id: "workspace.editor.save"), revert = WorkspaceButton("Revert", id: "workspace.editor.revert")
  private let keep = WorkspaceButton("Keep Mine", id: "workspace.editor.keepMine"), load = WorkspaceButton("Load Latest", id: "workspace.editor.loadLatest")
  private var selectionButtons: [String: WorkspaceButton] = [:], model: FileEditorView?, content: NativeView?
  private var selection: NSRange?, source = false, markdown = false, selecting = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(saveBar)
    selectionBar.identify("workspace.editor.selection")
    save.setHelp("Save (Command-S)")
    revert.setHelp("Discard unsaved changes")
    save.setMacKey("s", command: true)
    for button in [save, revert, toggle] { button.setBorderless() }
    toggle.invoke = { [weak self] in
      guard let self else { return }
      (source, selection) = (!source, nil)
      refresh()
    }
    save.invoke = { [weak self] in self?.saveFile() }
    keep.invoke = { [weak self] in self?.saveFile(force: true) }
    revert.invoke = { [weak self] in self?.model?.editor.revert() }
    load.invoke = { [weak self] in self?.model?.editor.loadLatest() }
  }
  private func saveFile(force: Bool = false) {
    guard let editor = model?.editor, force || save.isEnabled else { return }
    Task { await editor.save(force: force) }
  }
  func show(_ next: FileEditorView) {
    if model?.editor !== next.editor { (source, selection) = (false, nil) }
    model = next
    let (editor, renderer) = (next.editor, context.workspaceMarkdownRenderer)
    let rich = next.isMarkdown && renderer != nil && editor.initialByteCount <= WorkspaceMarkdownFileRouting.richLimit
    updateConflict(editor)
    updateSaveBar(editor, rich: rich)
    markdown = next.isMarkdown && (!rich || source)
    display(toolbar, when: markdown)
    if markdown { toolbar.show(controller, formatting: true, context: context) }
    if rich, !source, let renderer {
      reuseChild(\.content) { WorkspaceRichMarkdownEditor(frame: .zero) }.show(next, renderer: renderer, context: context) { [weak self] in self?.select($0) }
    } else {
      let view = reuseChild(\.content) { CodeEditorPane(frame: .zero) }
      CodeEditorTextView(editor: editor, language: next.language, controller: controller, copiesMarkdown: next.isMarkdown,
        citedLine: next.focusedComment?.line ?? next.citedLine) { [weak self] in self?.select($0) }.update(view, context: context)
    }
    updateSelection()
  }
  private func updateConflict(_ editor: FileEditor) {
    display(conflict, when: editor.conflict != nil)
    guard let current = editor.conflict else { return }
    let removed = current.latest == nil
    load.rename(removed ? "Discard Mine" : "Load Latest")
    conflict.show(removed ? "This file was deleted or replaced while you were editing." : "This file was modified externally while you were editing.",
      symbol: "exclamationmark.triangle.fill", color: .systemOrange, controls: [keep, load], context: context)
    conflict.setSurface(background: NativeColor.systemOrange.withAlphaComponent(0.12))
    setEnabled([load, keep])
  }
  private func updateSaveBar(_ editor: FileEditor, rich: Bool) {
    toggle.rename(source ? "Formatted Editor" : "Edit Markdown Source")
    toggle.setHelp(source ? "Return to formatted editing" : "Select and edit across the entire Markdown file")
    (toggle.isEnabled, revert.isEnabled) = (context.isEnabled, context.isEnabled && editor.isDirty && editor.status != .saving)
    save.isEnabled = revert.isEnabled && editor.conflict == nil
    saveBar.showStatus(editor.status, controls: rich ? [toggle, revert, save] : [revert, save], context: context)
  }
  private func select(_ next: NSRange?) {
    guard next != selection else { return }
    selection = next
    updateSelection()
    requestLayout()
  }
  private func updateSelection() {
    guard let model, let review = model.review, let selection, let range = Range(selection, in: model.editor.text),
      let span = FileTextSpan.selection(range, in: model.editor.text, path: model.editor.path, crlf: model.editor.usesCRLF) else {
      selecting = false
      selectionBar.removeFromSuperview()
      return
    }
    selecting = true
    display(selectionBar, when: true)
    let buttons: [WorkspaceButton] = FileSpanCommand.available(for: span, review: review, commentDisabled: model.editor.isDirty, comment: model.comment).map { item in
      let button = selectionButtons[item.id] ?? WorkspaceButton(String(localized: item.title, locale: context.locale), symbol: item.symbol, id: item.id)
      selectionButtons[item.id] = button
      button.isEnabled = context.isEnabled && item.enabled
      button.invoke = { item.perform() }
      button.setHelp(String(localized: item.help, locale: context.locale))
      button.setBorderless()
      return button
    }
    selectionBar.show(span.linesTitle.capitalized, controls: buttons, context: context)
  }
  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    [WorkspaceKeyBinding("s") { [weak self] in self?.saveFile() }] + (markdown ? [
      WorkspaceKeyBinding("b") { [weak self] in self?.controller.apply(.bold) },
      WorkspaceKeyBinding("i") { [weak self] in self?.controller.apply(.italic) },
    ] : [])
  }
  override func placeContents() {
    let width = bounds.width
    var (top, bottom): (CGFloat, CGFloat) = (0, bounds.height)
    if model?.editor.conflict != nil { stackRow(conflict, top: &top, width: width) }
    stackRow(saveBar, top: &top, width: width)
    if markdown { stackRow(toolbar, top: &top, width: width) }
    if selecting {
      if platformValue(mac: true, touch: false) {
        let height = selectionBar.measuredHeight(width: width)
        bottom -= height
        selectionBar.place(x: 0, y: bottom, width: width, height: height)
      } else { stackRow(selectionBar, top: &top, width: width) }
    }
    content?.place(x: 0, y: top, width: width, height: bottom - top)
  }
}
private final class EditorBar: WorkspaceMeasuredSurface {
  private let label = WorkspaceLabel(style: .caption), commands = WorkspaceControlRow(frame: .zero), icon = WorkspaceSymbol()
  private lazy var saving = LoadingCaptionView(title: "Saving…")
  private var loading = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    commands.trailing = true
    addSubviews([label, commands])
  }
  func showStatus(_ status: FileEditor.Status, controls: [WorkspaceButton], context: NativeViewContext) {
    let (message, symbol, color): (String, String?, NativeColor?) = switch status {
      case .clean: ("Edits save automatically", "pencil", nil)
      case .unsaved: ("Unsaved", "circle.fill", .systemOrange)
      case .saving: ("Saving…", nil, nil)
      case .saved: ("Saved", "checkmark.circle", .systemGreen)
      case .failed(let message): ("Save failed: \(message)", "exclamationmark.triangle.fill", .systemRed)
      }
    show(message, symbol: symbol, color: color, controls: controls, context: context)
    if status == .saving {
      (loading, label.isHidden) = (true, true)
      display(saving, when: true)
    }
  }
  func show(_ message: String, symbol: String? = nil, color: NativeColor? = nil, controls: [WorkspaceButton], context: NativeViewContext) {
    use(context)
    if loading { saving.removeFromSuperview() }
    let tint = color ?? .secondaryLabel
    (loading, label.isHidden, label.value, label.textColor) = (false, false, message, tint)
    display(icon, when: symbol != nil)
    if let symbol { icon.show(symbol: symbol, tintColor: tint) } else { icon.image = nil }
    commands.use(context)
    commands.show(controls)
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let available = max(1, width - 24), symbol: CGFloat = icon.image == nil ? 0 : 22
    let controls = min(available, commands.preferredWidth), stacked = controls + 120 + symbol > available
    let textWidth = max(1, available - symbol - (stacked ? 0 : controls + 8)), textHeight = loading ? 24 : max(16, label.height(for: textWidth))
    let layout = barPairLayout(available: available, trailing: commands, stacked: stacked, leadingHeight: textHeight, gap: 6, topPad: 5)
    if place {
      if symbol > 0 { position(icon, leading: 12, top: layout.leadingTop, width: 16, height: 16) }
      if loading { position(saving, leading: 12, top: layout.leadingTop, width: min(textWidth, 128), height: textHeight) }
      else { position(label, leading: 12 + symbol, top: layout.leadingTop, width: textWidth, height: textHeight) }
      position(commands, leading: width - layout.trailingWidth - 12, top: layout.trailingTop, width: layout.trailingWidth, height: layout.trailingHeight)
    }
    return CGSize(width: width, height: layout.total + 10)
  }
}
final class CodeEditorPane: WorkspaceSurface {
  private var coordinator: CodeEditorTextView.Coordinator?, language: SyntaxLanguage?, document: NativeView?
  func show(_ next: CodeEditorTextView) {
    if coordinator?.editor !== next.editor || coordinator?.markdownBlock !== next.markdownBlock || coordinator?.markdownDocument !== next.markdownDocument || language != next.language {
      let owner = next.makeCoordinator(scheme: context.colorScheme), view = next.makeEditor(owner)
      (language, coordinator) = (next.language, owner)
      view.place(in: bounds)
      installChild(&document, view)
    }
    if let document, let coordinator { next.sync(document, coordinator: coordinator, scheme: context.colorScheme) }
  }
}
@MainActor final class CodeEditorController {
  weak var textView: PlatformTextView?
  var hasKeyboardFocus: Bool { textView?.isFocusedTextView ?? false }
  var selectedRange: NSRange? { textView?.currentSelection }
  func apply(_ format: MarkdownFormat) { replace { MarkdownFormatting.apply(format, to: $0, selection: $1) } }
  func insertTable(rows: Int, columns: Int) { replace { MarkdownTableSource.insertion(rows: rows, columns: columns, into: $0, at: $1) } }
  private func replace(_ action: (String, NSRange) -> TextReplacement?) {
    guard let textView, let selectedRange, let replacement = action(textView.plainText, selectedRange) else { return }
    textView.applyUndoableReplacement(replacement)
  }
}
struct CodeEditorTextView: SurfaceScreen {
  let editor: FileEditor, language: SyntaxLanguage?, controller: CodeEditorController
  var copiesMarkdown = false, markdownDocument: MarkdownEditingDocument?, markdownBlock: MarkdownEditingBlock?
  var requestedSelection: MarkdownBlockSelection?, focusOnAttach = true
  var findRanges: [NSRange] = [], activeFindRange: NSRange?, citedLine: UInt64?
  let onSelection: (NSRange?) -> Void
  func render(in surface: CodeEditorPane) { surface.show(self) }
  final class Coordinator: NSObject {
    let highlighter: EditorHighlighter, markdownDocument: MarkdownEditingDocument?, markdownBlock: MarkdownEditingBlock?
    var editor: FileEditor, revision: Int, onSelection: (NSRange?) -> Void
    private var lastSelection: NSRange?, appliedLine: UInt64?, appliedSelection: MarkdownBlockSelection?
    weak var undoTextView: PlatformTextView?
    var currentSource: String { markdownBlock?.source ?? editor.text }
    init(editor: FileEditor, language: SyntaxLanguage?, scheme: InterfaceScheme, onSelection: @escaping (NSRange?) -> Void,
      markdownDocument: MarkdownEditingDocument? = nil, markdownBlock: MarkdownEditingBlock? = nil) {
      (self.markdownDocument, self.markdownBlock, self.editor, self.revision, self.onSelection) = (
        markdownDocument, markdownBlock, editor, editor.textRevision, onSelection)
      highlighter = EditorHighlighter(language: language, scheme: scheme, markdownEditing: markdownBlock?.isCode == false)
    }
    func load(_ storage: NSTextStorage?) {
      guard let storage else { return }
      storage.delegate = highlighter
      storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: currentSource)
    }
    func textChanged(_ storage: NSTextStorage?) {
      guard let storage else { return }
      if let block = markdownBlock, let document = markdownDocument {
        guard document.blocks.indices.contains(block.id), document.blocks[block.id] === block else { return }
        block.source = storage.string
        editor.textEdited { document.source }
        return
      }
      // swiftlint:disable:next optional_data_string_conversion
      editor.textEdited { String(decoding: Array(storage.string.utf8), as: UTF8.self) }
    }
    func selectionChanged(_ range: NSRange) {
      let selection = range.length > 0 ? range : nil
      guard selection != lastSelection else { return }
      lastSelection = selection
      if let selection, let document = markdownDocument, let block = markdownBlock { onSelection(document.rangeInDocument(selection, block: block)) }
      else { onSelection(selection) }
    }
    private func reveal(_ range: NSRange, in textView: PlatformTextView) {
      textView.setCurrentSelection(range)
      textView.scrollRangeToVisible(range)
    }
    func revealLine(_ line: UInt64?, in textView: PlatformTextView) {
      guard appliedLine != line else { return }
      appliedLine = line
      if let line, let slice = FileTextSpan.range(ofLine: line, in: textView.plainText) { reveal(NSRange(slice, in: textView.plainText), in: textView) }
    }
    func select(_ request: MarkdownBlockSelection?, in textView: PlatformTextView) {
      guard request != appliedSelection else { return }
      appliedSelection = request
      if let request, request.block == markdownBlock?.id, NSMaxRange(request.range) <= (markdownBlock?.source.utf16.count ?? 0) { reveal(request.range, in: textView) }
    }
    func sync(_ storage: NSTextStorage?, editor: FileEditor, scheme: InterfaceScheme) {
      guard let storage else { return }
      if editor !== self.editor || editor.textRevision != revision {
        (self.editor, revision) = (editor, editor.textRevision)
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: currentSource)
      } else if highlighter.update(scheme: scheme) { highlighter.highlightInBackground(storage) }
    }
  }
  fileprivate func configureCommon(_ textView: PlatformTextView, coordinator: Coordinator) {
    if let copyView = textView as? MarkdownCopyTextView {
      (copyView.copiesMarkdown, copyView.focusWhenAttached) = (copiesMarkdown, focusOnAttach && markdownBlock != nil && requestedSelection == nil)
    }
    textView.typingAttributes = coordinator.highlighter.baseAttributes
    textView.identify("workspace.editor")
    coordinator.load(textView.editorStorage)
    controller.textView = textView
  }
  func syncTextView(_ textView: PlatformTextView, coordinator: Coordinator, scheme: InterfaceScheme) {
    (coordinator.onSelection, controller.textView) = (onSelection, textView)
    let storage = textView.editorStorage
    coordinator.sync(storage, editor: editor, scheme: scheme)
    coordinator.highlighter.find(findRanges, active: activeFindRange, in: storage)
    coordinator.select(requestedSelection, in: textView)
    coordinator.revealLine(citedLine, in: textView)
  }
  func makeCoordinator(scheme: InterfaceScheme) -> Coordinator {
    Coordinator(editor: editor, language: language, scheme: scheme, onSelection: onSelection, markdownDocument: markdownDocument, markdownBlock: markdownBlock)
  }
}
final class EditorHighlighter: NSObject, NSTextStorageDelegate {
  nonisolated struct Colored: Sendable { var range: NSRange, token: SyntaxToken }
  static let backgroundThreshold = 4_000
  var baseAttributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: NativeColor.primaryLabel] }
  private let markdownEditing: Bool
  private(set) var scheme: InterfaceScheme
  private var highlighter: SyntaxHighlighter?, font: NativeFont, colors: [SyntaxToken: NativeColor] = [:]
  private var findRanges: [NSRange] = [], activeFind: NSRange?, generation = 0, background: Task<Void, Never>?
  init(language: SyntaxLanguage?, scheme: InterfaceScheme, markdownEditing: Bool = false) {
    (self.markdownEditing, highlighter, self.scheme) = (markdownEditing, language.map(SyntaxHighlighter.init(language:)), scheme)
    font = markdownEditing ? .systemFont(ofSize: (14 * CodeTypography.shared.scale).rounded()) : CodeTypography.shared.nativeFont(size: 12)
    super.init()
    colors = Self.colors(scheme)
  }
  func update(scheme: InterfaceScheme) -> Bool {
    guard scheme != self.scheme else { return false }
    (self.scheme, colors) = (scheme, Self.colors(scheme))
    return true
  }
  func highlightInBackground(_ storage: NSTextStorage) {
    background?.cancel()
    guard let highlighter else { return }
    let (scanned, text) = (generation, storage.string)
    background = Task { [weak self, weak storage] in
      let colored = await Self.scan(text, highlighter)
      guard !Task.isCancelled, let self, let storage else { return }
      guard scanned == generation else {
        highlightInBackground(storage)
        return
      }
      apply(colored, to: storage)
    }
  }
  func find(_ ranges: [NSRange], active: NSRange?, in storage: NSTextStorage?) {
    guard let storage, ranges != findRanges || active != activeFind else { return }
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    if !findRanges.isEmpty { storage.removeAttribute(.backgroundColor, range: whole) }
    (findRanges, activeFind) = (ranges, active)
    paintFind(in: storage, range: whole)
    storage.endEditing()
  }
  private func paintFind(in storage: NSTextStorage, range: NSRange) {
    for match in findRanges {
      let overlap = NSIntersectionRange(match, range)
      if overlap.length > 0 { storage.addAttribute(.backgroundColor, value: match == activeFind ? WorkspaceMarkdownFind.active : WorkspaceMarkdownFind.passive, range: overlap) }
    }
  }
  func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: TextEditActions, range editedRange: NSRange, changeInLength delta: Int) {
    guard editedMask.contains(.editedCharacters) else { return }
    generation += 1
    let lines = textStorage.mutableString.paragraphRange(for: editedRange)
    guard lines.length <= Self.backgroundThreshold else {
      textStorage.setAttributes(baseAttributes, range: lines)
      highlightInBackground(textStorage)
      return
    }
    highlight(textStorage, in: lines)
    paintFind(in: textStorage, range: lines)
  }
  private func highlight(_ storage: NSTextStorage, in range: NSRange) {
    storage.setAttributes(baseAttributes, range: range)
    if markdownEditing {
      MarkdownBlockStyle.apply(to: storage, range: range, font: font)
      return
    }
    guard let highlighter else { return }
    unsafe storage.mutableString.enumerateSubstrings(in: range, options: [.byLines]) { line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      for span in highlighter.spans(in: line) {
        if let color = self.colors[span.token] { storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: lineRange.location + span.range.lowerBound, length: span.range.count)) }
      }
    }
  }
  private func apply(_ colored: [Colored], to storage: NSTextStorage) {
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    storage.setAttributes(baseAttributes, range: whole)
    if markdownEditing { MarkdownBlockStyle.apply(to: storage, range: whole, font: font) }
    else {
      for span in colored where NSMaxRange(span.range) <= whole.length {
        if let color = colors[span.token] { storage.addAttribute(.foregroundColor, value: color, range: span.range) }
      }
    }
    paintFind(in: storage, range: whole)
    storage.endEditing()
  }
  @concurrent
  nonisolated private static func scan(_ text: String, _ highlighter: SyntaxHighlighter) async -> [Colored] {
    var (colored, offset): ([Colored], Int) = ([], 0)
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      for span in highlighter.spans(in: String(line)) {
        colored.append(Colored(range: NSRange(location: offset + span.range.lowerBound, length: span.range.count), token: span.token))
      }
      offset += line.utf16.count + 1
    }
    return colored
  }
  private static func colors(_ scheme: InterfaceScheme) -> [SyntaxToken: NativeColor] {
    Dictionary(uniqueKeysWithValues: ([.keyword, .string, .comment, .number, .type] as [SyntaxToken]).map { ($0, WorkspaceTheme.tokenColor($0, scheme)) })
  }
}
private final class MarkdownCopyTextView: PlatformTextView {
  var copiesMarkdown = false, focusWhenAttached = false
  fileprivate func focusIfPending() {
    guard focusWhenAttached, isAttachedToWindow else { return }
    focusWhenAttached = false
    focusKeyboard()
  }
  override func copy(_ sender: Any?) {
    let range = currentSelection
    guard copiesMarkdown, range.length > 0 else {
      super.copy(sender)
      return
    }
    MarkdownClipboard.copy(plainText, selection: range)
  }
}
#if os(macOS)
  typealias PlatformTextView = NSTextView
  typealias TextEditActions = NSTextStorageEditActions
  extension MarkdownCopyTextView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      focusIfPending()
    }
  }
  extension PlatformTextView {
    var plainText: String { string }
    var currentSelection: NSRange { selectedRange() }
    func setCurrentSelection(_ range: NSRange) { setSelectedRange(range) }
    var editorStorage: NSTextStorage? { unsafe textStorage }
    var isFocusedTextView: Bool { unsafe window?.firstResponder === self }
    func applyUndoableReplacement(_ replacement: TextReplacement) {
      guard shouldChangeText(in: replacement.range, replacementString: replacement.text) else { return }
      unsafe textStorage?.replaceCharacters(in: replacement.range, with: replacement.text)
      didChangeText()
      setSelectedRange(replacement.selection)
      focusKeyboard()
    }
  }
  extension CodeEditorTextView {
    func makeEditor(_ coordinator: Coordinator) -> NativeView {
      let scrollView = MarkdownCopyTextView.scrollableTextView()
      guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
      (textView.isRichText, textView.importsGraphics, textView.allowsUndo, textView.usesFindBar, textView.isIncrementalSearchingEnabled,
        textView.isAutomaticQuoteSubstitutionEnabled, textView.isAutomaticDashSubstitutionEnabled, textView.isAutomaticTextReplacementEnabled,
        textView.isAutomaticSpellingCorrectionEnabled, textView.isContinuousSpellCheckingEnabled, textView.smartInsertDeleteEnabled,
        textView.textContainerInset, textView.delegate) = (false, false, true, true, true, false, false, false, false, false, false, NSSize(width: 6, height: 8), coordinator)
      coordinator.followUndo(of: textView)
      configureCommon(textView, coordinator: coordinator)
      return scrollView
    }
    func sync(_ view: NativeView, coordinator: Coordinator, scheme: InterfaceScheme) {
      if let textView = (view as? NSScrollView)?.documentView as? NSTextView { syncTextView(textView, coordinator: coordinator, scheme: scheme) }
    }
  }
  extension CodeEditorTextView.Coordinator: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { if let textView = notification.object as? NSTextView { unsafe textChanged(textView.textStorage) } }
    func textViewDidChangeSelection(_ notification: Notification) { if let textView = notification.object as? NSTextView { selectionChanged(textView.selectedRange()) } }
    func followUndo(of textView: NSTextView) {
      undoTextView = textView
      for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
        NotificationCenter.default.addObserver(self, selector: #selector(undoChanged(_:)), name: name, object: nil)
      }
    }
    @objc func undoChanged(_ notification: Notification) {
      guard let textView = undoTextView, let manager = notification.object as? UndoManager, manager === textView.undoManager,
        let storage = unsafe textView.textStorage, storage.string != currentSource else { return }
      textChanged(storage)
    }
  }
#else
  typealias PlatformTextView = UITextView
  typealias TextEditActions = NSTextStorage.EditActions
  extension MarkdownCopyTextView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      focusIfPending()
    }
  }
  extension PlatformTextView {
    var plainText: String { text ?? "" }
    var currentSelection: NSRange { selectedRange }
    func setCurrentSelection(_ range: NSRange) { selectedRange = range }
    var editorStorage: NSTextStorage? { textStorage }
    var isFocusedTextView: Bool { isFirstResponder }
    func applyUndoableReplacement(_ replacement: TextReplacement) {
      guard let start = position(from: beginningOfDocument, offset: replacement.range.location),
        let end = position(from: start, offset: replacement.range.length), let range = textRange(from: start, to: end) else { return }
      replace(range, withText: replacement.text)
      delegate?.textViewDidChange?(self)
      selectedRange = replacement.selection
      focusKeyboard()
    }
  }
  extension CodeEditorTextView {
    func makeEditor(_ coordinator: Coordinator) -> NativeView {
      let textView = MarkdownCopyTextView()
      (textView.autocorrectionType, textView.autocapitalizationType, textView.spellCheckingType, textView.smartQuotesType,
        textView.smartDashesType, textView.smartInsertDeleteType, textView.keyboardDismissMode, textView.alwaysBounceVertical,
        textView.textContainerInset, textView.delegate) = (.no, .none, .no, .no, .no, .no, .interactive, true, UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6), coordinator)
      configureCommon(textView, coordinator: coordinator)
      return textView
    }
    func sync(_ view: NativeView, coordinator: Coordinator, scheme: InterfaceScheme) {
      if let textView = view as? UITextView { syncTextView(textView, coordinator: coordinator, scheme: scheme) }
    }
  }
  extension CodeEditorTextView.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { textChanged(textView.textStorage) }
    func textViewDidChangeSelection(_ textView: UITextView) { selectionChanged(textView.selectedRange) }
  }
#endif
