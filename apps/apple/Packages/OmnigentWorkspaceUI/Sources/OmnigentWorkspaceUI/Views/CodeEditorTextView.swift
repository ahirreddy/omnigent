import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias PlatformTextView = NSTextView
#else
  import UIKit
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
