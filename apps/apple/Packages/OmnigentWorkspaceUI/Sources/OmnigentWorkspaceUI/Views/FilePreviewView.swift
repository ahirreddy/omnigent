import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The files the viewer can render as well as show as source, as the web's file viewer: Markdown,
/// HTML and SVG (in WebKit), Jupyter notebooks, and CSV and TSV files as a table.
nonisolated public enum FilePreviewKind: Hashable, Sendable {
  case markdown
  case html
  case notebook
  case dataTable

  /// The kind `path` previews as, by its extension; `nil` shows only the source.
  public static func of(path: String) -> Self? {
    let name = WorkspacePaths.name(of: path).lowercased()
    guard let dot = name.lastIndex(of: ".") else { return nil }
    switch name[name.index(after: dot)...] {
    case "md", "markdown", "mdx": return .markdown
    case "html", "htm", "svg": return .html
    case "ipynb": return .notebook
    case "csv", "tsv": return dot > name.startIndex ? .dataTable : nil
    default: return nil
    }
  }
}

/// Whether a file opens rendered, as its source, or in the editor; kept across files, as the
/// web.
public enum FileViewMode: String, CaseIterable, Identifiable, Sendable {
  case preview
  case source
  case edit

  /// The mode itself.
  public var id: Self { self }

  var title: String {
    switch self {
    case .preview: "Preview"
    case .source: "Source"
    case .edit: "Edit"
    }
  }
}

/// A previewable file rendered.
struct FilePreviewView: WorkspaceScreen {
  let kind: FilePreviewKind
  let text: String
  /// A data file's table, which the core parsed.
  var table: DataTablePreview?
  /// Comments on an HTML file's rendered text.
  var htmlReview: HTMLPreviewReview?

  func makeView() -> NativeView { makeView(in: NativeViewContext()) }

  func makeView(in context: NativeViewContext) -> NativeView {
    let pane = FilePreviewPane(frame: .zero)
    update(pane, context: context)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? FilePreviewPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }

  /// `text` with its inline Markdown applied; text that doesn't parse still reads as plain text.
  static func inlineMarkdown(
    _ text: String,
    parse: (String) throws -> AttributedString = {
      try AttributedString(
        markdown: $0,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }
  ) -> AttributedString {
    do {
      return try parse(text)
    } catch {
      return AttributedString(text)
    }
  }
}

private final class FilePreviewPane: WorkspaceSurface {
  private var child: NativeView?
  private var kind: FilePreviewKind?
  private var previous: Source?

  private struct Source: Equatable {
    let data: Data
    let renderer: String?
    let dark: Bool
    let size: InterfaceTextSize
    let rtl: Bool
    let enabled: Bool
    let scale: CGFloat
  }

  func show(_ preview: FilePreviewView) {
    if kind != preview.kind {
      child?.removeFromSuperview()
      child = nil
      kind = preview.kind
      previous = nil
    }
    switch preview.kind {
    case .dataTable:
      if let table = preview.table {
        let pane = child as? DataTablePane ?? DataTablePane(frame: .zero)
        install(pane)
        DataTableView(table: table).update(pane, context: context)
      } else {
        unavailable(
          "No Rows", symbol: "tablecells",
          message: "This file has no rows. Switch to Source to see the raw file.")
      }
    case .html:
      let page = HTMLPreviewPane(html: preview.text, comments: preview.htmlReview)
      if let child {
        page.update(child, context: context)
      } else {
        install(page.makeView(in: context))
      }
    case .markdown, .notebook:
      let next = Source(
        data: Data(preview.text.utf8), renderer: context.workspaceMarkdownRenderer?.id,
        dark: context.isDark, size: context.dynamicTypeSize, rtl: rtl, enabled: context.isEnabled,
        scale: CodeTypography.shared.scale)
      guard next != previous else { return }
      previous = next
      if preview.kind == .markdown {
        let pane = child as? MarkdownPreviewPane ?? MarkdownPreviewPane(frame: .zero)
        install(pane)
        pane.show(preview.text, context: context)
      } else {
        showNotebook(preview.text)
      }
    }
  }

  private func install(_ next: NativeView) {
    guard child !== next else { return }
    child?.removeFromSuperview()
    child = next
    addSubview(next)
    requestLayout()
  }

  private func unavailable(_ title: String, symbol: String, message: String) {
    let status = child as? WorkspaceStatus ?? WorkspaceStatus(frame: .zero)
    install(status)
    status.use(context)
    status.show(title, symbol: symbol, detail: message)
  }

  private func showNotebook(_ text: String) {
    switch NotebookCells.parse(text) {
    case .success(let cells):
      let sections = child as? PreviewSections ?? PreviewSections(frame: .zero)
      install(sections)
      sections.show(
        count: cells.count, spacing: 12, estimate: 120, context: context
      ) { [context] index in
        cells[index].render(context)
      }
    case .failure(let failure):
      unavailable(
        "Cannot Preview Notebook", symbol: "doc.questionmark",
        message: "\(failure.message) Show the source instead.")
    }
  }

  override func placeContents() { child?.place(in: bounds) }
}

extension NotebookCell {
  @MainActor func render(_ context: NativeViewContext) -> NativeView {
    switch kind {
    case .markdown:
      if let renderer = context.workspaceMarkdownRenderer {
        return renderer.render(source, context)
      }
      return WorkspaceLabel(inline: FilePreviewView.inlineMarkdown(source))
    case .raw: return code(source)
    case .code:
      let input = NativeStack(.vertical, insets: ContentInsets(10), views: [code(source)])
      #if os(macOS)
        input.wantsLayer = true
        input.layer?.cornerRadius = 6
        input.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.08).cgColor
      #else
        input.layer.cornerRadius = 6
        input.backgroundColor = .quaternarySystemFill
      #endif
      let body = NativeStack(.vertical, spacing: 6, views: [input])
      for output in outputs {
        body.append(
          NativeStack(
            .vertical, insets: ContentInsets(horizontal: 10, vertical: 0),
            views: [code(output, secondary: true)]))
      }
      return body
    }
  }

  @MainActor private func code(_ text: String, secondary: Bool = false) -> NativeView {
    #if os(macOS)
      let field = WorkspaceLabel(text, style: .code, secondary: secondary)
      field.isSelectable = true
    #else
      let field = NotebookText()
      field.font = WorkspaceTextStyle.code.font
      field.textContainerInset = .zero
      field.textContainer.lineFragmentPadding = 0
      field.isEditable = false
      field.isSelectable = true
      field.isScrollEnabled = false
      field.backgroundColor = .clear
      field.textColor = secondary ? .secondaryLabel : .label
      field.text = text
    #endif
    return field
  }
}

#if os(iOS)
  private final class NotebookText: UITextView, NativeMeasuring {
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      sizeThatFits(CGSize(width: limit.width ?? 320, height: .greatestFiniteMagnitude))
    }
  }
#endif

/// One notebook cell: its kind, joined source and text outputs.
nonisolated struct NotebookCell: Identifiable, Hashable {
  enum Kind: Hashable { case markdown, code, raw }
  let id: Int
  let kind: Kind
  let source: String
  let outputs: [String]
}

/// A notebook's cells, read from its `.ipynb` JSON: sources joined, and the text of stream,
/// result and error outputs.
nonisolated enum NotebookCells {
  /// Why a notebook has no preview.
  struct Failure: Error, Hashable {
    let message: String
  }

  static func parse(_ text: String) -> Result<[NotebookCell], Failure> {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: Data(text.utf8))
    } catch {
      return .failure(Failure(message: "The notebook is not valid JSON."))
    }
    guard let cells = (object as? [String: Any])?["cells"] as? [[String: Any]] else {
      return .failure(Failure(message: "The notebook has no cells."))
    }
    return .success(
      cells.enumerated().map { index, cell in
        let kind: NotebookCell.Kind =
          switch cell["cell_type"] as? String {
          case "markdown": .markdown
          case "code": .code
          default: .raw
          }
        let outputs = (cell["outputs"] as? [[String: Any]] ?? []).compactMap(outputText)
        return NotebookCell(id: index, kind: kind, source: joined(cell["source"]), outputs: outputs)
      })
  }

  private static func outputText(_ output: [String: Any]) -> String? {
    if output["text"] != nil { return joined(output["text"]) }
    if let data = output["data"] as? [String: Any], data["text/plain"] != nil {
      return joined(data["text/plain"])
    }
    if let name = output["ename"] as? String {
      return "\(name): \(output["evalue"] as? String ?? "")"
    }
    return nil
  }

  /// A notebook string is either one string or a list of lines.
  private static func joined(_ value: Any?) -> String {
    if let lines = value as? [String] { return lines.joined() }
    return value as? String ?? ""
  }
}

// MARK: - Preview Sections

/// Independently measured groups keep large Markdown and notebook previews lazy.
final class PreviewSections: WorkspaceSurface {
  private let column = PreviewColumn(frame: .zero)
  private lazy var pane = NativeScrollPane(content: column)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(pane)
    pane.prepare = { [weak column] width, viewport in
      column?.prepare(width: width, viewport: viewport) ?? viewport.minY
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    count: Int, spacing: CGFloat, padding: CGFloat = 20,
    maximumWidth: CGFloat = .greatestFiniteMagnitude, estimate: CGFloat? = nil,
    context: NativeViewContext, render: @escaping (Int) -> NativeView
  ) {
    use(context)
    pane.use(context)
    pane.maximumWidth = maximumWidth
    column.use(context)
    column.reset(
      count: count, spacing: spacing, padding: padding, estimate: estimate, render: render)
    pane.move(to: 0)
    pane.requestLayout()
  }

  var retainedIndex: Int? {
    get { column.retainedIndex }
    set { column.retainedIndex = newValue }
  }

  var visibleItems: [Int: NativeView] { column.mounted }

  func reveal(_ index: Int, center: Bool = false) {
    guard let offset = column.offset(index) else { return }
    let height = column.rowHeight(index)
    pane.move(to: center ? offset + (height - pane.bounds.height) / 2 : offset)
    pane.requestLayout()
  }

  override func placeContents() { pane.place(in: bounds) }
}

protocol PreviewSectionViewport: AnyObject {
  func visible(in rect: CGRect)
}

private final class PreviewColumn: WorkspaceSurface {
  var retainedIndex: Int?
  private(set) var mounted: [Int: NativeView] = [:]
  private var render: ((Int) -> NativeView)?
  private var estimate: CGFloat?
  private var spacing: CGFloat = 0
  private var padding: CGFloat = 0
  private var width: CGFloat = 0
  private var heights: [CGFloat] = []
  private var edges: [CGFloat] = []
  private var dirty = false
  private var lastViewport: CGRect?

  func reset(
    count: Int, spacing: CGFloat, padding: CGFloat, estimate: CGFloat?,
    render: @escaping (Int) -> NativeView
  ) {
    for view in mounted.values { view.removeFromSuperview() }
    mounted.removeAll(keepingCapacity: true)
    self.render = render
    self.spacing = spacing
    self.padding = padding
    self.estimate = estimate
    heights = Array(repeating: estimate ?? 1, count: count)
    dirty = true
    lastViewport = nil
    recalculate()
  }

  func rowHeight(_ index: Int) -> CGFloat { heights[index] }

  func offset(_ index: Int) -> CGFloat? {
    heights.indices.contains(index) ? edges[index] : nil
  }

  private func recalculate() {
    edges.removeAll(keepingCapacity: true)
    var total = padding
    edges.append(total)
    for height in heights {
      total += height + spacing
      edges.append(total)
    }
  }

  private func row(at position: CGFloat) -> Int {
    var lower = 0
    var upper = heights.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if edges[middle + 1] <= position { lower = middle + 1 } else { upper = middle }
    }
    return lower
  }

  private func prepareRow(_ index: Int) -> Bool {
    guard let render else { return false }
    let child = mounted[index] ?? render(index)
    if mounted[index] == nil {
      mounted[index] = child
      addSubview(child)
      (child as? NativeLayoutView)?.sizeDidChange = { [weak self] in
        self?.dirty = true
        self?.invalidateMeasurement()
      }
    }
    let height = max(1, ceil(child.contentSizeThatFits(width: width).height))
    guard heights[index] != height else { return false }
    heights[index] = height
    return true
  }

  /// Resolve the group under the top edge first so a late measurement above it never moves it.
  func prepare(width available: CGFloat, viewport: CGRect) -> CGFloat {
    guard !heights.isEmpty else { return viewport.minY }
    let index = min(row(at: viewport.minY), heights.count - 1)
    let distance = viewport.minY - edges[index]
    let next = max(1, available - 2 * padding)
    if width != next {
      width = next
      dirty = true
      heights = Array(repeating: estimate ?? 1, count: heights.count)
      recalculate()
    }
    let refresh = dirty
    dirty = false
    if !refresh && (estimate == nil || lastViewport == viewport) { return viewport.minY }
    lastViewport = viewport
    let first = estimate == nil ? 0 : max(0, index - 1)
    var bottom = -distance
    var end = first
    var changed = false
    while end < heights.count && (estimate == nil || bottom < viewport.height + 180 || end <= index)
    {
      if refresh || mounted[end] == nil {
        if prepareRow(end) { changed = true }
      }
      if end >= index { bottom += heights[end] + spacing }
      end += 1
    }
    for (key, view) in mounted where key != retainedIndex && !(first..<end).contains(key) {
      view.removeFromSuperview()
      mounted[key] = nil
    }
    if changed { recalculate() }
    for (index, view) in mounted {
      (view as? any PreviewSectionViewport)?.visible(
        in: viewport.offsetBy(dx: -padding, dy: -edges[index]))
    }
    requestLayout()
    return edges[index] + distance
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let total = (edges.last ?? 0) + padding - (heights.isEmpty ? 0 : spacing)
    return CGSize(width: limit.width ?? bounds.width, height: max(0, total))
  }

  override func placeContents() {
    for (index, view) in mounted {
      view.place(x: padding, y: edges[index], width: width, height: heights[index])
    }
  }
}

// MARK: - Markdown Preview Pane

/// Desktop contents sit next to the document. A narrow panel opens the same contents in a sheet.
private final class MarkdownPreviewPane: WorkspaceSurface {
  private let sections = PreviewSections(frame: .zero)
  private let contents = MarkdownContents(frame: .zero)
  private let button = WorkspaceButton(
    "Contents", symbol: "list.bullet.indent",
    id: "workspace.markdown.contents", iconOnly: true)
  private let loading = LoadingCaptionView(title: "Preparing Markdown…")
  private let popover = WorkspacePopover()
  private static let preference = "workspace.markdownContents"
  private var expanded = UserDefaults.standard.bool(forKey: preference)
  private var presented = false
  private var hasHeadings = false
  private var pending: Task<Void, Never>?
  private var narrow: Bool { bounds.width < 600 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(sections)
    button.invoke = { [weak self] in self?.toggle() }
    contents.selected = { [weak self] index in
      guard let self else { return }
      if presented { popover.close(animated: WorkspaceTheme.animates) }
      sections.reveal(index)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  isolated deinit { pending?.cancel() }

  func show(_ text: String, context: NativeViewContext) {
    use(context)
    pending?.cancel()
    let renderer = context.workspaceMarkdownRenderer
    guard let prepare = renderer?.preparePreview, text.utf8.count >= 64 * 1024 else {
      present(Self.inline(text, renderer: renderer), lazy: false)
      return
    }
    hasHeadings = false
    display(loading, when: true)
    sections.isHidden = true
    button.removeFromSuperview()
    pending = Task { [weak self] in
      let preview = await prepare(text)
      guard let self, !Task.isCancelled else { return }
      if let preview {
        present(preview, lazy: true)
      } else {
        present(Self.inline(text, renderer: renderer), lazy: false)
      }
    }
  }

  private static func inline(_ text: String, renderer: WorkspaceMarkdownRenderer?)
    -> WorkspaceMarkdownPreview
  {
    let outline = MarkdownOutline(text)
    let groups = outline.sections.map {
      WorkspaceMarkdownPreview.Group(id: $0.id, title: $0.title, level: $0.level)
    }
    return WorkspaceMarkdownPreview(groups: groups) { group, context in
      let text = outline.sections[group.id].text
      if let renderer { return renderer.render(text, context) }
      return WorkspaceLabel(inline: FilePreviewView.inlineMarkdown(text))
    }
  }

  private func present(_ preview: WorkspaceMarkdownPreview, lazy: Bool) {
    loading.removeFromSuperview()
    sections.isHidden = false
    hasHeadings = !preview.headings.isEmpty
    display(button, when: hasHeadings)
    button.isEnabled = context.isEnabled
    if !hasHeadings && presented { popover.close(animated: WorkspaceTheme.animates) }
    let context = context
    sections.show(
      count: preview.groups.count, spacing: lazy ? 0 : 16, maximumWidth: 800,
      estimate: lazy ? 200 : nil, context: context
    ) { index in
      preview.render(preview.groups[index], context)
    }
    contents.show(preview.groups, context: context)
    requestLayout()
  }

  private func toggle() {
    if narrow {
      if presented {
        popover.close(animated: WorkspaceTheme.animates)
      } else {
        presented = true
        popover.present(
          contents, size: CGSize(width: 320, height: 440), from: button,
          animated: WorkspaceTheme.animates
        ) { [weak self] in
          self?.presented = false
          self?.requestLayout()
        }
      }
    } else {
      expanded.toggle()
      UserDefaults.standard.set(expanded, forKey: Self.preference)
    }
    requestLayout()
  }

  override func attached(_ visible: Bool) {
    if !visible && presented { popover.close(animated: WorkspaceTheme.animates) }
  }

  override func placeContents() {
    guard !sections.isHidden else {
      loading.place(in: bounds)
      if !presented { contents.removeFromSuperview() }
      return
    }
    let top: CGFloat = hasHeadings ? max(34, button.intrinsicContentSize.height + 8) : 0
    position(button, leading: bounds.width - top - 10, top: 0, width: top, height: top)
    if !narrow && presented { popover.close(animated: WorkspaceTheme.animates) }
    let side = hasHeadings && !narrow && expanded
    button.toggle(presented || side)
    #if os(macOS)
      button.toolTip =
        presented || side ? "Hide the table of contents" : "Show the table of contents"
    #endif
    let contentWidth = bounds.width - (side ? 260 : 0)
    position(sections, leading: 0, top: top, width: contentWidth, height: bounds.height - top)
    if !presented {
      display(contents, when: side)
      if side {
        position(contents, leading: contentWidth, top: top, width: 260, height: bounds.height - top)
      }
    }
  }
}

private final class MarkdownContents: WorkspaceSurface {
  private let title = WorkspaceLabel("On this page", style: .heading)
  private let field = WorkspaceInput("Filter headings", id: "workspace.markdown.contentsFilter")
  private let none = WorkspaceLabel("No matching headings", style: .small, secondary: true)
  private let rows = PreviewSections(frame: .zero)
  private var headings: [(index: Int, group: WorkspaceMarkdownPreview.Group)] = []
  private var chosen: Int?
  var selected: ((Int) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.markdown.toc")
    addSubview(title)
    addSubview(field)
    addSubview(rows)
    field.changed = { [weak self] _ in self?.filter() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ groups: [WorkspaceMarkdownPreview.Group], context: NativeViewContext) {
    use(context)
    headings = groups.enumerated().compactMap { index, group in
      group.title == nil ? nil : (index, group)
    }
    field.isEnabled = context.isEnabled
    filter()
  }

  private func filter() {
    let query = field.value.trimmingCharacters(in: .whitespaces).lowercased()
    let visible = headings.filter {
      query.isEmpty || ($0.group.title ?? "").lowercased().contains(query)
    }
    let base = headings.map(\.group.level).min() ?? 1
    display(none, when: visible.isEmpty)
    rows.show(
      count: visible.count, spacing: 2, padding: 0, estimate: 32,
      context: context
    ) { [weak self] index in
      let item = visible[index]
      let title = item.group.title ?? ""
      let button = WorkspaceButton(title) { [weak self] in
        self?.chosen = item.index
        self?.selected?(item.index)
        self?.refreshSelection()
      }
      button.tag = item.index
      button.isEnabled = self?.context.isEnabled == true
      #if os(macOS)
        button.isBordered = false
        button.alignment = self?.rtl == true ? .right : .left
        button.cell?.wraps = true
      #else
        button.contentHorizontalAlignment = .leading
        button.configuration?.titleLineBreakMode = .byWordWrapping
      #endif
      button.toggle(self?.chosen == item.index)
      let indent = CGFloat(item.group.level - base) * 12
      return NativeStack(
        .vertical, insets: ContentInsets(top: 3, leading: indent, bottom: 3, trailing: 0),
        views: [button])
    }
    requestLayout()
  }

  private func refreshSelection() {
    func update(_ child: NativeView) {
      if let button = child as? WorkspaceButton { button.toggle(chosen == button.tag) }
      for view in child.subviews { update(view) }
    }
    update(rows)
  }

  override func placeContents() {
    let width = max(1, bounds.width - 24)
    let height = title.height(for: width)
    title.place(x: 12, y: 12, width: width, height: height)
    let inputHeight = max(24, field.intrinsicContentSize.height)
    field.place(x: 12, y: height + 20, width: width, height: inputHeight)
    let top = height + inputHeight + 28
    rows.place(x: 12, y: top, width: width, height: bounds.height - top - 12)
    none.place(x: 12, y: top + 8, width: width, height: none.height(for: width))
  }
}

// MARK: - Image Preview

struct ImagePreview: WorkspaceScreen {
  let format: ImageFormat
  let data: Data
  let byteCount: UInt64

  func makeView() -> NativeView {
    let pane = ImagePreviewPane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? ImagePreviewPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class ImagePreviewPane: WorkspaceSurface {
  private let canvas = Checkerboard(frame: .zero)
  private let size = WorkspaceLabel(style: .caption, secondary: true)
  private let failure = WorkspaceStatus(frame: .zero)
  private var decoded: (image: NativeImage, size: CGSize)?
  private var bytes: Data?

  override init(frame: CGRect) {
    super.init(frame: frame)
    canvas.identify(nil, label: "Image preview")
    size.align(.center)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ preview: ImagePreview) {
    if bytes != preview.data {
      bytes = preview.data
      decoded = NativeImage.decode(preview.data)
    }
    display(failure, when: decoded == nil)
    display(size, when: decoded != nil)
    display(canvas, when: decoded != nil)
    canvas.image = decoded?.image
    if let decoded {
      size.value =
        "\(Int(decoded.size.width)) x \(Int(decoded.size.height)) \(preview.format.rawValue)"
    } else {
      failure.show(
        "Cannot Display Image", symbol: "photo.badge.exclamationmark",
        detail: "This \(preview.format.rawValue) image could not be decoded.")
    }
  }

  override func placeContents() {
    guard let decoded else {
      failure.place(in: bounds)
      return
    }
    let available = max(1, bounds.width - 48)
    let captionHeight = size.height(for: available)
    let maxWidth = min(available, max(decoded.size.width, 64) * 4)
    let maxHeight = min(max(1, bounds.height - captionHeight - 56), 420)
    let scale = min(maxWidth / max(1, decoded.size.width), maxHeight / max(1, decoded.size.height))
    let width = floor(decoded.size.width * scale)
    let height = floor(decoded.size.height * scale)
    let top = floor((bounds.height - height - 8 - captionHeight) / 2)
    canvas.place(x: floor((bounds.width - width) / 2), y: top, width: width, height: height)
    size.place(x: 24, y: top + height + 8, width: available, height: captionHeight)
  }
}

private final class Checkerboard: NativeView {
  var image: NativeImage? {
    didSet {
      #if os(macOS)
        needsDisplay = true
      #else
        setNeedsDisplay()
      #endif
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .image
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      let separator = NSColor.separatorColor
    #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
      let separator = UIColor.separator
    #endif
    context.setFillColor(NativeColor.gray.withAlphaComponent(0.18).cgColor)
    let tile: CGFloat = 8
    for row in 0...Int(bounds.height / tile) {
      for column in 0...Int(bounds.width / tile) where (row + column).isMultiple(of: 2) {
        context.fill(
          CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
      }
    }
    context.interpolationQuality = .none
    image?.draw(in: bounds)
    context.setStrokeColor(separator.cgColor)
    context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
  }
}
