#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct NativeCompletionList: NativeControlConfiguration {
    let source: ComposerCompletionRows

    typealias Coordinator = MacCompletionTable
    func makeCoordinator() -> MacCompletionTable { MacCompletionTable() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(source)
    }
  }

  private final class CompletionTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
  }

  final class MacCompletionTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = CompletionTableView()
    private var source: ComposerCompletionRows?

    override init() {
      super.init()
      table.style = .plain
      table.headerView = nil
      table.intercellSpacing = .zero
      table.backgroundColor = .clear
      table.selectionHighlightStyle = .none
      table.usesAutomaticRowHeights = false
      let column = NSTableColumn(identifier: .init("completion"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.delegate = self
      table.dataSource = self
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
    }

    func update(_ next: ComposerCompletionRows) {
      let previous = source
      source = next
      let reload = next.needsReload(after: previous)
      if reload { table.reloadData() }
      guard reload || next.highlighted != previous?.highlighted else { return }
      if !reload {
        if let index = previous?.highlighted { mark(index, selected: false) }
        if let index = next.highlighted { mark(index, selected: true) }
      }
      if let index = next.highlighted, next.items.indices.contains(index) {
        table.scrollRowToVisible(index)
      }
    }

    private func mark(_ index: Int, selected: Bool) {
      guard
        let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
          as? MacCompletionCell
      else { return }
      cell.setHighlighted(selected)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { source?.items.count ?? 0 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      guard let source else { return 0 }
      return source.buttonHeight + source.sectionHeight(at: row)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard let source else { return nil }
      let key = NSUserInterfaceItemIdentifier("completionRow")
      let cell =
        tableView.makeView(withIdentifier: key, owner: nil) as? MacCompletionCell
        ?? MacCompletionCell()
      cell.identifier = key
      cell.show(source, at: row)
      cell.activate = { [weak self, weak cell] attach in
        guard let self, let cell else { return }
        self.source?.activate(self.table.row(for: cell), attach: attach)
      }
      return cell
    }
  }

  private final class CompletionButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }

  final class MacCompletionCell: NSTableCellView {
    private let primary = CompletionButton()
    private let attach = CompletionButton()
    private let heading = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private lazy var primaryHeight = primary.heightAnchor.constraint(equalToConstant: 24)
    var activate: ((Bool) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      primary.isBordered = false
      primary.title = ""
      primary.wantsLayer = true
      primary.layer?.cornerRadius = Theme.Radius.small
      primary.target = self
      primary.action = #selector(pick)
      attach.title = "Attach"
      attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
      attach.imagePosition = .imageLeading
      attach.bezelStyle = .rounded
      attach.controlSize = .small
      attach.toolTip = "Attach the whole folder"
      attach.target = self
      attach.action = #selector(attachWhole)
      heading.textColor = .secondaryLabelColor
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      symbol.contentTintColor = .secondaryLabelColor
      detail.textColor = .secondaryLabelColor
      titleLabel.lineBreakMode = .byTruncatingMiddle
      detail.lineBreakMode = .byTruncatingTail
      titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let labels = NSStackView(views: [symbol, titleLabel, detail])
      labels.orientation = .horizontal
      labels.spacing = Theme.Spacing.small
      labels.setAccessibilityElement(false)
      for view in [symbol, titleLabel, detail] { view.setAccessibilityElement(false) }
      primary.addSubview(labels)
      let actions = NSStackView(views: [primary, attach])
      actions.orientation = .horizontal
      actions.distribution = .fill
      actions.spacing = Theme.Spacing.extraSmall
      primary.setContentHuggingPriority(.defaultLow, for: .horizontal)
      attach.setContentHuggingPriority(.required, for: .horizontal)
      attach.setContentCompressionResistancePriority(.required, for: .horizontal)
      addSubview(heading)
      addSubview(actions)
      CompletionCellLayout(
        labels: labels, symbol: symbol, primary: primary, heading: heading, actions: actions
      ).install(in: self, height: primaryHeight)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ source: ComposerCompletionRows, at index: Int) {
      let item = source.items[index]
      heading.isHidden = item.section == nil
      heading.stringValue = item.section ?? ""
      heading.font = .systemFont(ofSize: source.detailSize, weight: .medium)
      titleLabel.font = .monospacedSystemFont(ofSize: source.titleSize, weight: .regular)
      titleLabel.stringValue = item.title
      detail.isHidden = item.detail.isEmpty
      detail.font = .systemFont(ofSize: source.detailSize)
      detail.stringValue = item.detail
      symbol.image = NSImage(systemSymbolName: item.systemImage, accessibilityDescription: nil)
      primary.setAccessibilityLabel(
        [item.title, item.detail].filter { !$0.isEmpty }.joined(separator: ", "))
      primary.setAccessibilityHelp(item.isFolder ? "Opens the folder" : nil)
      primary.setAccessibilityIdentifier("composer-completion-\(item.id)")
      attach.setAccessibilityLabel("Attach whole folder \(item.title)")
      attach.setAccessibilityIdentifier("composer-completion-attach-\(item.id)")
      attach.isHidden = !item.isFolder || source.attachFolder == nil
      primaryHeight.constant = source.buttonHeight
      setHighlighted(index == source.highlighted)
    }

    func setHighlighted(_ selected: Bool) {
      primary.layer?.backgroundColor =
        selected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18).cgColor : nil
      primary.setAccessibilitySelected(selected)
    }

    @objc private func pick() { activate?(false) }
    @objc private func attachWhole() { activate?(true) }
  }
#endif
