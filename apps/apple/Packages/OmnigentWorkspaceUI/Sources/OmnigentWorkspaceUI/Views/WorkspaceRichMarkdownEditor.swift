import SwiftUI

/// The native Markdown renderer and keyboard editor share the same source blocks.
struct WorkspaceRichMarkdownEditor: View {
  let editor: FileEditor
  let renderer: WorkspaceMarkdownRenderer
  let focusedComment: FileCommentLine?
  let onSelection: (NSRange?) -> Void
  @State private var requestedSelection: MarkdownBlockSelection?
  @Environment(\.undoManager) private var undo
  @State private var document = MarkdownEditingDocument()
  @State private var hasLoaded = false
  @State private var active: Int?
  @State private var controller = CodeEditorController()
  @State private var selected: NSRange?
  @State private var found = MarkdownFindResults()
  @State private var findSelection: MarkdownBlockSelection?
  @State private var findRequest: Int?

  var body: some View {
    ScrollViewReader { proxy in
      let insert: (Int, Int) -> Void = { rows, columns in
        insertTable(rows: rows, columns: columns, using: proxy)
      }
      VStack(spacing: 0) {
        HStack {
          if active != nil || findSelection != nil {
            MarkdownToolbar(controller: controller, copyDocument: copy, insertTable: insert)
          } else {
            MarkdownTablePicker(insert: insert)
            Button("Copy Markdown", systemImage: "doc.on.doc", action: copy)
              .labelStyle(.iconOnly).accessibilityIdentifier("workspace.editor.copyMarkdown")
          }
          Spacer()
          Button("Find", systemImage: "magnifyingglass") {
            findRequest = (findRequest ?? 0) + 1
          }
          .labelStyle(.iconOnly).keyboardShortcut("f", modifiers: .command)
        }
        .buttonStyle(.borderless).padding(.horizontal, 8)
        if let findRequest {
          MarkdownEditorFindBar(
            request: findRequest, document: document, controller: controller, results: $found
          ) {
            findSelection = $0
            if let block = $0?.block { proxy.scrollTo(block, anchor: .center) }
          } close: {
            findSelection = nil
            self.findRequest = nil
          }
        }
        Divider()
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(document.blocks) { block in row(block).id(block.id) }
          }
          .frame(maxWidth: 760, alignment: .leading).padding(16)
          .frame(maxWidth: .infinity)
        }
      }
      .onAppear {
        if !hasLoaded {
          hasLoaded = true
          document.replace(editor.text)
          if editor.text.isEmpty {
            active = document.blocks.first?.id
          } else if let empty = document.blocks.first(where: \.startsInSource) {
            active = empty.id
          }
          if let focusedComment, let match = document.selection(for: focusedComment) {
            reveal(match, using: proxy)
          }
        }
      }
      .onChange(of: focusedComment, initial: true) {
        if let focusedComment, let match = document.selection(for: focusedComment) {
          reveal(match, using: proxy)
        }
      }
      .onChange(of: findRequest) { if findRequest == nil { found = MarkdownFindResults() } }
      .onChange(of: editor.textRevision) {
        active = nil
        findSelection = nil
        requestedSelection = nil
        document.replace(editor.text)
        setSelection(nil)
      }
    }
  }

  @ViewBuilder private func row(_ block: MarkdownEditingBlock) -> some View {
    let editing = (findSelection?.block ?? active) == block.id
    let marks = findRequest == nil ? [] : found.ranges[block.id] ?? []
    let current = found.active?.block == block.id ? found.active?.range : nil
    let sourceMarks =
      !editing && !marks.isEmpty
      && (current != nil || found.sourceBlocks.contains(block.id)
        || (!block.isTable && renderer.renderMatches == nil))
    VStack(alignment: .leading, spacing: 4) {
      if editing {
        sourceEditor(block, marks: marks, current: current)
      }
      if sourceMarks {
        Text(
          WorkspaceMarkdownFind.marking(
            AttributedString(block.source), source: block.source, ranges: marks, current: current)
        )
        .font(.system(.body, design: .monospaced)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("workspace.markdown.find-source.\(block.id)")
      }
      if !editing && block.isTable {
        WorkspaceMarkdownTable(
          document: document, block: block, editor: editor, renderer: renderer,
          findQuery: marks.isEmpty ? nil : found.query,
          onSelection: setSelection, onRemove: finish
        )
        .id(ObjectIdentifier(block))
      } else if !editing || block.isDiagram {
        let rendered =
          !editing && !marks.isEmpty && !sourceMarks
          ? renderer.renderMatches?(block.source, found.query) : nil
        (rendered ?? renderer.render(block.source)).frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect).onTapGesture(count: 2) { begin(block) }
      }
      blockAction(block, editing: editing)
    }
  }

  private func blockAction(_ block: MarkdownEditingBlock, editing: Bool) -> some View {
    let action =
      editing
      ? (block.isDiagram ? "Diagram" : "Done")
      : (block.isDiagram || block.isTable ? "Source" : "Edit block")
    return HStack {
      Spacer()
      let button = Button(action, systemImage: editing ? "checkmark" : "square.and.pencil") {
        if editing { finish() } else { begin(block) }
      }
      .buttonStyle(.borderless).font(.caption)
      .help(action)
      .accessibilityIdentifier("workspace.editor.block.\(block.id)")
      if block.isDiagram || block.isTable || editing {
        button
      } else {
        button.labelStyle(.iconOnly)
      }
    }
  }

  private func sourceEditor(_ block: MarkdownEditingBlock, marks: [NSRange], current: NSRange?)
    -> some View
  {
    CodeEditorTextView(
      editor: editor, language: .markdown, controller: controller,
      copiesMarkdown: true, markdownDocument: document, markdownBlock: block,
      requestedSelection: findSelection ?? requestedSelection,
      focusOnAttach: findRequest == nil, findRanges: marks,
      activeFindRange: current,
      onSelection: setSelection
    )
    .id(ObjectIdentifier(block))
    .frame(
      minHeight: 66,
      idealHeight: min(
        540,
        CGFloat(block.source.split(separator: "\n", omittingEmptySubsequences: false).count)
          * 22 + 24)
    )
    .accessibilityLabel(block.isDiagram ? "Diagram source" : "Edit Markdown block")
  }

  private func begin(_ block: MarkdownEditingBlock) {
    findSelection = nil
    findRequest = nil
    requestedSelection = nil
    active = block.id
    setSelection(nil)
  }

  private func finish() {
    findSelection = nil
    requestedSelection = nil
    active = nil
    document.replace(document.source)
    setSelection(nil)
  }

  private func setSelection(_ range: NSRange?) {
    selected = range
    onSelection(range)
  }

  private func insertTable(rows: Int, columns: Int, using proxy: ScrollViewProxy) {
    let before = document.source
    let block = document.blocks.first { $0.id == (findSelection?.block ?? active) }
    guard
      let table = document.insertTable(
        rows: rows, columns: columns, editing: block, selection: controller.selectedRange,
        selectedSource: selected)
    else { return }
    active = nil
    findSelection = nil
    requestedSelection = nil
    editor.textEdited { document.source }
    document.rememberTableChange(from: before, editor: editor, undo: undo)
    setSelection(nil)
    Task { @MainActor in proxy.scrollTo(table.id, anchor: .center) }
  }

  private func copy() {
    MarkdownClipboard.copy(document.source, selection: selected ?? NSRange(location: 0, length: 0))
  }

  private func reveal(_ match: MarkdownBlockSelection, using proxy: ScrollViewProxy) {
    findSelection = nil
    active = match.block
    requestedSelection = match
    proxy.scrollTo(match.block, anchor: .center)
  }
}
