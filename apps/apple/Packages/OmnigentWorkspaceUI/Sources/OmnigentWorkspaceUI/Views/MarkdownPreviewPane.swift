import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Desktop contents sit next to the document. A narrow panel opens the same contents in a sheet.
final class MarkdownPreviewPane: WorkspaceSurface {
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
      if presented { popover.close() }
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
    if !hasHeadings && presented { popover.close() }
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
        popover.close()
      } else {
        presented = true
        popover.present(
          contents, size: CGSize(width: 320, height: 440), from: button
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
    if !visible && presented { popover.close() }
  }

  override func placeContents() {
    guard !sections.isHidden else {
      loading.place(in: bounds)
      if !presented { contents.removeFromSuperview() }
      return
    }
    let top: CGFloat = hasHeadings ? max(34, button.intrinsicContentSize.height + 8) : 0
    position(button, leading: bounds.width - top - 10, top: 0, width: top, height: top)
    if !narrow && presented { popover.close() }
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
