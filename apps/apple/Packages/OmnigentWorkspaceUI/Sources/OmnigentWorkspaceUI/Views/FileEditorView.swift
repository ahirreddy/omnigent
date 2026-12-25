import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct FileEditorView: SurfaceScreen {
  let editor: FileEditor
  let language: SyntaxLanguage?
  let isMarkdown: Bool
  let review: FileReviewContext?
  var citedLine: UInt64?
  var focusedComment: FileCommentLine?
  let comment: (FileTextSpan) -> Void
  func render(in surface: FileEditorPane) { surface.show(self) }
}

final class FileEditorPane: WorkspaceSurface {
  private let saveBar = EditorBar(frame: .zero)
  private let conflict = EditorBar(frame: .zero)
  private let selectionBar = EditorBar(frame: .zero)
  private let toolbar = MarkdownToolbar(frame: .zero)
  private let controller = CodeEditorController()
  private let toggle = WorkspaceButton("Edit Markdown Source", id: "workspace.editor.sourceMode")
  private let save = WorkspaceButton("Save", id: "workspace.editor.save")
  private let revert = WorkspaceButton("Revert", id: "workspace.editor.revert")
  private let keep = WorkspaceButton("Keep Mine", id: "workspace.editor.keepMine")
  private let load = WorkspaceButton("Load Latest", id: "workspace.editor.loadLatest")
  private var selectionButtons: [String: WorkspaceButton] = [:]
  private var model: FileEditorView?
  private var source = false
  private var selection: NSRange?
  private var content: WorkspaceSurface?
  private var markdown = false
  private var selecting = false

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
      source.toggle()
      selection = nil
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
    let editor = next.editor
    let renderer = context.workspaceMarkdownRenderer
    let rich =
      next.isMarkdown && renderer != nil
      && editor.initialByteCount <= WorkspaceMarkdownFileRouting.richLimit
    updateConflict(editor)
    updateSaveBar(editor, rich: rich)
    markdown = next.isMarkdown && (!rich || source)
    display(toolbar, when: markdown)
    if markdown { toolbar.show(controller, formatting: true, context: context) }
    if rich, !source, let renderer {
      let view =
        content as? WorkspaceRichMarkdownEditor ?? WorkspaceRichMarkdownEditor(frame: .zero)
      installChild(&content, view)
      view.show(next, renderer: renderer, context: context) { [weak self] in self?.select($0) }
    } else {
      let view = content as? CodeEditorPane ?? CodeEditorPane(frame: .zero)
      installChild(&content, view)
      CodeEditorTextView(
        editor: editor, language: next.language, controller: controller,
        copiesMarkdown: next.isMarkdown, citedLine: next.focusedComment?.line ?? next.citedLine
      ) { [weak self] in self?.select($0) }.update(view, context: context)
    }
    updateSelection()
  }

  private func updateConflict(_ editor: FileEditor) {
    display(conflict, when: editor.conflict != nil)
    guard let current = editor.conflict else { return }
    let removed = current.latest == nil
    load.rename(removed ? "Discard Mine" : "Load Latest")
    conflict.show(
      removed
        ? "This file was deleted or replaced while you were editing."
        : "This file was modified externally while you were editing.",
      symbol: "exclamationmark.triangle.fill", color: .systemOrange, controls: [keep, load],
      context: context)
    conflict.setSurface(background: NativeColor.systemOrange.withAlphaComponent(0.12))
    (load.isEnabled, keep.isEnabled) = (context.isEnabled, context.isEnabled)
  }

  private func updateSaveBar(_ editor: FileEditor, rich: Bool) {
    toggle.rename(source ? "Formatted Editor" : "Edit Markdown Source")
    toggle.setHelp(
      source ? "Return to formatted editing" : "Select and edit across the entire Markdown file")
    toggle.isEnabled = context.isEnabled
    revert.isEnabled = context.isEnabled && editor.isDirty && editor.status != .saving
    save.isEnabled = revert.isEnabled && editor.conflict == nil
    saveBar.showStatus(
      editor.status, controls: rich ? [toggle, revert, save] : [revert, save], context: context)
  }

  private func select(_ next: NSRange?) {
    guard next != selection else { return }
    selection = next
    updateSelection()
    requestLayout()
  }

  private func selectedSpan(_ editor: FileEditor) -> FileTextSpan? {
    guard let selection, let range = Range(selection, in: editor.text) else { return nil }
    return FileTextSpan.selection(range, in: editor.text, path: editor.path, crlf: editor.usesCRLF)
  }

  private func updateSelection() {
    guard let model, let review = model.review, let span = selectedSpan(model.editor) else {
      selecting = false
      selectionBar.removeFromSuperview()
      return
    }
    selecting = true
    display(selectionBar, when: true)
    let commands = FileSpanCommand.available(
      for: span, review: review, commentDisabled: model.editor.isDirty, comment: model.comment)
    let buttons: [WorkspaceButton] = commands.map { item in
      let button =
        selectionButtons[item.id]
        ?? WorkspaceButton(
          String(localized: item.title, locale: context.locale), symbol: item.symbol, id: item.id)
      selectionButtons[item.id] = button
      button.isEnabled = context.isEnabled && item.enabled
      button.invoke = item.perform
      button.setHelp(String(localized: item.help, locale: context.locale))
      button.setBorderless()
      return button
    }
    selectionBar.show(span.linesTitle.capitalized, controls: buttons, context: context)
  }

  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    var keys = [WorkspaceKeyBinding("s") { [weak self] in self?.saveFile() }]
    if markdown {
      keys.append(WorkspaceKeyBinding("b") { [weak self] in self?.controller.apply(.bold) })
      keys.append(WorkspaceKeyBinding("i") { [weak self] in self?.controller.apply(.italic) })
    }
    return keys
  }

  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    var bottom = bounds.height
    func row(_ view: WorkspaceSurface) {
      let height = view.preferredSize(in: .init(width: width)).height
      view.place(x: 0, y: top, width: width, height: height)
      top += height
    }
    if model?.editor.conflict != nil { row(conflict) }
    row(saveBar)
    if markdown { row(toolbar) }
    if selecting {
      if platformValue(mac: true, touch: false) {
        let height = selectionBar.preferredSize(in: .init(width: width)).height
        bottom -= height
        selectionBar.place(x: 0, y: bottom, width: width, height: height)
      } else {
        row(selectionBar)
      }
    }
    content?.place(x: 0, y: top, width: width, height: bottom - top)
  }
}

private final class EditorBar: WorkspaceMeasuredSurface {
  private let label = WorkspaceLabel(style: .caption)
  private let commands = WorkspaceControlRow(frame: .zero)
  private let icon = WorkspaceSymbol()
  private lazy var saving = LoadingCaptionView(title: "Saving…")
  private var loading = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    commands.trailing = true
    addSubviews([label, commands])
  }

  func showStatus(
    _ status: FileEditor.Status, controls: [WorkspaceButton], context: NativeViewContext
  ) {
    switch status {
    case .clean:
      show("Edits save automatically", symbol: "pencil", controls: controls, context: context)
    case .unsaved:
      show(
        "Unsaved", symbol: "circle.fill", color: .systemOrange, controls: controls, context: context
      )
    case .saving:
      show("Saving…", controls: controls, context: context)
      (loading, label.isHidden) = (true, true)
      display(saving, when: true)
    case .saved:
      show(
        "Saved", symbol: "checkmark.circle", color: .systemGreen, controls: controls,
        context: context)
    case .failed(let message):
      show(
        "Save failed: \(message)", symbol: "exclamationmark.triangle.fill", color: .systemRed,
        controls: controls, context: context)
    }
  }

  func show(
    _ message: String, symbol: String? = nil, color: NativeColor? = nil,
    controls: [WorkspaceButton], context: NativeViewContext
  ) {
    use(context)
    label.isHidden = false
    if loading { saving.removeFromSuperview() }
    (loading, label.value) = (false, message)
    display(icon, when: symbol != nil)
    let tint = color ?? .secondaryLabel
    label.textColor = tint
    if let symbol { icon.show(symbol: symbol, tintColor: tint) } else { icon.image = nil }
    commands.use(context)
    commands.show(controls)
  }

  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let available = max(1, width - 24)
    let symbol: CGFloat = icon.image == nil ? 0 : 22
    let controls = min(available, commands.preferredWidth)
    let actionsHeight = commands.height(for: controls)
    let stacked = controls + 120 + symbol > available
    let textWidth = max(1, available - symbol - (stacked ? 0 : controls + 8))
    let textHeight = loading ? 24 : max(16, label.height(for: textWidth))
    let total = stacked ? textHeight + 6 + actionsHeight : max(textHeight, actionsHeight)
    if place {
      let top = stacked ? 5 : 5 + floor((total - textHeight) / 2)
      if symbol > 0 { position(icon, leading: 12, top: top, width: 16, height: 16) }
      if loading {
        position(saving, leading: 12, top: top, width: min(textWidth, 128), height: textHeight)
      } else {
        position(label, leading: 12 + symbol, top: top, width: textWidth, height: textHeight)
      }
      position(
        commands, leading: width - controls - 12,
        top: 5 + (stacked ? total - actionsHeight : floor((total - actionsHeight) / 2)),
        width: controls, height: actionsHeight)
    }
    return CGSize(width: width, height: total + 10)
  }
}

final class CodeEditorPane: WorkspaceSurface {
  private var coordinator: CodeEditorTextView.Coordinator?
  private var language: SyntaxLanguage?
  private var document: NativeView?

  func show(_ next: CodeEditorTextView) {
    if coordinator?.editor !== next.editor || coordinator?.markdownBlock !== next.markdownBlock
      || coordinator?.markdownDocument !== next.markdownDocument || language != next.language
    {
      language = next.language
      let owner = next.makeCoordinator(scheme: context.colorScheme)
      coordinator = owner
      let view = next.makeEditor(owner)
      view.place(in: bounds)
      installChild(&document, view)
    }
    guard let document, let coordinator else { return }
    next.sync(document, coordinator: coordinator, scheme: context.colorScheme)
  }
}

@MainActor
final class CodeEditorController {
  weak var textView: PlatformTextView?
  var hasKeyboardFocus: Bool { textView?.isFocusedTextView ?? false }
  var selectedRange: NSRange? { textView?.currentSelection }

  func apply(_ format: MarkdownFormat) {
    replace { MarkdownFormatting.apply(format, to: $0, selection: $1) }
  }
  func insertTable(rows: Int, columns: Int) {
    replace { MarkdownTableSource.insertion(rows: rows, columns: columns, into: $0, at: $1) }
  }
  private func replace(_ action: (String, NSRange) -> TextReplacement?) {
    guard let textView, let selectedRange,
      let replacement = action(textView.plainText, selectedRange)
    else { return }
    textView.applyUndoableReplacement(replacement)
  }
}

struct CodeEditorTextView: SurfaceScreen {
  let editor: FileEditor
  let language: SyntaxLanguage?
  let controller: CodeEditorController
  var copiesMarkdown = false
  var markdownDocument: MarkdownEditingDocument?
  var markdownBlock: MarkdownEditingBlock?
  var requestedSelection: MarkdownBlockSelection?
  var focusOnAttach = true
  var findRanges: [NSRange] = []
  var activeFindRange: NSRange?
  var citedLine: UInt64?
  let onSelection: (NSRange?) -> Void

  func render(in surface: CodeEditorPane) { surface.show(self) }

  final class Coordinator: NSObject {
    let highlighter: EditorHighlighter
    let markdownDocument: MarkdownEditingDocument?
    let markdownBlock: MarkdownEditingBlock?
    var editor: FileEditor
    var revision: Int
    var onSelection: (NSRange?) -> Void
    private var lastSelection: NSRange?
    private var appliedLine: UInt64?
    private var appliedSelection: MarkdownBlockSelection?
    weak var undoTextView: PlatformTextView?

    init(
      editor: FileEditor, language: SyntaxLanguage?, scheme: InterfaceScheme,
      onSelection: @escaping (NSRange?) -> Void, markdownDocument: MarkdownEditingDocument? = nil,
      markdownBlock: MarkdownEditingBlock? = nil
    ) {
      (self.markdownDocument, self.markdownBlock, self.editor, self.revision, self.onSelection) = (
        markdownDocument, markdownBlock, editor, editor.textRevision, onSelection
      )
      highlighter = EditorHighlighter(
        language: language, scheme: scheme, markdownEditing: markdownBlock?.isCode == false)
    }

    func load(_ storage: NSTextStorage?) {
      guard let storage else { return }
      storage.delegate = highlighter
      storage.replaceCharacters(
        in: NSRange(location: 0, length: storage.length), with: markdownBlock?.source ?? editor.text
      )
    }

    func textChanged(_ storage: NSTextStorage?) {
      guard let storage else { return }
      if let block = markdownBlock, let document = markdownDocument {
        guard document.blocks.indices.contains(block.id), document.blocks[block.id] === block else {
          return
        }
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
      if let selection, let document = markdownDocument, let block = markdownBlock {
        onSelection(document.rangeInDocument(selection, block: block))
      } else {
        onSelection(selection)
      }
    }

    func revealLine(_ line: UInt64?, in textView: PlatformTextView) {
      guard appliedLine != line else { return }
      appliedLine = line
      guard let line, let slice = FileTextSpan.range(ofLine: line, in: textView.plainText) else {
        return
      }
      let range = NSRange(slice, in: textView.plainText)
      textView.setCurrentSelection(range)
      textView.scrollRangeToVisible(range)
    }

    func select(_ request: MarkdownBlockSelection?, in textView: PlatformTextView) {
      guard request != appliedSelection else { return }
      appliedSelection = request
      guard let request, request.block == markdownBlock?.id,
        NSMaxRange(request.range) <= (markdownBlock?.source.utf16.count ?? 0)
      else { return }
      textView.setCurrentSelection(request.range)
      textView.scrollRangeToVisible(request.range)
    }

    func sync(_ storage: NSTextStorage?, editor: FileEditor, scheme: InterfaceScheme) {
      guard let storage else { return }
      if editor !== self.editor || editor.textRevision != revision {
        (self.editor, revision) = (editor, editor.textRevision)
        storage.replaceCharacters(
          in: NSRange(location: 0, length: storage.length),
          with: markdownBlock?.source ?? editor.text)
      } else if highlighter.update(scheme: scheme) {
        highlighter.highlightInBackground(storage)
      }
    }
  }

  func syncTextView(_ textView: PlatformTextView, coordinator: Coordinator, scheme: InterfaceScheme)
  {
    (coordinator.onSelection, controller.textView) = (onSelection, textView)
    let storage = textView.editorStorage
    coordinator.sync(storage, editor: editor, scheme: scheme)
    coordinator.highlighter.find(findRanges, active: activeFindRange, in: storage)
    coordinator.select(requestedSelection, in: textView)
    coordinator.revealLine(citedLine, in: textView)
  }

  func makeCoordinator(scheme: InterfaceScheme) -> Coordinator {
    Coordinator(
      editor: editor, language: language, scheme: scheme, onSelection: onSelection,
      markdownDocument: markdownDocument, markdownBlock: markdownBlock)
  }
}

final class EditorHighlighter: NSObject, NSTextStorageDelegate {
  nonisolated struct Colored: Sendable {
    var range: NSRange
    var token: SyntaxToken
  }
  static let backgroundThreshold = 4_000
  static var codeFont: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  var baseAttributes: [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: NativeColor.primaryLabel]
  }
  private let markdownEditing: Bool
  private var highlighter: SyntaxHighlighter?
  private var font: NativeFont
  private var colors: [SyntaxToken: NativeColor] = [:]
  private(set) var scheme: InterfaceScheme
  private var findRanges: [NSRange] = []
  private var activeFind: NSRange?
  private var generation = 0
  private var background: Task<Void, Never>?

  init(language: SyntaxLanguage?, scheme: InterfaceScheme, markdownEditing: Bool = false) {
    self.markdownEditing = markdownEditing
    highlighter = language.map(SyntaxHighlighter.init(language:))
    font =
      markdownEditing
      ? .systemFont(ofSize: (14 * CodeTypography.shared.scale).rounded()) : Self.codeFont
    self.scheme = scheme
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
      guard scanned == generation else { return highlightInBackground(storage) }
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
      guard overlap.length > 0 else { continue }
      storage.addAttribute(
        .backgroundColor,
        value: match == activeFind ? WorkspaceMarkdownFind.active : WorkspaceMarkdownFind.passive,
        range: overlap)
    }
  }

  func backgroundScanned() async { await background?.value }

  func textStorage(
    _ textStorage: NSTextStorage, didProcessEditing editedMask: TextEditActions,
    range editedRange: NSRange, changeInLength delta: Int
  ) {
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
    unsafe storage.mutableString.enumerateSubstrings(in: range, options: [.byLines]) {
      line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      for span in highlighter.spans(in: line) {
        guard let color = self.colors[span.token] else { continue }
        storage.addAttribute(
          .foregroundColor, value: color,
          range: NSRange(
            location: lineRange.location + span.range.lowerBound, length: span.range.count))
      }
    }
  }

  private func apply(_ colored: [Colored], to storage: NSTextStorage) {
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    storage.setAttributes(baseAttributes, range: whole)
    if markdownEditing { MarkdownBlockStyle.apply(to: storage, range: whole, font: font) }
    for span in colored where !markdownEditing && NSMaxRange(span.range) <= whole.length {
      if let color = colors[span.token] {
        storage.addAttribute(.foregroundColor, value: color, range: span.range)
      }
    }
    paintFind(in: storage, range: whole)
    storage.endEditing()
  }

  @concurrent
  nonisolated private static func scan(_ text: String, _ highlighter: SyntaxHighlighter) async
    -> [Colored]
  {
    var colored: [Colored] = []
    var offset = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      for span in highlighter.spans(in: String(line)) {
        colored.append(
          Colored(
            range: NSRange(location: offset + span.range.lowerBound, length: span.range.count),
            token: span.token))
      }
      offset += line.utf16.count + 1
    }
    return colored
  }

  private static func colors(_ scheme: InterfaceScheme) -> [SyntaxToken: NativeColor] {
    Dictionary(
      uniqueKeysWithValues: ([.keyword, .string, .comment, .number, .type] as [SyntaxToken]).map {
        ($0, WorkspaceTheme.tokenColor($0, scheme))
      })
  }
}

final class MarkdownCopyTextView: PlatformTextView {
  var copiesMarkdown = false
  var focusWhenAttached = false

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
      guard shouldChangeText(in: replacement.range, replacementString: replacement.text) else {
        return
      }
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
      (textView as? MarkdownCopyTextView)?.copiesMarkdown = copiesMarkdown
      (textView as? MarkdownCopyTextView)?.focusWhenAttached =
        focusOnAttach && markdownBlock != nil && requestedSelection == nil
      (textView.isRichText, textView.importsGraphics, textView.allowsUndo) = (false, false, true)
      (textView.usesFindBar, textView.isIncrementalSearchingEnabled) = (true, true)
      textView.isAutomaticQuoteSubstitutionEnabled = false
      textView.isAutomaticDashSubstitutionEnabled = false
      textView.isAutomaticTextReplacementEnabled = false
      textView.isAutomaticSpellingCorrectionEnabled = false
      textView.isContinuousSpellCheckingEnabled = false
      textView.smartInsertDeleteEnabled = false
      textView.textContainerInset = NSSize(width: 6, height: 8)
      textView.typingAttributes = coordinator.highlighter.baseAttributes
      textView.delegate = coordinator
      coordinator.followUndo(of: textView)
      textView.setAccessibilityIdentifier("workspace.editor")
      unsafe coordinator.load(textView.textStorage)
      controller.textView = textView
      return scrollView
    }

    func sync(_ view: NativeView, coordinator: Coordinator, scheme: InterfaceScheme) {
      guard let textView = (view as? NSScrollView)?.documentView as? NSTextView else { return }
      syncTextView(textView, coordinator: coordinator, scheme: scheme)
    }
  }

  extension CodeEditorTextView.Coordinator: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
      if let textView = notification.object as? NSTextView {
        unsafe textChanged(textView.textStorage)
      }
    }
    func textViewDidChangeSelection(_ notification: Notification) {
      if let textView = notification.object as? NSTextView {
        selectionChanged(textView.selectedRange())
      }
    }
    func followUndo(of textView: NSTextView) {
      undoTextView = textView
      for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
        NotificationCenter.default.addObserver(
          self, selector: #selector(undoChanged(_:)), name: name, object: nil)
      }
    }
    @objc func undoChanged(_ notification: Notification) {
      guard let textView = undoTextView, let manager = notification.object as? UndoManager,
        manager === textView.undoManager, let storage = unsafe textView.textStorage,
        storage.string != (markdownBlock?.source ?? editor.text)
      else { return }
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
      guard
        let start = position(from: beginningOfDocument, offset: replacement.range.location),
        let end = position(from: start, offset: replacement.range.length),
        let range = textRange(from: start, to: end)
      else { return }
      replace(range, withText: replacement.text)
      delegate?.textViewDidChange?(self)
      selectedRange = replacement.selection
      focusKeyboard()
    }
  }

  extension CodeEditorTextView {
    func makeEditor(_ coordinator: Coordinator) -> NativeView {
      let textView = MarkdownCopyTextView()
      textView.copiesMarkdown = copiesMarkdown
      textView.focusWhenAttached =
        focusOnAttach && markdownBlock != nil && requestedSelection == nil
      (textView.autocorrectionType, textView.autocapitalizationType) = (.no, .none)
      (textView.spellCheckingType, textView.smartQuotesType, textView.smartDashesType) = (
        .no, .no, .no
      )
      (textView.smartInsertDeleteType, textView.keyboardDismissMode) = (.no, .interactive)
      textView.alwaysBounceVertical = true
      textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
      textView.typingAttributes = coordinator.highlighter.baseAttributes
      textView.delegate = coordinator
      textView.accessibilityIdentifier = "workspace.editor"
      coordinator.load(textView.textStorage)
      controller.textView = textView
      return textView
    }

    func sync(_ view: NativeView, coordinator: Coordinator, scheme: InterfaceScheme) {
      guard let textView = view as? UITextView else { return }
      syncTextView(textView, coordinator: coordinator, scheme: scheme)
    }
  }

  extension CodeEditorTextView.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { textChanged(textView.textStorage) }
    func textViewDidChangeSelection(_ textView: UITextView) {
      selectionChanged(textView.selectedRange)
    }
  }
#endif
