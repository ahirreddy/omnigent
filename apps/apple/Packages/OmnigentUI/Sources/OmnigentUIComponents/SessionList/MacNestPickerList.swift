#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacNestPickerList: NSScrollView, NSTableViewDelegate, NSTableViewDataSource {
    private let table = NSTableView()
    private var entries: [NestPickerEntry] = []
    private var actions: NestPickerActions?
    private var context = NativeViewContext()

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      table.headerView = nil
      table.style = .plain
      table.selectionHighlightStyle = .none
      table.intercellSpacing = .zero
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.addTableColumn(NSTableColumn(identifier: .init("nests")))
      table.autoresizingMask = [.width]
      table.dataSource = self
      table.delegate = self
      borderType = .bezelBorder
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = table
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ next: [NestPickerEntry], actions: NestPickerActions, in context: NativeViewContext)
    {
      let reloaded = !next.elementsEqual(entries, by: { $0.id == $1.id })
      entries = next
      self.actions = actions
      self.context = context
      let height = max(28, context.font(.body).boundingRectForFont.height + 6)
      if table.rowHeight != height { table.rowHeight = height }
      if reloaded {
        table.reloadData()
      } else {
        let range = table.rows(in: table.visibleRect)
        for index in range.location..<NSMaxRange(range) where entries.indices.contains(index) {
          let view = table.view(atColumn: 0, row: index, makeIfNecessary: false)
          (view as? Cell)?.show(entries[index], in: context)
        }
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(
      _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
      guard entries.indices.contains(row) else { return nil }
      let identifier = NSUserInterfaceItemIdentifier("nest-entry")
      let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? Cell) ?? Cell()
      cell.identifier = identifier
      cell.show(entries[row], in: context)
      cell.button.invoke = { [weak self, weak cell] in
        guard let self, let cell else { return }
        let index = self.table.row(for: cell)
        guard self.entries.indices.contains(index) else { return }
        switch self.entries[index] {
        case .destination(let session): self.actions?.join(session)
        case .page: self.actions?.more()
        case .searching, .empty: break
        }
      }
      return cell
    }

    private final class Cell: NSTableCellView {
      let button = ContentAction("", in: .init()) {}
      private let spinner = NSProgressIndicator()
      private let caption = NSTextField(labelWithString: "")
      private var searching = false

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        button.alignment = .natural
        button.cell?.lineBreakMode = .byTruncatingTail
        spinner.controlSize = .small
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        caption.textColor = .secondaryLabelColor
        addSubview(button)
        addSubview(spinner)
        addSubview(caption)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      func show(_ entry: NestPickerEntry, in context: NativeViewContext) {
        button.isHidden = !entry.isAction
        caption.isHidden = entry.isAction
        button.isEnabled = context.isEnabled && entry.isAction
        button.title = entry.title
        button.setAccessibilityLabel(entry.title)
        button.identify(entry.accessibilityID)
        button.font = context.font(.body)
        caption.font = button.font
        caption.stringValue = entry.title
        if case .destination = entry {
          button.image = NSImage(
            systemSymbolName: "square.on.square", accessibilityDescription: nil)
          button.imagePosition = .imageLeading
          button.contentTintColor = .labelColor
        } else {
          button.image = nil
          button.contentTintColor = context.controlAccent
        }
        searching = entry.id == .searching
        refreshSpinner()
        needsLayout = true
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshSpinner()
      }

      private func refreshSpinner() {
        if searching, unsafe window != nil {
          spinner.startAnimation(nil)
        } else {
          spinner.stopAnimation(nil)
        }
      }

      override func layout() {
        super.layout()
        let rect = bounds.insetBy(dx: 6, dy: 0)
        let rtl = isLayoutRightToLeft
        button.place(in: rect)
        spinner.place(
          in: CGRect(
            x: rtl ? rect.maxX - 16 : rect.minX, y: rect.midY - 8,
            width: 16, height: 16))
        let text = ContentInsets(leading: searching ? 22 : 0).inset(rect, rtl: rtl)
        let height = caption.intrinsicContentSize.height
        caption.place(
          in: CGRect(
            x: text.minX, y: text.midY - height / 2,
            width: text.width, height: height))
      }
    }
  }
#endif
