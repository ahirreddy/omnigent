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
