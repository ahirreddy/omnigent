import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Edits a text file: a highlighted code editor with the save status and Save (Command-S), a
/// banner for a change made elsewhere under unsaved edits, review actions for the selection,
/// and for Markdown the web's formatting toolbar.
struct FileEditorView: WorkspaceScreen {
  let editor: FileEditor
  let language: SyntaxLanguage?
  let isMarkdown: Bool
  let review: FileReviewContext?
  var citedLine: UInt64?
  var focusedComment: FileCommentLine?
  let comment: (FileTextSpan) -> Void

  func makeView() -> NativeView {
    let pane = FileEditorPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FileEditorPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

/// The editor switches presentation in place. Saving, undoing and selecting never replace the field.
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
    #if os(macOS)
      save.keyEquivalent = "s"
      save.keyEquivalentModifierMask = .command
      save.toolTip = "Save (Command-S)"
      revert.toolTip = "Discard unsaved changes"
      for button in [save, revert, toggle] { button.isBordered = false }
    #endif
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func saveFile(force: Bool = false) {
    guard let editor = model?.editor, force || save.isEnabled else { return }
    Task { await editor.save(force: force) }
  }

  func show(_ next: FileEditorView) {
    if model?.editor !== next.editor {
      source = false
      selection = nil
    }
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
      install(view)
      view.show(next, renderer: renderer, context: context) { [weak self] in self?.select($0) }
    } else {
      let view = content as? CodeEditorPane ?? CodeEditorPane(frame: .zero)
      install(view)
      let editor = CodeEditorTextView(
        editor: editor, language: next.language, controller: controller,
        copiesMarkdown: next.isMarkdown, citedLine: next.focusedComment?.line ?? next.citedLine
      ) { [weak self] range in self?.select(range) }
      editor.update(view, context: context)
    }
    updateSelection()
  }

  private func install(_ view: WorkspaceSurface) {
    guard content !== view else { return }
    content?.removeFromSuperview()
    content = view
    addSubview(view)
  }

  private func updateConflict(_ editor: FileEditor) {
    display(conflict, when: editor.conflict != nil)
    guard let current = editor.conflict else { return }
    let removed = current.latest == nil
    load.rename(removed ? "Discard Mine" : "Load Latest")
    let message =
      removed
      ? "This file was deleted or replaced while you were editing."
      : "This file was modified externally while you were editing."
    conflict.show(
      message, symbol: "exclamationmark.triangle.fill", color: .systemOrange,
      controls: [keep, load], context: context)
    #if os(macOS)
      conflict.wantsLayer = true
      conflict.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
    #else
      conflict.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)
    #endif
    load.isEnabled = context.isEnabled
    keep.isEnabled = context.isEnabled
  }

  private func updateSaveBar(_ editor: FileEditor, rich: Bool) {
    toggle.rename(source ? "Formatted Editor" : "Edit Markdown Source")
    #if os(macOS)
      toggle.toolTip =
        source ? "Return to formatted editing" : "Select and edit across the entire Markdown file"
    #endif
    toggle.isEnabled = context.isEnabled
    revert.isEnabled = context.isEnabled && editor.isDirty && editor.status != .saving
    save.isEnabled = revert.isEnabled && editor.conflict == nil
    let buttons = rich ? [toggle, revert, save] : [revert, save]
    saveBar.showStatus(editor.status, controls: buttons, context: context)
  }

  private func select(_ next: NSRange?) {
    guard next != selection else { return }
    selection = next
    updateSelection()
    requestLayout()
  }

  private func selectedSpan(_ editor: FileEditor) -> FileTextSpan? {
    guard let selection else { return nil }
    let text = editor.text
    guard let range = Range(selection, in: text) else { return nil }
    return FileTextSpan.selection(range, in: text, path: editor.path, crlf: editor.usesCRLF)
  }

  private func updateSelection() {
    guard let model, let review = model.review, let span = selectedSpan(model.editor) else {
      selecting = false
      selectionBar.removeFromSuperview()
      return
    }
    let editor = model.editor
    selecting = true
    display(selectionBar, when: true)
    let commands = FileSpanCommand.available(
      for: span, review: review,
      commentDisabled: editor.isDirty, comment: model.comment)
    let buttons: [WorkspaceButton] = commands.map { item in
      let title = String(localized: item.title, locale: context.locale)
      let button =
        selectionButtons[item.id] ?? WorkspaceButton(title, symbol: item.symbol, id: item.id)
      selectionButtons[item.id] = button
      button.isEnabled = context.isEnabled && item.enabled
      button.invoke = item.perform
      let help = String(localized: item.help, locale: context.locale)
      #if os(macOS)
        button.isBordered = false
        button.toolTip = help
      #else
        button.accessibilityHint = help
      #endif
      return button
    }
    selectionBar.show(span.linesTitle.capitalized, controls: buttons, context: context)
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      var keys = [UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(writeFile))]
      if markdown {
        keys.append(UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(bold)))
        keys.append(UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(italic)))
      }
      return keys
    }
    @objc private func writeFile() { saveFile() }
    @objc private func bold() { controller.apply(.bold) }
    @objc private func italic() { controller.apply(.italic) }
  #endif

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
      #if os(macOS)
        let height = selectionBar.preferredSize(in: .init(width: width)).height
        bottom -= height
        selectionBar.place(x: 0, y: bottom, width: width, height: height)
      #else
        row(selectionBar)
      #endif
    }
    content?.place(x: 0, y: top, width: width, height: bottom - top)
  }
}

// MARK: - Editor Bar

/// Status on the leading edge, actions on the trailing edge or below at compact widths.
private final class EditorBar: WorkspaceSurface {
  private let label = WorkspaceLabel(style: .caption)
  private let commands = WorkspaceControlRow(frame: .zero)
  private let icon = WorkspaceSymbol()
  private lazy var saving = LoadingCaptionView(title: "Saving…")
  private var loading = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    commands.trailing = true
    addSubview(label)
    addSubview(commands)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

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
      loading = true
      label.isHidden = true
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
    loading = false
    label.value = message
    display(icon, when: symbol != nil)
    if let symbol { icon.show(symbol: symbol) } else { icon.image = nil }
    #if os(macOS)
      label.textColor = color ?? .secondaryLabelColor
      icon.contentTintColor = color ?? .secondaryLabelColor
    #else
      label.textColor = color ?? .secondaryLabel
      icon.tintColor = color ?? .secondaryLabel
    #endif
    commands.use(context)
    commands.show(controls)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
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

// MARK: - Code Editor Pane

/// The editor retains the text storage, delegate, undo stack, and selection across model updates.
final class CodeEditorPane: WorkspaceSurface {
  private var coordinator: CodeEditorTextView.Coordinator?
  private var language: SyntaxLanguage?
  #if os(macOS)
    private var document: NSScrollView?
  #else
    private var document: UITextView?
  #endif

  func show(_ next: CodeEditorTextView) {
    if coordinator?.editor !== next.editor || coordinator?.markdownBlock !== next.markdownBlock
      || coordinator?.markdownDocument !== next.markdownDocument || language != next.language
    {
      document?.removeFromSuperview()
      language = next.language
      let owner = next.makeCoordinator(scheme: context.colorScheme)
      coordinator = owner
      let view = next.makeEditor(owner)
      document = view
      view.place(in: bounds)
      addSubview(view)
    }
    guard let document, let coordinator else { return }
    next.sync(document, coordinator: coordinator, scheme: context.colorScheme)
  }

  override func placeContents() { document?.place(in: bounds) }
}

// MARK: - Code Editor Text View

#if os(macOS)
  typealias PlatformTextView = NSTextView
#else
  typealias PlatformTextView = UITextView
#endif

/// Drives the editor's text view from outside it: the Markdown toolbar's formats, as undoable
/// edits.
@MainActor
final class CodeEditorController {
  weak var textView: PlatformTextView?

  /// Applies `format` to the selection.
  func apply(_ format: MarkdownFormat) {
    replace { MarkdownFormatting.apply(format, to: $0, selection: $1) }
  }

  var hasKeyboardFocus: Bool {
    guard let textView else { return false }
    #if os(macOS)
      return unsafe textView.window?.firstResponder === textView
    #else
      return textView.isFirstResponder
    #endif
  }

  var selectedRange: NSRange? {
    #if os(macOS)
      textView?.selectedRange()
    #else
      textView?.selectedRange
    #endif
  }

  func insertTable(rows: Int, columns: Int) {
    replace { MarkdownTableSource.insertion(rows: rows, columns: columns, into: $0, at: $1) }
  }

  private func replace(_ action: (String, NSRange) -> TextReplacement?) {
    guard let textView, let selectedRange else { return }
    #if os(macOS)
      guard let replacement = action(textView.string, selectedRange) else { return }
      guard textView.shouldChangeText(in: replacement.range, replacementString: replacement.text)
      else { return }
      unsafe textView.textStorage?.replaceCharacters(in: replacement.range, with: replacement.text)
      textView.didChangeText()
      textView.setSelectedRange(replacement.selection)
      unsafe textView.window?.makeFirstResponder(textView)
    #else
      guard let replacement = action(textView.text, selectedRange) else { return }
      guard
        let start = textView.position(
          from: textView.beginningOfDocument, offset: replacement.range.location),
        let end = textView.position(from: start, offset: replacement.range.length),
        let range = textView.textRange(from: start, to: end)
      else { return }
      textView.replace(range, withText: replacement.text)
      // The editor ignores a repeated report when UIKit already sent one.
      textView.delegate?.textViewDidChange?(textView)
      textView.selectedRange = replacement.selection
      textView.becomeFirstResponder()
    #endif
  }
}

/// The editor's text view (AppKit or UIKit, for undo, find and fast typing in long files) over
/// a ``FileEditor``: typing writes ``FileEditor/text``, and the text view reloads only when the
/// editor's text is replaced (``FileEditor/textRevision``).
struct CodeEditorTextView: WorkspaceScreen {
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
  /// Reports a selection of at least one character, or `nil`.
  let onSelection: (NSRange?) -> Void

  /// Keeps the text view and the editor in step.
  final class Coordinator: NSObject {
    let highlighter: EditorHighlighter
    let markdownDocument: MarkdownEditingDocument?
    let markdownBlock: MarkdownEditingBlock?
    var editor: FileEditor
    var revision: Int
    var onSelection: (NSRange?) -> Void
    private var lastSelection: NSRange?
    #if os(macOS)
      /// The text view whose Undo and Redo this hears.
      weak var undoTextView: NSTextView?
    #endif

    init(
      editor: FileEditor, language: SyntaxLanguage?, scheme: InterfaceScheme,
      onSelection: @escaping (NSRange?) -> Void, markdownDocument: MarkdownEditingDocument? = nil,
      markdownBlock: MarkdownEditingBlock? = nil
    ) {
      self.markdownDocument = markdownDocument
      self.markdownBlock = markdownBlock
      highlighter = EditorHighlighter(
        language: language, scheme: scheme, markdownEditing: markdownBlock?.isCode == false)
      self.editor = editor
      revision = editor.textRevision
      self.onSelection = onSelection
    }

    /// Colors `storage` as it changes and fills it with the editor's text.
    func load(_ storage: NSTextStorage?) {
      guard let storage else { return }
      storage.delegate = highlighter
      storage.replaceCharacters(
        in: NSRange(location: 0, length: storage.length), with: markdownBlock?.source ?? editor.text
      )
    }

    /// Typing: the editor reads `storage` (kept alive here) only when it needs the text.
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
      // A native copy: a bridged string would be slow to compare and hash.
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

    private var appliedLine: UInt64?
    func revealLine(_ line: UInt64?, in textView: PlatformTextView) {
      guard appliedLine != line else { return }
      appliedLine = line
      guard let line else { return }
      #if os(macOS)
        let text = textView.string
      #else
        let text = textView.text ?? ""
      #endif
      guard let slice = FileTextSpan.range(ofLine: line, in: text) else { return }
      let range = NSRange(slice, in: text)
      #if os(macOS)
        textView.setSelectedRange(range)
      #else
        textView.selectedRange = range
      #endif
      textView.scrollRangeToVisible(range)
    }

    private var appliedSelection: MarkdownBlockSelection?
    func select(_ request: MarkdownBlockSelection?, in textView: PlatformTextView) {
      guard request != appliedSelection else { return }
      appliedSelection = request
      guard let request, request.block == markdownBlock?.id,
        NSMaxRange(request.range) <= (markdownBlock?.source.utf16.count ?? 0)
      else { return }
      #if os(macOS)
        textView.setSelectedRange(request.range)
        textView.scrollRangeToVisible(request.range)
      #else
        textView.selectedRange = request.range
        textView.scrollRangeToVisible(request.range)
      #endif
    }

    /// Loads the editor's text into `storage` when it was replaced, or recolors after a theme
    /// change.
    func sync(_ storage: NSTextStorage?, editor: FileEditor, scheme: InterfaceScheme) {
      guard let storage else { return }
      if editor !== self.editor || editor.textRevision != revision {
        self.editor = editor
        revision = editor.textRevision
        // The storage's delegate colors the replaced text.
        storage.replaceCharacters(
          in: NSRange(location: 0, length: storage.length),
          with: markdownBlock?.source ?? editor.text)
      } else if highlighter.update(scheme: scheme) {
        highlighter.highlightInBackground(storage)
      }
    }
  }

  func makeView() -> NativeView {
    let pane = CodeEditorPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? CodeEditorPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  func makeCoordinator(scheme: InterfaceScheme) -> Coordinator {
    Coordinator(
      editor: editor, language: language, scheme: scheme, onSelection: onSelection,
      markdownDocument: markdownDocument, markdownBlock: markdownBlock)
  }
}

#if os(macOS)
  extension CodeEditorTextView {
    func makeEditor(_ coordinator: Coordinator) -> NSScrollView {
      let scrollView = MarkdownCopyTextView.scrollableTextView()
      guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
      (textView as? MarkdownCopyTextView)?.copiesMarkdown = copiesMarkdown
      (textView as? MarkdownCopyTextView)?.focusWhenAttached =
        focusOnAttach && markdownBlock != nil && requestedSelection == nil
      textView.isRichText = false
      textView.importsGraphics = false
      textView.allowsUndo = true
      textView.usesFindBar = true
      textView.isIncrementalSearchingEnabled = true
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

    func sync(_ scrollView: NSScrollView, coordinator: Coordinator, scheme: InterfaceScheme) {
      coordinator.onSelection = onSelection
      guard let textView = scrollView.documentView as? NSTextView else { return }
      controller.textView = textView
      unsafe coordinator.sync(textView.textStorage, editor: editor, scheme: scheme)
      unsafe coordinator.highlighter.find(
        findRanges, active: activeFindRange, in: textView.textStorage)
      coordinator.select(requestedSelection, in: textView)
      coordinator.revealLine(citedLine, in: textView)
    }
  }

  extension CodeEditorTextView.Coordinator: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      unsafe textChanged(textView.textStorage)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      selectionChanged(textView.selectedRange())
    }

    /// Hears the text view's Undo and Redo: AppKit changes the text for them without sending
    /// `textDidChange`, and the editor would go on holding the text from before.
    func followUndo(of textView: NSTextView) {
      undoTextView = textView
      let center = NotificationCenter.default
      for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
        center.addObserver(self, selector: #selector(undoChanged(_:)), name: name, object: nil)
      }
    }

    @objc func undoChanged(_ notification: Notification) {
      guard let textView = undoTextView, let manager = notification.object as? UndoManager,
        manager === textView.undoManager
      else { return }
      // Another view's undo in the same window leaves this text as the editor has it.
      guard let storage = unsafe textView.textStorage,
        storage.string != (markdownBlock?.source ?? editor.text)
      else { return }
      textChanged(storage)
    }
  }
#else
  extension CodeEditorTextView {
    func makeEditor(_ coordinator: Coordinator) -> UITextView {
      let textView = MarkdownCopyTextView()
      textView.copiesMarkdown = copiesMarkdown
      textView.focusWhenAttached =
        focusOnAttach && markdownBlock != nil && requestedSelection == nil
      textView.autocorrectionType = .no
      textView.autocapitalizationType = .none
      textView.spellCheckingType = .no
      textView.smartQuotesType = .no
      textView.smartDashesType = .no
      textView.smartInsertDeleteType = .no
      textView.keyboardDismissMode = .interactive
      textView.alwaysBounceVertical = true
      textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
      textView.typingAttributes = coordinator.highlighter.baseAttributes
      textView.delegate = coordinator
      textView.accessibilityIdentifier = "workspace.editor"
      coordinator.load(textView.textStorage)
      controller.textView = textView
      return textView
    }

    func sync(_ textView: UITextView, coordinator: Coordinator, scheme: InterfaceScheme) {
      coordinator.onSelection = onSelection
      controller.textView = textView
      coordinator.sync(textView.textStorage, editor: editor, scheme: scheme)
      coordinator.highlighter.find(
        findRanges, active: activeFindRange, in: textView.textStorage)
      coordinator.select(requestedSelection, in: textView)
      coordinator.revealLine(citedLine, in: textView)
    }
  }

  extension CodeEditorTextView.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
      textChanged(textView.textStorage)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
      selectionChanged(textView.selectedRange)
    }
  }
#endif

// MARK: - Editor Highlighter

#if os(macOS)
  typealias PlatformColor = NSColor
  typealias PlatformFont = NSFont
  typealias TextEditActions = NSTextStorageEditActions
#else
  typealias PlatformColor = UIColor
  typealias PlatformFont = UIFont
  typealias TextEditActions = NSTextStorage.EditActions
#endif

/// Colors the editor's text as the source view does (``SyntaxHighlighter/spans(in:)`` per
/// line). After a typed edit only the edited lines are colored again, so a keystroke costs one
/// line however long the file is; a whole file (loading, a paste, a theme change) is scanned off
/// the main actor and colored when the scan is done.
final class EditorHighlighter: NSObject, NSTextStorageDelegate {
  /// One colored range of the text.
  nonisolated struct Colored: Sendable {
    var range: NSRange
    var token: SyntaxToken
  }

  /// Edits longer than this (UTF-16 units) are colored in the background.
  static let backgroundThreshold = 4_000

  private let markdownEditing: Bool
  private var highlighter: SyntaxHighlighter?
  private var font: PlatformFont
  private var colors: [SyntaxToken: PlatformColor] = [:]
  private(set) var scheme: InterfaceScheme
  /// Counts character edits, so a background scan of an older text is not applied.
  private var findRanges: [NSRange] = []
  private var activeFind: NSRange?
  private var generation = 0
  private var background: Task<Void, Never>?

  /// A highlighter for `language` (plain text when `nil`).
  init(language: SyntaxLanguage?, scheme: InterfaceScheme, markdownEditing: Bool = false) {
    self.markdownEditing = markdownEditing
    highlighter = language.map { SyntaxHighlighter(language: $0) }
    font =
      markdownEditing
      ? .systemFont(ofSize: (14 * CodeTypography.shared.scale).rounded()) : Self.codeFont
    self.scheme = scheme
    super.init()
    colors = Self.colors(scheme)
  }

  /// The editor's font: the code typography at the source view's size.
  static var codeFont: PlatformFont {
    CodeTypography.shared.nativeFont(size: 12)
  }

  /// The attributes of uncolored text.
  var baseAttributes: [NSAttributedString.Key: Any] {
    #if os(macOS)
      [.font: font, .foregroundColor: NSColor.textColor]
    #else
      [.font: font, .foregroundColor: UIColor.label]
    #endif
  }

  /// Switches to `scheme`'s colors; the caller colors the whole text again.
  func update(scheme: InterfaceScheme) -> Bool {
    guard scheme != self.scheme else { return false }
    self.scheme = scheme
    colors = Self.colors(scheme)
    return true
  }

  /// Scans all of `storage` off the main actor and colors it when done; an edit made meanwhile
  /// starts the scan again.
  func highlightInBackground(_ storage: NSTextStorage) {
    background?.cancel()
    guard let highlighter else { return }
    let scanned = generation
    let text = storage.string
    background = Task { [weak self, weak storage] in
      let colored = await Self.scan(text, highlighter)
      guard !Task.isCancelled, let self, let storage else { return }
      guard scanned == self.generation else { return self.highlightInBackground(storage) }
      self.apply(colored, to: storage)
    }
  }

  func find(_ ranges: [NSRange], active: NSRange?, in storage: NSTextStorage?) {
    guard let storage, ranges != findRanges || active != activeFind else { return }
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    if !findRanges.isEmpty { storage.removeAttribute(.backgroundColor, range: whole) }
    findRanges = ranges
    activeFind = active
    paintFind(in: storage, range: whole)
    storage.endEditing()
  }

  private func paintFind(in storage: NSTextStorage, range: NSRange) {
    for match in findRanges {
      let overlap = NSIntersectionRange(match, range)
      guard overlap.length > 0 else { continue }
      let color = match == activeFind ? WorkspaceMarkdownFind.active : WorkspaceMarkdownFind.passive
      storage.addAttribute(.backgroundColor, value: color, range: overlap)
    }
  }

  /// Waits for a background scan, for tests.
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
    let text = storage.mutableString
    unsafe text.enumerateSubstrings(in: range, options: [.byLines]) { line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      for span in highlighter.spans(in: line) {
        guard let color = self.colors[span.token] else { continue }
        let spanRange = NSRange(
          location: lineRange.location + span.range.lowerBound, length: span.range.count)
        storage.addAttribute(.foregroundColor, value: color, range: spanRange)
      }
    }
  }

  private func apply(_ colored: [Colored], to storage: NSTextStorage) {
    let whole = NSRange(location: 0, length: storage.length)
    storage.beginEditing()
    storage.setAttributes(baseAttributes, range: whole)
    if markdownEditing { MarkdownBlockStyle.apply(to: storage, range: whole, font: font) }
    for span in colored where !markdownEditing && NSMaxRange(span.range) <= whole.length {
      guard let color = colors[span.token] else { continue }
      storage.addAttribute(.foregroundColor, value: color, range: span.range)
    }
    paintFind(in: storage, range: whole)
    storage.endEditing()
  }

  /// The colored ranges of `text`, line by line, in UTF-16 offsets.
  @concurrent
  nonisolated
    private static func scan(_ text: String, _ highlighter: SyntaxHighlighter) async -> [Colored]
  {
    var colored: [Colored] = []
    var offset = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(line)
      for span in highlighter.spans(in: line) {
        colored.append(
          Colored(
            range: NSRange(location: offset + span.range.lowerBound, length: span.range.count),
            token: span.token))
      }
      offset += line.utf16.count + 1
    }
    return colored
  }

  private static func colors(_ scheme: InterfaceScheme) -> [SyntaxToken: PlatformColor] {
    let tokens: [SyntaxToken] = [.keyword, .string, .comment, .number, .type]
    return Dictionary(
      uniqueKeysWithValues: tokens.map {
        ($0, WorkspaceTheme.tokenColor($0, scheme))
      })
  }
}
