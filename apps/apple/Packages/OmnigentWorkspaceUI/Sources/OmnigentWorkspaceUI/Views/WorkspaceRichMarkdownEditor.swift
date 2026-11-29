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
  @State private var query = ""
  @State private var showsFind = false
  @FocusState private var findFocused: Bool

  var body: some View {
    ScrollViewReader { proxy in
      let insert: (Int, Int) -> Void = { rows, columns in
        insertTable(rows: rows, columns: columns, using: proxy)
      }
      VStack(spacing: 0) {
        HStack {
          if active != nil {
            MarkdownToolbar(controller: controller, copyDocument: copy, insertTable: insert)
          } else {
            MarkdownTablePicker(insert: insert)
            Button("Copy Markdown", systemImage: "doc.on.doc", action: copy)
              .labelStyle(.iconOnly).accessibilityIdentifier("workspace.editor.copyMarkdown")
          }
          Spacer()
          Button("Find", systemImage: "magnifyingglass") {
            showsFind = true
            findFocused = true
          }
          .labelStyle(.iconOnly).keyboardShortcut("f", modifiers: .command)
        }
        .buttonStyle(.borderless).padding(.horizontal, 8)
        if showsFind {
          HStack {
            TextField("Find in file", text: $query).focused($findFocused)
              .onSubmit { find(using: proxy) }
            Button("Next") { find(using: proxy) }.disabled(query.isEmpty)
            Button("Done") { showsFind = false }
          }.padding(.horizontal, 8)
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
      .onChange(of: query) { requestedSelection = nil }
      .onChange(of: editor.textRevision) {
        active = nil
        document.replace(editor.text)
        setSelection(nil)
      }
    }
  }

  @ViewBuilder private func row(_ block: MarkdownEditingBlock) -> some View {
    let editing = active == block.id
    let action =
      editing
      ? (block.isDiagram ? "Diagram" : "Done")
      : (block.isDiagram || block.isTable ? "Source" : "Edit block")
    VStack(alignment: .leading, spacing: 4) {
      if editing {
        CodeEditorTextView(
          editor: editor, language: .markdown, controller: controller,
          copiesMarkdown: true, markdownDocument: document, markdownBlock: block,
          requestedSelection: requestedSelection, onSelection: setSelection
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
      if !editing && block.isTable {
        WorkspaceMarkdownTable(
          document: document, block: block, editor: editor, renderer: renderer,
          onSelection: setSelection, onRemove: finish
        )
        .id(ObjectIdentifier(block))
      } else if !editing || block.isDiagram {
        renderer.render(block.source).frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect).onTapGesture(count: 2) { begin(block) }
      }
      HStack {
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
  }

  private func begin(_ block: MarkdownEditingBlock) {
    requestedSelection = nil
    active = block.id
    setSelection(nil)
  }

  private func finish() {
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
    let block = document.blocks.first { $0.id == active }
    guard
      let table = document.insertTable(
        rows: rows, columns: columns, editing: block, selection: controller.selectedRange,
        selectedSource: selected)
    else { return }
    active = nil
    requestedSelection = nil
    editor.textEdited { document.source }
    document.rememberTableChange(from: before, editor: editor, undo: undo)
    setSelection(nil)
    Task { @MainActor in proxy.scrollTo(table.id, anchor: .center) }
  }

  private func copy() {
    MarkdownClipboard.copy(document.source, selection: selected ?? NSRange(location: 0, length: 0))
  }

  private func find(using proxy: ScrollViewProxy) {
    if let match = document.nextMatch(query, after: requestedSelection) {
      reveal(match, using: proxy)
    }
  }

  private func reveal(_ match: MarkdownBlockSelection, using proxy: ScrollViewProxy) {
    active = match.block
    requestedSelection = match
    proxy.scrollTo(match.block, anchor: .center)
  }
}
