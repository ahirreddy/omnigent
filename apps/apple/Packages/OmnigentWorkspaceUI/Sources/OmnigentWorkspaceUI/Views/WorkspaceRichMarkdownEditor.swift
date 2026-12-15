import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only the active block owns a text editor. Rendered groups are retained while they are visible.
final class WorkspaceRichMarkdownEditor: WorkspaceSurface {
  private let toolbar = MarkdownToolbar(frame: .zero)
  private let find = MarkdownEditorFindBar()
  private let sections = PreviewSections(frame: .zero)
  private let controller = CodeEditorController()
  private let document = MarkdownEditingDocument()
  private let observation = NativeObservation()
  private var editor: FileEditor?
  private var renderer: WorkspaceMarkdownRenderer?
  private var selected: NSRange?
  private var active: Int?
  private var requested: MarkdownBlockSelection?
  private var finding = false
  private var match: MarkdownBlockSelection?
  private var onSelection: ((NSRange?) -> Void)?
  private var revision = 0
  private var focusedComment: FileCommentLine?
  private var identities: [ObjectIdentifier] = []
  private var pendingReveal: Int?

  override init(frame: CGRect) {
    super.init(frame: frame)
    toolbar.copyDocument = { [weak self] in self?.copyMarkdown() }
    toolbar.insertTable = { [weak self] rows, columns in self?.insert(rows, columns) }
    toolbar.find = { [weak self] in self?.openFind() }
    find.update = { [weak self] results, reveal in
      guard let self else { return }
      if reveal {
        match = results.active
        if let match { pendingReveal = match.block }
      }
      render()
    }
    find.close = { [weak self] in self?.closeFind() }
    addSubview(toolbar)
    addSubview(sections)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ model: FileEditorView, renderer: WorkspaceMarkdownRenderer, context: NativeViewContext,
    selection: @escaping (NSRange?) -> Void
  ) {
    use(context)
    onSelection = selection
    let initial = editor !== model.editor
    self.renderer = renderer
    editor = model.editor
    if initial || revision != model.editor.textRevision {
      revision = model.editor.textRevision
      active = nil
      requested = nil
      match = nil
      document.replace(model.editor.text)
      select(nil)
      if initial {
        active =
          model.editor.text.isEmpty
          ? document.blocks.first?.id : document.blocks.first(where: \.startsInSource)?.id
      }
    }
    if initial || focusedComment != model.focusedComment {
      focusedComment = model.focusedComment
      if let focusedComment, let target = document.selection(for: focusedComment) {
        match = nil
        active = target.block
        requested = target
        pendingReveal = target.block
      }
    }
    if finding { find.view.use(context) }
    observation.bind { [document] in
      document.blocks.map(ObjectIdentifier.init)
    } update: { [weak self] _ in
      self?.render()
    }
  }

  private func render() {
    let blocks = document.blocks
    let editing = match?.block ?? active
    toolbar.show(controller, formatting: editing != nil, context: context)
    sections.retainedIndex = editing
    let nextIDs = blocks.map(ObjectIdentifier.init)
    if identities != nextIDs {
      identities = nextIDs
      sections.show(
        count: blocks.count, spacing: 10, padding: 16, maximumWidth: 792,
        estimate: 128, context: context
      ) { [weak self] index in
        let view = MarkdownBlockView(frame: .zero)
        self?.update(view, index: index)
        return view
      }
    } else {
      for (index, child) in sections.visibleItems {
        if let view = child as? MarkdownBlockView { update(view, index: index) }
      }
    }
    requestLayout()
    if let target = pendingReveal {
      pendingReveal = nil
      DispatchQueue.main.async { [weak self] in self?.sections.reveal(target, center: true) }
    }
  }

  private func update(_ view: MarkdownBlockView, index: Int) {
    guard let editor, let renderer, document.blocks.indices.contains(index) else { return }
    let block = document.blocks[index]
    let selection = match ?? requested
    let marks = find.results.ranges[block.id] ?? []
    let current = find.results.active
    let display = MarkdownBlockDisplay(
      document: document, block: block, editor: editor, renderer: renderer, controller: controller,
      editing: block.id == (match?.block ?? active), finding: finding,
      selection: selection, marks: marks,
      current: current?.block == block.id ? current?.range : nil,
      sourceMatch: find.results.sourceBlocks.contains(block.id), query: find.results.query,
      onSelection: { [weak self] in self?.select($0) },
      begin: { [weak self] in self?.begin(block) }, finish: { [weak self] in self?.finish() })
    view.bind(context) { [weak view] in view?.show(display) }
  }

  private func begin(_ block: MarkdownEditingBlock) {
    if finding { find.dismiss() }
    finding = false
    match = nil
    requested = nil
    active = block.id
    select(nil)
    render()
  }

  private func finish() {
    match = nil
    requested = nil
    active = nil
    document.replace(document.source)
    select(nil)
    render()
  }

  private func select(_ range: NSRange?) {
    selected = range
    onSelection?(range)
  }

  private func copyMarkdown() {
    MarkdownClipboard.copy(document.source, selection: selected ?? NSRange(location: 0, length: 0))
  }

  private func insert(_ rows: Int, _ columns: Int) {
    guard let editor else { return }
    let before = document.source
    let block = document.blocks.first { $0.id == (match?.block ?? active) }
    guard
      let table = document.insertTable(
        rows: rows, columns: columns, editing: block, selection: controller.selectedRange,
        selectedSource: selected)
    else { return }
    active = nil
    match = nil
    requested = nil
    editor.textEdited { [document] in document.source }
    document.rememberTableChange(from: before, editor: editor, undo: undoManager)
    select(nil)
    pendingReveal = table.id
    render()
  }

  @objc private func openFind() {
    finding = true
    display(find.view, when: true)
    find.open(document, controller: controller, context: context)
  }

  private func closeFind() {
    match = nil
    finding = false
    find.dismiss()
    render()
  }

  #if os(iOS)
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(openFind)),
        UIKeyCommand(input: "g", modifierFlags: .command, action: #selector(nextMatch)),
        UIKeyCommand(
          input: "g", modifierFlags: [.command, .shift], action: #selector(previousMatch)),
        UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(bold)),
        UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(italic)),
      ]
    }
    @objc private func nextMatch() { find.step(true) }
    @objc private func previousMatch() { find.step(false) }
    @objc private func bold() { controller.apply(.bold) }
    @objc private func italic() { controller.apply(.italic) }
  #endif

  override func placeContents() {
    let width = bounds.width
    var top = toolbar.preferredSize(in: .init(width: width)).height
    toolbar.place(x: 0, y: 0, width: width, height: top)
    if finding {
      let height = find.view.preferredSize(in: .init(width: width)).height
      find.view.place(x: 0, y: top, width: width, height: height)
      top += height
    }
    sections.place(x: 0, y: top, width: width, height: bounds.height - top)
  }
}
