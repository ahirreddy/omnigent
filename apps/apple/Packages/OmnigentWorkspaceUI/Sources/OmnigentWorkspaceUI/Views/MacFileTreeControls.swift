#if os(macOS)
  import AppKit
  import SwiftUI

  /// The search and ordering controls shared by the inspector and document file trees.
  struct MacFileTreeControls: NSViewRepresentable {
    let model: FileTreeModel
    let isRefreshing: Bool
    let refresh: () -> Void
    @Environment(\.layoutDirection) private var direction

    func makeNSView(context: Context) -> FileTreeControlRow { FileTreeControlRow() }

    func updateNSView(_ view: FileTreeControlRow, context: Context) {
      view.show(
        model, isRefreshing: isRefreshing, refresh: refresh, rightToLeft: direction == .rightToLeft)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FileTreeControlRow, context: Context)
      -> CGSize?
    {
      CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 220, height: 22)
    }
  }

  final class FileTreeControlRow: NSView, NSTextFieldDelegate {
    private let field = NSTextField()
    private let filters = NSButton()
    private let sort = NSPopUpButton(frame: .zero, pullsDown: true)
    private let hiddenButton = NSButton()
    private let reload = NSButton()
    private var model: FileTreeModel?
    private var refresh: (() -> Void)?
    private var showsFilters = false
    private var showsHiddenFiles = false
    private var order: FileTreeSort?
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      field.bezelStyle = .roundedBezel
      field.controlSize = .small
      field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      field.placeholderString = String(localized: "Find files by name")
      field.setAccessibilityLabel(field.placeholderString)
      field.setAccessibilityIdentifier("workspace.tree.filter")
      field.delegate = self
      addSubview(field)
      configure(filters, id: "searchFilters", action: #selector(toggleFilters))
      filters.setButtonType(.toggle)
      filters.setAccessibilityLabel(String(localized: "Search filters"))
      configure(sort, id: "sort", action: nil)
      (sort.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      sort.removeAllItems()
      sort.addItem(withTitle: "")
      sort.item(at: 0)?.image = NSImage(
        systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
      for order in FileTreeSort.allCases {
        let item = NSMenuItem(
          title: order.title, action: #selector(chooseSort(_:)), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: order.symbol, accessibilityDescription: nil)
        item.representedObject = order.rawValue
        item.target = self
        sort.menu?.addItem(item)
      }
      configure(hiddenButton, id: "hidden", action: #selector(toggleHidden))
      hiddenButton.setButtonType(.toggle)
      configure(reload, id: "refresh", action: #selector(refreshFiles))
      reload.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
      reload.toolTip = String(localized: "Refresh files")
      reload.setAccessibilityLabel(reload.toolTip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure(_ button: NSButton, id: String, action: Selector?) {
      button.controlSize = .small
      button.isBordered = false
      button.title = ""
      button.imagePosition = .imageOnly
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier("workspace.tree.\(id)")
      addSubview(button)
    }

    func show(
      _ model: FileTreeModel, isRefreshing: Bool, refresh: @escaping () -> Void, rightToLeft: Bool
    ) {
      let firstUpdate = self.model == nil
      self.model = model
      self.refresh = refresh
      if self.rightToLeft != rightToLeft {
        self.rightToLeft = rightToLeft
        needsLayout = true
      }
      if model.filter != field.stringValue { field.stringValue = model.filter }
      let filtering = model.showsSearchFilters
      if firstUpdate || showsFilters != filtering {
        showsFilters = filtering
        filters.state = filtering ? .on : .off
        filters.image = NSImage(
          systemSymbolName: filtering
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
          accessibilityDescription: nil)
        filters.toolTip =
          filtering
          ? String(localized: "Hide search filters") : String(localized: "Show search filters")
      }
      let showsHidden = model.showsHidden
      if firstUpdate || showsHiddenFiles != showsHidden {
        showsHiddenFiles = showsHidden
        let help =
          showsHidden
          ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
        hiddenButton.state = showsHidden ? .on : .off
        hiddenButton.image = NSImage(
          systemSymbolName: showsHidden ? "eye.slash" : "eye", accessibilityDescription: nil)
        hiddenButton.toolTip = help
        hiddenButton.setAccessibilityLabel(help)
      }
      let order = model.sort
      if self.order != order {
        self.order = order
        let sortHelp = String(localized: "Sort files: \(order.title)")
        sort.toolTip = sortHelp
        sort.setAccessibilityLabel(sortHelp)
        for item in sort.itemArray.dropFirst() {
          item.state = item.representedObject as? String == order.rawValue ? .on : .off
        }
      }
      reload.isEnabled = !isRefreshing
    }

    override func layout() {
      super.layout()
      let unit = min(24, bounds.width / 4)
      let width = max(0, bounds.width - 4 * unit)
      let height = min(22, bounds.height)
      let originY = floor(bounds.midY - height / 2)
      field.frame = CGRect(
        x: rightToLeft ? bounds.maxX - width : bounds.minX, y: originY, width: width, height: height
      )
      for (index, button) in [filters, sort, hiddenButton, reload].enumerated() {
        let start = width + CGFloat(index) * unit
        let originX = rightToLeft ? bounds.maxX - start - unit : bounds.minX + start
        button.frame = CGRect(x: originX, y: originY, width: unit, height: height)
      }
    }

    func controlTextDidChange(_ notification: Notification) { model?.filter = field.stringValue }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
        let model
      else { return false }
      Task { await model.searchNow() }
      return true
    }

    @objc private func toggleFilters() { model?.showsSearchFilters.toggle() }
    @objc private func toggleHidden() { model?.showsHidden.toggle() }
    @objc private func refreshFiles() { refresh?() }
    @objc private func chooseSort(_ item: NSMenuItem) {
      guard let raw = item.representedObject as? String, let order = FileTreeSort(rawValue: raw)
      else { return }
      model?.sort = order
    }
  }
#endif
