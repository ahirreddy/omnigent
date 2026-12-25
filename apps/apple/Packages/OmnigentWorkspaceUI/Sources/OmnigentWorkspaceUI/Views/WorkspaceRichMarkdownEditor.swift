public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import cmark_gfm
import cmark_gfm_extensions

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class WorkspaceRichMarkdownEditor: WorkspaceSurface {
  private let toolbar = MarkdownToolbar(frame: .zero), findBar = WorkspaceFindBar("Find in file", prefix: "workspace.markdown.find")
  private let sections = PreviewSections(frame: .zero), controller = CodeEditorController(), document = MarkdownEditingDocument()
  private let observation = NativeObservation(), findObservation = NativeObservation()
  private var editor: FileEditor?, renderer: WorkspaceMarkdownRenderer?, selected: NSRange?, active: Int?, pendingReveal: Int?
  private var requested: MarkdownBlockSelection?, match: MarkdownBlockSelection?, focusedComment: FileCommentLine?
  private var finding = false, findIndex = 0, revision = 0, findResults = MarkdownFindResults()
  private var onSelection: ((NSRange?) -> Void)?, identities: [ObjectIdentifier] = []
  override init(frame: CGRect) {
    super.init(frame: frame)
    (toolbar.copyDocument, toolbar.insertTable, toolbar.find) = ({ [weak self] in self?.copyMarkdown() }, { [weak self] in self?.insert($0, $1) }, { [weak self] in self?.openFind() })
    (findBar.step, findBar.close) = ({ [weak self] in self?.stepFind($0) }, { [weak self] in self?.closeFind() })
    findBar.field.changed = { [weak self] _ in
      self?.findIndex = 0
      self?.refreshFind(reveal: true)
    }
    findBar.configureShortcuts()
    addSubviews([toolbar, sections])
  }
  func show(_ model: FileEditorView, renderer: WorkspaceMarkdownRenderer, context: NativeViewContext, selection: @escaping (NSRange?) -> Void) {
    use(context)
    let initial = editor !== model.editor
    (onSelection, self.renderer, editor) = (selection, renderer, model.editor)
    if initial || revision != model.editor.textRevision {
      (revision, active, requested, match) = (model.editor.textRevision, nil, nil, nil)
      document.replace(model.editor.text)
      select(nil)
      if initial { active = model.editor.text.isEmpty ? document.blocks.first?.id : document.blocks.first(where: \.startsInSource)?.id }
    }
    if initial || focusedComment != model.focusedComment {
      focusedComment = model.focusedComment
      if let focusedComment, let target = document.selection(for: focusedComment) { (match, active, requested, pendingReveal) = (nil, target.block, target, target.block) }
    }
    if finding { findBar.use(context) }
    observation.bind { [document] in document.blocks.map(ObjectIdentifier.init) } update: { [weak self] _ in self?.render() }
  }
  private func render() {
    let blocks = document.blocks, editing = match?.block ?? active, nextIDs = blocks.map(ObjectIdentifier.init)
    toolbar.show(controller, formatting: editing != nil, context: context)
    sections.retainedIndex = editing
    if identities != nextIDs {
      identities = nextIDs
      sections.show(count: blocks.count, spacing: 10, padding: 16, maximumWidth: 792, estimate: 128, context: context) { [weak self] index in
        let view = MarkdownBlockView(frame: .zero)
        self?.update(view, index: index)
        return view
      }
    } else {
      for (index, child) in sections.visibleItems { if let view = child as? MarkdownBlockView { update(view, index: index) } }
    }
    requestLayout()
    if let target = pendingReveal {
      pendingReveal = nil
      DispatchQueue.main.async { [weak self] in self?.sections.reveal(target, center: true) }
    }
  }
  private func update(_ view: MarkdownBlockView, index: Int) {
    guard let editor, let renderer, document.blocks.indices.contains(index) else { return }
    let (block, current) = (document.blocks[index], findResults.active)
    let display = MarkdownBlockDisplay(
      document: document, block: block, editor: editor, renderer: renderer, controller: controller,
      editing: block.id == (match?.block ?? active), finding: finding, selection: match ?? requested,
      marks: findResults.ranges[block.id] ?? [], current: current?.block == block.id ? current?.range : nil,
      sourceMatch: findResults.sourceBlocks.contains(block.id), query: findResults.query,
      onSelection: { [weak self] in self?.select($0) }, begin: { [weak self] in self?.begin(block) }, finish: { [weak self] in self?.finish() })
    view.bind(context) { [weak view] in view?.show(display) }
  }
  private func begin(_ block: MarkdownEditingBlock) {
    if finding { dismissFind() }
    (finding, match, requested, active) = (false, nil, nil, block.id)
    select(nil)
    render()
  }
  private func finish() {
    (match, requested, active) = (nil, nil, nil)
    document.replace(document.source)
    select(nil)
    render()
  }
  private func select(_ range: NSRange?) {
    selected = range
    onSelection?(range)
  }
  private func copyMarkdown() { MarkdownClipboard.copy(document.source, selection: selected ?? NSRange(location: 0, length: 0)) }
  private func insert(_ rows: Int, _ columns: Int) {
    guard let editor else { return }
    let (before, block) = (document.source, document.blocks.first { $0.id == (match?.block ?? active) })
    guard let table = document.insertTable(rows: rows, columns: columns, editing: block, selection: controller.selectedRange, selectedSource: selected) else { return }
    (active, match, requested, pendingReveal) = (nil, nil, nil, table.id)
    editor.textEdited { [document] in document.source }
    document.rememberTableChange(from: before, editor: editor, undo: undoManager)
    select(nil)
    render()
  }
  private func openFind() {
    finding = true
    display(findBar, when: true)
    findBar.use(context)
    findBar.field.focus()
    refreshFind(reveal: true)
  }
  private func closeFind() {
    (match, finding) = (nil, false)
    dismissFind()
    render()
  }
  private func dismissFind() {
    findObservation.cancel()
    for block in document.blocks { block.findProjection = nil }
    (findResults, findIndex, findBar.field.value) = (MarkdownFindResults(), 0, "")
    findBar.removeFromSuperview()
  }
  private func refreshFind(reveal: Bool) {
    var initial = true
    let query = findBar.field.value
    findObservation.bind { [document] in document.blocks.map(\.source) } update: { [weak self] _ in
      guard let self else { return }
      findResults = document.matches(query)
      let count = findResults.ordered.count
      findIndex = count > 0 ? findIndex % count : 0
      publishFind(reveal: initial ? reveal : !controller.hasKeyboardFocus)
      initial = false
    }
  }
  private func stepFind(_ forward: Bool) {
    let count = findResults.ordered.count
    guard count > 0 else { return }
    findIndex = (findIndex + (forward ? 1 : count - 1)) % count
    publishFind(reveal: true)
  }
  private func publishFind(reveal: Bool) {
    let count = findResults.ordered.count
    findResults.active = count > 0 ? findResults.ordered[findIndex] : nil
    findBar.show(findResults.query.isEmpty ? nil : (count > 0 ? "\(findIndex + 1) of \(count)" : "No results"), hasMatches: count > 0, context: findBar.context)
    if reveal {
      match = findResults.active
      if let match { pendingReveal = match.block }
    }
    render()
  }
  override var acceptsTouchFocus: Bool { true }
  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    [
      WorkspaceKeyBinding("f") { [weak self] in self?.openFind() },
      WorkspaceKeyBinding("g") { [weak self] in self?.stepFind(true) },
      WorkspaceKeyBinding("g", shift: true) { [weak self] in self?.stepFind(false) },
      WorkspaceKeyBinding("b") { [weak self] in self?.controller.apply(.bold) },
      WorkspaceKeyBinding("i") { [weak self] in self?.controller.apply(.italic) },
    ]
  }
  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    stackRow(toolbar, top: &top, width: width)
    if finding { stackRow(findBar, top: &top, width: width) }
    sections.place(x: 0, y: top, width: width, height: bounds.height - top)
  }
}
private struct MarkdownBlockDisplay {
  let document: MarkdownEditingDocument, block: MarkdownEditingBlock, editor: FileEditor
  let renderer: WorkspaceMarkdownRenderer, controller: CodeEditorController, editing: Bool, finding: Bool
  let selection: MarkdownBlockSelection?, marks: [NSRange], current: NSRange?, sourceMatch: Bool, query: String
  let onSelection: (NSRange?) -> Void, begin: () -> Void, finish: () -> Void
  var sourceMarks: Bool { !editing && !marks.isEmpty && (current != nil || sourceMatch || (!block.isTable && renderer.renderMatches == nil)) }
}
private final class MarkdownBlockView: WorkspaceMeasuredSurface, PreviewSectionViewport {
  private struct Rendered: Equatable {
    let text: String, renderer: String, query: String?, dark: Bool, size: InterfaceTextSize, rtl: Bool, enabled: Bool
  }
  private let action = WorkspaceButton("", iconOnly: true), caption = WorkspaceButton("")
  private var displaysText = false, sourceHeight: CGFloat = 0, source: CodeEditorPane?, marked: WorkspaceLabel?
  private var table: MarkdownGrid?, preview: NativeView?, cache: Rendered?, viewport: CGRect?
  private var begin: (() -> Void)?, toggleAction: (() -> Void)?
  func visible(in rect: CGRect) {
    viewport = rect
    table?.visible(in: rect.offsetBy(dx: 0, dy: -(table?.frame.minY ?? 0)))
  }
  func show(_ model: MarkdownBlockDisplay) {
    begin = model.begin
    if model.editing { edit(model) } else { installChild(\.source, nil) }
    if model.sourceMarks {
      let text = model.block.source
      let label = WorkspaceLabel(inline: WorkspaceMarkdownFind.marking(AttributedString(text), source: text, ranges: model.marks, current: model.current))
      label.font = WorkspaceTextStyle.code.font
      label.identify("workspace.markdown.find-source.\(model.block.id)")
      installChild(\.marked, label)
    } else { installChild(\.marked, nil) }
    if !model.editing && model.block.isTable {
      WorkspaceMarkdownTable(document: model.document, block: model.block, editor: model.editor, renderer: model.renderer,
        findQuery: model.marks.isEmpty ? nil : model.query, onSelection: model.onSelection, onRemove: model.finish)
        .update(reuseChild(\.table) { MarkdownGrid(frame: .zero) }, context: context)
    } else { installChild(\.table, nil) }
    if table == nil && (!model.editing || model.block.isDiagram) { render(model) }
    else {
      installChild(\.preview, nil)
      cache = nil
    }
    updateAction(model)
    invalidateMeasurement()
  }
  private func edit(_ model: MarkdownBlockDisplay) {
    let editor = reuseChild(\.source) { CodeEditorPane(frame: .zero) }
    CodeEditorTextView(editor: model.editor, language: .markdown, controller: model.controller, copiesMarkdown: true,
      markdownDocument: model.document, markdownBlock: model.block, requestedSelection: model.selection,
      focusOnAttach: !model.finding, findRanges: model.marks, activeFindRange: model.current, onSelection: model.onSelection)
      .update(editor, context: context)
    editor.identify(nil, label: model.block.isDiagram ? "Diagram source" : "Edit Markdown block")
    sourceHeight = max(66, min(540, CGFloat(model.block.source.split(separator: "\n", omittingEmptySubsequences: false).count) * 22 + 24))
  }
  private func render(_ model: MarkdownBlockDisplay) {
    let query = !model.editing && !model.marks.isEmpty && !model.sourceMarks ? model.query : nil
    let next = Rendered(text: model.block.source, renderer: model.renderer.id, query: query, dark: context.isDark, size: context.dynamicTypeSize, rtl: rtl, enabled: context.isEnabled)
    guard cache != next else { return }
    cache = next
    let view = query.flatMap { model.renderer.renderMatches?(next.text, $0, context) } ?? model.renderer.render(next.text, context)
    installChild(\.preview, view)
    view.addDoubleTap(target: self, action: #selector(doubleClick))
  }
  @objc private func doubleClick() { if context.isEnabled && source == nil { begin?() } }
  private func updateAction(_ model: MarkdownBlockDisplay) {
    let block = model.block
    displaysText = block.isDiagram || block.isTable || model.editing
    let title = model.editing ? (block.isDiagram ? "Diagram" : "Done") : (block.isDiagram || block.isTable ? "Source" : "Edit block")
    let button = displaysText ? caption : action
    display(caption, when: displaysText)
    display(action, when: !displaysText)
    button.setLabel(title, symbol: model.editing ? "checkmark" : "square.and.pencil")
    (toggleAction, button.isEnabled) = (model.editing ? model.finish : model.begin, context.isEnabled)
    button.invoke = { [weak self] in self?.toggleAction?() }
    button.identify("workspace.editor.block.\(block.id)")
    button.setBorderless(small: true)
    button.setMacImageLeading(displaysText)
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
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
    let (height, size) = (max(22, button.intrinsicContentSize.height), min(width, max(24, button.intrinsicContentSize.width)))
    if place { position(button, leading: width - size, top: top, width: size, height: height) }
    return CGSize(width: width, height: top + height)
  }
}
private func enumerateMarkdownRuns(_ text: String, _ visit: (AttributedString.Runs.Run, NSRange) -> Void) {
  guard let parsed = try? AttributedString(markdown: text, options: .init(appliesSourcePositionAttributes: true)) else { return }
  let total = text.utf16.count
  for run in parsed.runs {
    guard let position = run.markdownSourcePosition, let start = NSRange(position, in: text)?.location else { continue }
    let content = String(parsed[run.range].characters), local = NSRange(location: start, length: content.utf16.count)
    guard NSMaxRange(local) <= total, let slice = Range(local, in: text), text[slice] == content else { continue }
    visit(run, local)
  }
}
enum MarkdownBlockStyle {
  static func apply(to storage: NSTextStorage, range: NSRange, font: NativeFont) {
    unsafe storage.mutableString.enumerateSubstrings(in: range, options: .byLines) { line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      let hashes = line.prefix { $0 == "#" }.count, heading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " " ? hashes : 0
      let pointSize = font.pointSize * (heading == 0 ? 1 : max(1, 1.75 - CGFloat(heading - 1) * 0.15))
      let base = NativeFont.systemFont(ofSize: pointSize, weight: heading == 0 ? .regular : .bold)
      storage.addAttribute(.font, value: base, range: lineRange)
      enumerateMarkdownRuns(line) { run, local in
        let location = NSRange(location: lineRange.location + local.location, length: local.length), intent = run.inlinePresentationIntent ?? []
        var face = intent.contains(.stronglyEmphasized) ? NativeFont.boldSystemFont(ofSize: pointSize) : base
        if intent.contains(.code) { face = .monospaced(size: pointSize) }
        if intent.contains(.emphasized) { face = face.italicVariant() }
        storage.addAttribute(.font, value: face, range: location)
        if intent.contains(.strikethrough) { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: location) }
        if run.link != nil { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: location) }
      }
    }
  }
}
final class MarkdownToolbar: WorkspaceSurface {
  private static let groups: [[MarkdownFormat]] = [[.paragraph, .heading1, .heading2, .heading3, .quote], [.bold, .italic, .strikethrough, .code, .link], [.bulletList, .numberedList, .taskList]]
  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal), popover = WorkspacePopover()
  private let table = WorkspaceButton("Insert Table", symbol: "tablecells", id: "workspace.editor.insertTable", iconOnly: true)
  private let copyButton = WorkspaceButton("Copy Markdown", symbol: "doc.on.doc", id: "workspace.editor.copyMarkdown")
  private let search = WorkspaceButton("Find", symbol: "magnifyingglass", id: "workspace.editor.find", iconOnly: true)
  private var formats: [[WorkspaceButton]] = [], rules: [NativeView] = [], formatting = false, controller: CodeEditorController?
  var copyDocument: (() -> Void)?, insertTable: ((Int, Int) -> Void)?, find: (() -> Void)?
  private var side: CGFloat { platformValue(mac: 26, touch: 40) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.editor.markdownToolbar")
    addSubview(strip)
    copyButton.setHelp("Copy the selection, or the whole Markdown file")
    strip.hideHorizontalScroller()
    copyButton.setBorderless()
    search.setMacKey("f", command: true)
    for group in Self.groups {
      formats.append(group.map { format in
        let button = WorkspaceButton(format.title, symbol: format.systemImage, id: "workspace.editor.format.\(format.rawValue)", iconOnly: true) { [weak self] in self?.controller?.apply(format) }
        if format == .bold || format == .italic {
          button.setMacKey(format == .bold ? "b" : "i", command: true)
          if platformValue(mac: true, touch: false) { button.setHelp(format == .bold ? "Bold (Command-B)" : "Italic (Command-I)") }
        }
        return button
      })
      rules.append(NativeRule(.vertical))
    }
    strip.content.addSubviews([table, copyButton])
    table.invoke = { [weak self] in self?.chooseTable() }
    copyButton.invoke = { [weak self] in self?.copySource() }
    search.invoke = { [weak self] in self?.find?() }
  }
  func show(_ controller: CodeEditorController, formatting: Bool, context: NativeViewContext) {
    use(context)
    strip.use(context)
    (self.controller, self.formatting) = (controller, formatting)
    let allFormats = formats.flatMap { $0 }
    setEnabled(allFormats + [table, copyButton, search])
    strip.content.display(allFormats + rules, when: formatting)
    display(search, when: find != nil)
  }
  private func copySource() {
    if let copyDocument { copyDocument() }
    else if let textView = controller?.textView, let range = controller?.selectedRange { MarkdownClipboard.copy(textView.plainText, selection: range) }
  }
  private func chooseTable() {
    let picker = MarkdownTablePicker(frame: .zero)
    picker.use(context)
    picker.insert = { [weak self] rows, columns in
      guard let self else { return }
      popover.closeAnimated()
      if let insertTable { insertTable(rows, columns) } else { controller?.insertTable(rows: rows, columns: columns) }
    }
    popover.presentAnimated(picker, size: picker.size, from: table)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: max(side + 8, copyButton.intrinsicContentSize.height + 8))
  }
  override func placeContents() {
    let inner = max(0, bounds.width - (find == nil ? 0 : side + 16))
    position(strip, leading: 0, top: 0, width: inner, height: bounds.height)
    if find != nil { position(search, leading: inner + 8, top: 4, width: side, height: side) }
    let total = CGFloat(formats.reduce(0) { $0 + $1.count }) * (side + 2) + CGFloat(rules.count) * 10
    let copyWidth = max(side, copyButton.intrinsicContentSize.width), width = (formatting ? total : 0) + 16 + side + 2 + copyWidth, full = max(width, inner)
    strip.documentWidth = width
    var leading: CGFloat = 8
    func append(_ child: NativeView, width: CGFloat, height: CGFloat) {
      child.place(x: rtl ? full - leading - width : leading, y: floor((bounds.height - height) / 2), width: width, height: height)
      leading += width + 2
    }
    if formatting {
      for (group, rule) in zip(formats, rules) {
        for button in group { append(button, width: side, height: side) }
        leading += 3
        append(rule, width: 1, height: 16)
        leading += 4
      }
    }
    append(table, width: side, height: side)
    append(copyButton, width: copyWidth, height: bounds.height - 8)
  }
}
/// Non-document highlights for the workspace editor and its supplied Markdown renderer.
public enum WorkspaceMarkdownFind {
  static let passive = NativeColor.systemYellow.withAlphaComponent(0.38), active = NativeColor.systemOrange.withAlphaComponent(0.68)
  /// Marks visible text while keeping fonts, links and all other inline attributes intact.
  public static func highlighting(_ text: AttributedString, query: String) -> AttributedString {
    let plain = String(text.characters)
    return marking(text, source: plain, ranges: MarkdownFindProjection.ranges(of: query, in: plain))
  }
  static func marking(_ text: AttributedString, source: String, ranges: [NSRange], current: NSRange? = nil) -> AttributedString {
    var marked = text
    for span in ranges {
      guard let range = Range(span, in: source), let lower = AttributedString.Index(range.lowerBound, within: marked),
        let upper = AttributedString.Index(range.upperBound, within: marked) else { continue }
      marked[lower..<upper].backgroundColor = span == current ? active : passive
    }
    return marked
  }
}
enum MarkdownClipboard {
  static func copy(_ source: String, selection: NSRange) {
    let text = selectedSource(source, range: selection)
    OmnigentPlatform.Pasteboard.copyMarkdown(text: text, html: renderedHTML(text))
  }
  static func selectedSource(_ source: String, range: NSRange) -> String {
    guard range.length > 0, let selected = Range(range, in: source) else { return source }
    let slice = String(source[selected])
    guard slice != source else { return slice }
    var (prefix, suffix) = ("", "")
    enumerateMarkdownRuns(source) { run, local in
      var left = run.link == nil ? "" : "[", right = run.link.map { "](<\($0.absoluteString.replacingOccurrences(of: ">", with: "%3E"))>)" } ?? ""
      for (intent, marker): (InlinePresentationIntent, String) in [(.stronglyEmphasized, "**"), (.emphasized, "*"), (.strikethrough, "~~"), (.code, "`")]
      where run.inlinePresentationIntent?.contains(intent) == true { (left, right) = (left + marker, marker + right) }
      if (local.location..<NSMaxRange(local)).contains(range.location) { prefix = left }
      if range.upperBound > local.location && range.upperBound <= NSMaxRange(local) { suffix = right }
    }
    return prefix + slice + suffix
  }
  static func renderedHTML(_ text: String) -> String? {
    unsafe WorkspaceMarkdownParser.read(text) { parser, document in
      guard let html = unsafe cmark_render_html(document, CMARK_OPT_DEFAULT, cmark_parser_get_syntax_extensions(parser)) else { return nil }
      defer { unsafe free(html) }
      return unsafe String(cString: html)
    }
  }
}
enum WorkspaceMarkdownParser {
  static func read<Value>(_ text: String, _ read: (UnsafeMutablePointer<cmark_parser>, UnsafeMutablePointer<cmark_node>) -> Value?) -> Value? {
    cmark_gfm_core_extensions_ensure_registered()
    guard let parser = unsafe cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
    defer { unsafe cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "autolink", "tasklist"] {
      if let syntax = unsafe cmark_find_syntax_extension(name) { unsafe cmark_parser_attach_syntax_extension(parser, syntax) }
    }
    unsafe cmark_parser_feed(parser, text, text.utf8.count)
    guard let document = unsafe cmark_parser_finish(parser) else { return nil }
    defer { unsafe cmark_node_free(document) }
    return unsafe read(parser, document)
  }
}
