import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct MarkdownBlockDisplay {
  let document: MarkdownEditingDocument
  let block: MarkdownEditingBlock
  let editor: FileEditor
  let renderer: WorkspaceMarkdownRenderer
  let controller: CodeEditorController
  let editing: Bool
  let finding: Bool
  let selection: MarkdownBlockSelection?
  let marks: [NSRange]
  let current: NSRange?
  let sourceMatch: Bool
  let query: String
  let onSelection: (NSRange?) -> Void
  let begin: () -> Void
  let finish: () -> Void

  var sourceMarks: Bool {
    !editing && !marks.isEmpty
      && (current != nil || sourceMatch || (!block.isTable && renderer.renderMatches == nil))
  }
}

final class MarkdownBlockView: WorkspaceSurface, PreviewSectionViewport {
  private let action = WorkspaceButton("", iconOnly: true)
  private let caption = WorkspaceButton("")
  private var displaysText = false
  private var source: CodeEditorPane?
  private var sourceHeight: CGFloat = 0
  private var marked: WorkspaceLabel?
  private var table: MarkdownGrid?
  private var preview: NativeView?
  private var cache: Rendered?
  private var begin: (() -> Void)?
  private var viewport: CGRect?

  private struct Rendered: Equatable {
    let text: String
    let renderer: String
    let query: String?
    let dark: Bool
    let size: InterfaceTextSize
    let rtl: Bool
    let enabled: Bool
  }

  func visible(in rect: CGRect) {
    viewport = rect
    if let table { table.visible(in: rect.offsetBy(dx: 0, dy: -table.frame.minY)) }
  }

  func show(_ model: MarkdownBlockDisplay) {
    begin = model.begin
    if model.editing {
      edit(model)
    } else {
      source?.removeFromSuperview()
      source = nil
    }
    if model.sourceMarks {
      showMarks(model)
    } else {
      marked?.removeFromSuperview()
      marked = nil
    }
    if !model.editing && model.block.isTable {
      showTable(model)
    } else {
      table?.removeFromSuperview()
      table = nil
    }
    if table == nil && (!model.editing || model.block.isDiagram) {
      render(model)
    } else {
      preview?.removeFromSuperview()
      preview = nil
      cache = nil
    }
    updateAction(model)
    invalidateMeasurement()
  }

  private func edit(_ model: MarkdownBlockDisplay) {
    let editor = source ?? CodeEditorPane(frame: .zero)
    let code = CodeEditorTextView(
      editor: model.editor, language: .markdown, controller: model.controller,
      copiesMarkdown: true, markdownDocument: model.document, markdownBlock: model.block,
      requestedSelection: model.selection, focusOnAttach: !model.finding,
      findRanges: model.marks, activeFindRange: model.current, onSelection: model.onSelection)
    code.update(editor, context: context)
    let label = model.block.isDiagram ? "Diagram source" : "Edit Markdown block"
    editor.identify(nil, label: label)
    let lines = model.block.source.split(separator: "\n", omittingEmptySubsequences: false).count
    sourceHeight = max(66, min(540, CGFloat(lines) * 22 + 24))
    source = editor
    display(editor, when: true)
  }

  private func showMarks(_ model: MarkdownBlockDisplay) {
    let text = model.block.source
    let value = WorkspaceMarkdownFind.marking(
      AttributedString(text), source: text, ranges: model.marks, current: model.current)
    let label = WorkspaceLabel(inline: value)
    label.font = WorkspaceTextStyle.code.font
    label.identify("workspace.markdown.find-source.\(model.block.id)")
    marked?.removeFromSuperview()
    marked = label
    addSubview(label)
  }

  private func showTable(_ model: MarkdownBlockDisplay) {
    let view = table ?? MarkdownGrid(frame: .zero)
    table = view
    display(view, when: true)
    WorkspaceMarkdownTable(
      document: model.document, block: model.block, editor: model.editor, renderer: model.renderer,
      findQuery: model.marks.isEmpty ? nil : model.query, onSelection: model.onSelection,
      onRemove: model.finish
    ).update(view, context: context)
  }

  private func render(_ model: MarkdownBlockDisplay) {
    let query = !model.editing && !model.marks.isEmpty && !model.sourceMarks ? model.query : nil
    let next = Rendered(
      text: model.block.source, renderer: model.renderer.id, query: query,
      dark: context.isDark, size: context.dynamicTypeSize, rtl: rtl, enabled: context.isEnabled)
    guard cache != next else { return }
    cache = next
    let view: NativeView
    if let query, let renderMatches = model.renderer.renderMatches {
      view = renderMatches(next.text, query, context)
    } else {
      view = model.renderer.render(next.text, context)
    }
    preview?.removeFromSuperview()
    preview = view
    addSubview(view)
    #if os(macOS)
      let tap = NSClickGestureRecognizer(target: self, action: #selector(doubleClick))
      tap.numberOfClicksRequired = 2
      tap.delaysPrimaryMouseButtonEvents = false
    #else
      let tap = UITapGestureRecognizer(target: self, action: #selector(doubleClick))
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      view.isUserInteractionEnabled = true
    #endif
    view.addGestureRecognizer(tap)
  }

  @objc private func doubleClick() {
    if context.isEnabled && source == nil { begin?() }
  }

  private func updateAction(_ model: MarkdownBlockDisplay) {
    let block = model.block
    displaysText = block.isDiagram || block.isTable || model.editing
    let title =
      model.editing
      ? (block.isDiagram ? "Diagram" : "Done")
      : (block.isDiagram || block.isTable ? "Source" : "Edit block")
    let button = displaysText ? caption : action
    display(caption, when: displaysText)
    display(action, when: !displaysText)
    button.rename(title)
    button.setSymbol(model.editing ? "checkmark" : "square.and.pencil")
    button.invoke = model.editing ? model.finish : model.begin
    button.isEnabled = context.isEnabled
    button.identify("workspace.editor.block.\(block.id)")
    #if os(macOS)
      button.isBordered = false
      button.controlSize = .small
      button.imagePosition = displaysText ? .imageLeading : .imageOnly
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
    var top: CGFloat = 0
    func row(_ child: NativeView, height: CGFloat? = nil) {
      let measured = height ?? child.contentSizeThatFits(width: width).height
      if place { child.place(x: 0, y: top, width: width, height: measured) }
      top += measured + 4
    }
    if let source { row(source, height: sourceHeight) }
    if let marked { row(marked) }
    if let preview { row(preview) }
    if let table {
      row(table)
      if place, let viewport { visible(in: viewport) }
    }
    let button = displaysText ? caption : action
    let height = max(22, button.intrinsicContentSize.height)
    let size = min(width, max(24, button.intrinsicContentSize.width))
    if place { position(button, leading: width - size, top: top, width: size, height: height) }
    return CGSize(width: width, height: top + height)
  }
}
