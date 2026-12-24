public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import cmark_gfm
import cmark_gfm_extensions

#if os(macOS)
  import AppKit
#else
  import UIKit
  import UniformTypeIdentifiers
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

// MARK: - Block View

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
  private var toggleAction: (() -> Void)?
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
    toggleAction = model.editing ? model.finish : model.begin
    button.invoke = { [weak self] in self?.toggleAction?() }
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

// MARK: - Block Style

/// Typesets editable Markdown while preserving its source offsets for undo, comments and copy.
enum MarkdownBlockStyle {
  static func apply(to storage: NSTextStorage, range: NSRange, font: PlatformFont) {
    let text = storage.mutableString
    unsafe text.enumerateSubstrings(in: range, options: .byLines) { line, lineRange, _, _ in
      guard let line, !line.isEmpty else { return }
      let hashes = line.prefix { $0 == "#" }.count
      let heading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " " ? hashes : 0
      let pointSize =
        font.pointSize * (heading == 0 ? 1 : max(1, 1.75 - CGFloat(heading - 1) * 0.15))
      let base = PlatformFont.systemFont(ofSize: pointSize, weight: heading == 0 ? .regular : .bold)
      storage.addAttribute(.font, value: base, range: lineRange)
      guard
        let parsed = try? AttributedString(
          markdown: line, options: .init(appliesSourcePositionAttributes: true))
      else { return }
      for run in parsed.runs {
        guard let position = run.markdownSourcePosition,
          let start = NSRange(position, in: line)?.location
        else { continue }
        let content = String(parsed[run.range].characters)
        let local = NSRange(location: start, length: content.utf16.count)
        guard let slice = Range(local, in: line), line[slice] == content else { continue }
        let location = NSRange(location: lineRange.location + local.location, length: local.length)
        let intent = run.inlinePresentationIntent ?? []
        var face =
          intent.contains(.stronglyEmphasized)
          ? PlatformFont.boldSystemFont(ofSize: pointSize) : base
        if intent.contains(.code) {
          face = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        }
        if intent.contains(.emphasized) {
          #if os(macOS)
            face = NSFontManager.shared.convert(face, toHaveTrait: .italicFontMask)
          #else
            if let italic = face.fontDescriptor.withSymbolicTraits([
              face.fontDescriptor.symbolicTraits, .traitItalic,
            ]) {
              face = UIFont(descriptor: italic, size: pointSize)
            }
          #endif
        }
        storage.addAttribute(.font, value: face, range: location)
        if intent.contains(.strikethrough) {
          storage.addAttribute(
            .strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: location)
        }
        if run.link != nil {
          storage.addAttribute(
            .underlineStyle, value: NSUnderlineStyle.single.rawValue, range: location)
        }
      }
    }
  }
}

// MARK: - Toolbar

/// A scrollable formatting toolbar. Insert Table and Copy remain available between edits.
final class MarkdownToolbar: WorkspaceSurface {
  private static let groups: [[MarkdownFormat]] = [
    [.paragraph, .heading1, .heading2, .heading3, .quote],
    [.bold, .italic, .strikethrough, .code, .link],
    [.bulletList, .numberedList, .taskList],
  ]

  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal)
  private var formats: [[WorkspaceButton]] = []
  private var rules: [NativeView] = []
  private let popover = WorkspacePopover()
  private let table = WorkspaceButton(
    "Insert Table", symbol: "tablecells",
    id: "workspace.editor.insertTable", iconOnly: true)
  private let copyButton = WorkspaceButton(
    "Copy Markdown", symbol: "doc.on.doc",
    id: "workspace.editor.copyMarkdown")
  private let search = WorkspaceButton(
    "Find", symbol: "magnifyingglass",
    id: "workspace.editor.find", iconOnly: true)
  var copyDocument: (() -> Void)?
  var insertTable: ((Int, Int) -> Void)?
  var find: (() -> Void)?
  private var formatting = false
  private var controller: CodeEditorController?
  private var side: CGFloat {
    #if os(macOS)
      26
    #else
      40
    #endif
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.editor.markdownToolbar")
    addSubview(strip)
    #if os(macOS)
      strip.scrollView.hasHorizontalScroller = false
      copyButton.isBordered = false
      copyButton.toolTip = "Copy the selection, or the whole Markdown file"
      search.keyEquivalent = "f"
      search.keyEquivalentModifierMask = .command
    #else
      strip.scrollView.showsHorizontalScrollIndicator = false
    #endif
    for group in Self.groups {
      formats.append(
        group.map { format in
          let button = WorkspaceButton(
            format.title, symbol: format.systemImage,
            id: "workspace.editor.format.\(format.rawValue)", iconOnly: true
          ) { [weak self] in
            self?.controller?.apply(format)
          }
          #if os(macOS)
            if format == .bold || format == .italic {
              button.keyEquivalent = format == .bold ? "b" : "i"
              button.keyEquivalentModifierMask = .command
              button.toolTip = format == .bold ? "Bold (Command-B)" : "Italic (Command-I)"
            }
          #endif
          return button
        })
      let rule = NativeView(frame: .zero)
      #if os(macOS)
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor.separatorColor.cgColor
      #else
        rule.backgroundColor = .separator
      #endif
      rules.append(rule)
    }
    strip.content.addSubview(table)
    strip.content.addSubview(copyButton)
    table.invoke = { [weak self] in self?.chooseTable() }
    copyButton.invoke = { [weak self] in self?.copySource() }
    search.invoke = { [weak self] in self?.find?() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ controller: CodeEditorController, formatting: Bool, context: NativeViewContext) {
    use(context)
    strip.use(context)
    self.controller = controller
    self.formatting = formatting
    for button in formats.flatMap({ $0 }) {
      button.isEnabled = context.isEnabled
      strip.content.display(button, when: formatting)
    }
    for rule in rules { strip.content.display(rule, when: formatting) }
    table.isEnabled = context.isEnabled
    copyButton.isEnabled = context.isEnabled
    search.isEnabled = context.isEnabled
    display(search, when: find != nil)
  }

  private func copySource() {
    if let copyDocument {
      copyDocument()
      return
    }
    guard let textView = controller?.textView, let range = controller?.selectedRange else { return }
    #if os(macOS)
      MarkdownClipboard.copy(textView.string, selection: range)
    #else
      MarkdownClipboard.copy(textView.text, selection: range)
    #endif
  }

  private func chooseTable() {
    let picker = MarkdownTablePicker(frame: .zero)
    picker.use(context)
    picker.insert = { [weak self] rows, columns in
      guard let self else { return }
      popover.close(animated: WorkspaceTheme.animates)
      if let insertTable {
        insertTable(rows, columns)
      } else {
        controller?.insertTable(rows: rows, columns: columns)
      }
    }
    popover.present(picker, size: picker.size, from: table, animated: WorkspaceTheme.animates)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? bounds.width,
      height: max(side + 8, copyButton.intrinsicContentSize.height + 8))
  }

  override func placeContents() {
    let inner = max(0, bounds.width - (find == nil ? 0 : side + 16))
    position(strip, leading: 0, top: 0, width: inner, height: bounds.height)
    if find != nil { position(search, leading: inner + 8, top: 4, width: side, height: side) }
    let total =
      CGFloat(formats.reduce(0) { $0 + $1.count }) * (side + 2) + CGFloat(rules.count) * 10
    let copyWidth = max(side, copyButton.intrinsicContentSize.width)
    let width = (formatting ? total : 0) + 16 + side + 2 + copyWidth
    strip.documentWidth = width
    let full = max(width, inner)
    var leading: CGFloat = 8
    func append(_ child: NativeView, width: CGFloat, height: CGFloat) {
      child.place(
        x: rtl ? full - leading - width : leading, y: floor((bounds.height - height) / 2),
        width: width, height: height)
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

// MARK: - Find Bar

/// Recompute active matches when the text changes. Editing in a block keeps the caret there.
final class MarkdownEditorFindBar {
  let view = WorkspaceFindBar("Find in file", prefix: "workspace.markdown.find")
  private let observation = NativeObservation()
  private var index = 0
  private var controller: CodeEditorController?
  private var document: MarkdownEditingDocument?
  private(set) var results = MarkdownFindResults()
  var update: ((MarkdownFindResults, Bool) -> Void)?
  var close: (() -> Void)?

  init() {
    view.step = { [weak self] in self?.step($0) }
    view.close = { [weak self] in self?.close?() }
    view.field.changed = { [weak self] _ in
      self?.index = 0
      self?.refresh(reveal: true)
    }
    #if os(macOS)
      view.shortcuts()
    #endif
  }

  func open(
    _ document: MarkdownEditingDocument, controller: CodeEditorController,
    context: NativeViewContext
  ) {
    self.controller = controller
    self.document = document
    view.use(context)
    view.field.focus()
    refresh(reveal: true)
  }

  func dismiss() {
    observation.cancel()
    for block in document?.blocks ?? [] { block.findProjection = nil }
    document = nil
    results = MarkdownFindResults()
    index = 0
    view.field.value = ""
    view.removeFromSuperview()
  }

  private func refresh(reveal: Bool) {
    guard let document else { return }
    var initial = true
    let query = view.field.value
    observation.bind {
      document.blocks.map(\.source)
    } update: { [weak self] _ in
      guard let self else { return }
      results = document.matches(query)
      let count = results.ordered.count
      index = count > 0 ? index % count : 0
      publish(reveal: initial ? reveal : controller?.hasKeyboardFocus != true)
      initial = false
    }
  }

  func step(_ forward: Bool) {
    let count = results.ordered.count
    guard count > 0 else { return }
    index = (index + (forward ? 1 : count - 1)) % count
    publish(reveal: true)
  }

  private func publish(reveal: Bool) {
    let count = results.ordered.count
    results.active = count > 0 ? results.ordered[index] : nil
    let status = count > 0 ? "\(index + 1) of \(count)" : "No results"
    view.show(results.query.isEmpty ? nil : status, hasMatches: count > 0, context: view.context)
    update?(results, reveal)
  }
}

// MARK: - Find Commands

/// Non-document highlights for the workspace editor and its supplied Markdown renderer.
public enum WorkspaceMarkdownFind {
  static let passive = NativeColor.systemYellow.withAlphaComponent(0.38)
  static let active = NativeColor.systemOrange.withAlphaComponent(0.68)

  /// Marks visible text while keeping fonts, links and all other inline attributes intact.
  public static func highlighting(_ text: AttributedString, query: String) -> AttributedString {
    let plain = String(text.characters)
    return marking(text, source: plain, ranges: MarkdownFindProjection.ranges(of: query, in: plain))
  }

  static func marking(
    _ text: AttributedString, source: String, ranges: [NSRange], current: NSRange? = nil
  )
    -> AttributedString
  {
    var marked = text
    for span in ranges {
      guard let range = Range(span, in: source),
        let lower = AttributedString.Index(range.lowerBound, within: marked),
        let upper = AttributedString.Index(range.upperBound, within: marked)
      else { continue }
      marked[lower..<upper].backgroundColor = span == current ? active : passive
    }
    return marked
  }
}

// MARK: - Clipboard & Parser

/// Source for a plain-text paste and rendered, sanitized HTML for rich-text destinations.
enum MarkdownClipboard {
  static func copy(_ source: String, selection: NSRange) {
    let text = selectedSource(source, range: selection)
    let html = renderedHTML(text)
    #if os(macOS)
      let item = NSPasteboardItem()
      item.setString(text, forType: .string)
      if let html { item.setString(html, forType: .html) }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects([item])
    #else
      var item: [String: Any] = [UTType.utf8PlainText.identifier: Data(text.utf8)]
      if let html { item[UTType.html.identifier] = Data(html.utf8) }
      UIPasteboard.general.items = [item]
    #endif
  }

  /// Completes formatting that starts before or ends after the selected source text.
  static func selectedSource(_ source: String, range: NSRange) -> String {
    guard range.length > 0, let selected = Range(range, in: source) else { return source }
    let slice = String(source[selected])
    guard slice != source,
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return slice }
    let sourceLength = source.utf16.count
    var prefix = ""
    var suffix = ""
    for run in parsed.runs {
      guard let position = run.markdownSourcePosition,
        let start = NSRange(position, in: source)?.location
      else { continue }
      let content = String(parsed[run.range].characters)
      let end = start + content.utf16.count
      guard end <= sourceLength,
        let runRange = Range(NSRange(location: start, length: end - start), in: source),
        source[runRange] == content
      else { continue }
      var left = ""
      var right = ""
      if let link = run.link {
        left = "["
        right = "](<" + link.absoluteString.replacingOccurrences(of: ">", with: "%3E") + ">)"
      }
      for (intent, marker): (InlinePresentationIntent, String) in [
        (.stronglyEmphasized, "**"), (.emphasized, "*"), (.strikethrough, "~~"), (.code, "`"),
      ] where run.inlinePresentationIntent?.contains(intent) == true {
        left += marker
        right = marker + right
      }
      if (start..<end).contains(range.location) { prefix = left }
      if range.upperBound > start && range.upperBound <= end { suffix = right }
    }
    return prefix + slice + suffix
  }

  static func renderedHTML(_ text: String) -> String? {
    unsafe WorkspaceMarkdownParser.read(text) { parser, document in
      guard
        let html = unsafe cmark_render_html(
          document, CMARK_OPT_DEFAULT, cmark_parser_get_syntax_extensions(parser))
      else { return nil }
      defer { unsafe free(html) }
      return unsafe String(cString: html)
    }
  }
}

enum WorkspaceMarkdownParser {
  static func read<Value>(
    _ text: String,
    _ read: (UnsafeMutablePointer<cmark_parser>, UnsafeMutablePointer<cmark_node>) -> Value?
  ) -> Value? {
    cmark_gfm_core_extensions_ensure_registered()
    guard let parser = unsafe cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
    defer { unsafe cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "autolink", "tasklist"] {
      if let syntax = unsafe cmark_find_syntax_extension(name) {
        unsafe cmark_parser_attach_syntax_extension(parser, syntax)
      }
    }
    unsafe cmark_parser_feed(parser, text, text.utf8.count)
    guard let document = unsafe cmark_parser_finish(parser) else { return nil }
    defer { unsafe cmark_node_free(document) }
    return unsafe read(parser, document)
  }
}

#if os(macOS)
  final class MarkdownCopyTextView: NSTextView {
    var copiesMarkdown = false
    var focusWhenAttached = false

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if focusWhenAttached, let window = unsafe self.window {
        focusWhenAttached = false
        window.makeFirstResponder(self)
      }
    }

    override func copy(_ sender: Any?) {
      guard copiesMarkdown, selectedRange().length > 0 else {
        super.copy(sender)
        return
      }
      MarkdownClipboard.copy(string, selection: selectedRange())
    }
  }
#else
  final class MarkdownCopyTextView: UITextView {
    var copiesMarkdown = false
    var focusWhenAttached = false

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if focusWhenAttached, window != nil {
        focusWhenAttached = false
        becomeFirstResponder()
      }
    }

    override func copy(_ sender: Any?) {
      guard copiesMarkdown, selectedRange.length > 0 else {
        super.copy(sender)
        return
      }
      MarkdownClipboard.copy(text, selection: selectedRange)
    }
  }
#endif
