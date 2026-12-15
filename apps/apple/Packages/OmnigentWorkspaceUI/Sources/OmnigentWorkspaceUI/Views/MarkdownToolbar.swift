import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A scrollable formatting toolbar. Insert Table and Copy remain available between edits.
final class MarkdownToolbar: WorkspaceSurface {
  private static let groups: [[MarkdownFormat]] = [
    [.paragraph, .heading1, .heading2, .heading3, .quote],
    [.bold, .italic, .strikethrough, .code, .link],
    [.bulletList, .numberedList, .taskList],
  ]

  private let strip = WorkspaceStrip(frame: .zero)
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
      strip.scroll.hasHorizontalScroller = false
      copyButton.isBordered = false
      copyButton.toolTip = "Copy the selection, or the whole Markdown file"
      search.keyEquivalent = "f"
      search.keyEquivalentModifierMask = .command
    #else
      strip.scroll.showsHorizontalScrollIndicator = false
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
    strip.document.addSubview(table)
    strip.document.addSubview(copyButton)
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
      strip.document.display(button, when: formatting)
    }
    for rule in rules { strip.document.display(rule, when: formatting) }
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
      popover.close()
      if let insertTable {
        insertTable(rows, columns)
      } else {
        controller?.insertTable(rows: rows, columns: columns)
      }
    }
    popover.present(picker, size: picker.size, from: table)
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
