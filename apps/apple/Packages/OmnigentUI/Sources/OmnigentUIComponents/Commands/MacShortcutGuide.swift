#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacShortcutGuide: NSViewRepresentable {
    let groups: [ShortcutGroup]
    let dismiss: () -> Void

    func makeNSView(context: Context) -> MacShortcutReference { MacShortcutReference() }

    func updateNSView(_ view: MacShortcutReference, context: Context) {
      view.dismiss = dismiss
      view.show(groups, locale: context.environment.locale)
    }
  }

  final class MacShortcutPanel: NSPanel {
    let guide = MacShortcutReference()

    init(dismiss: @escaping () -> Void) {
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
        styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
      isReleasedWhenClosed = false
      isRestorable = false
      guide.dismiss = dismiss
      contentView = guide
      initialFirstResponder = guide.table
      defaultButtonCell = guide.done.cell as? NSButtonCell
    }

    override func cancelOperation(_ sender: Any?) { guide.dismiss?() }
  }

  final class MacShortcutReference: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Entry: Equatable {
      case heading(String)
      case shortcut(ShortcutRow)
    }

    let table = NSTableView()
    let done = NSButton()
    private let title = NSTextField(labelWithString: "")
    private var groups: [ShortcutGroup] = []
    private var entries: [Entry] = []
    private var locale: Locale?
    var dismiss: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityIdentifier("keyboard-shortcuts")
      setAccessibilityElement(false)
      title.font = .preferredFont(forTextStyle: .headline)
      done.bezelStyle = .rounded
      done.target = self
      done.action = #selector(closeSheet)
      done.keyEquivalent = "\r"
      done.setAccessibilityIdentifier("shortcuts-done")

      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
      column.resizingMask = .autoresizingMask
      column.minWidth = 0
      table.addTableColumn(column)
      table.headerView = nil
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.style = .plain
      table.floatsGroupRows = false
      table.selectionHighlightStyle = .none
      table.usesAutomaticRowHeights = true
      table.delegate = self
      table.dataSource = self

      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      for view in [title, done, scroll] as [NSView] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
      }
      NSLayoutConstraint.activate([
        title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
        title.centerYAnchor.constraint(equalTo: done.centerYAnchor),
        title.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -12),
        done.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        done.topAnchor.constraint(equalTo: topAnchor, constant: 12),
        scroll.topAnchor.constraint(equalTo: done.bottomAnchor, constant: 10),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ next: [ShortcutGroup], locale: Locale) {
      if self.locale != locale {
        self.locale = locale
        title.stringValue = String(localized: "Keyboard shortcuts", locale: locale)
        done.title = String(localized: "Done", locale: locale)
        table.setAccessibilityLabel(title.stringValue)
      }
      guard groups != next else { return }
      let previous = entries
      groups = next
      entries = next.flatMap { group in
        [.heading(group.note.map { "\(group.title) · \($0)" } ?? group.title)]
          + group.rows.map(Entry.shortcut)
      }
      if entries.count != previous.count {
        table.reloadData()
      } else {
        let changed = IndexSet(entries.indices.filter { entries[$0] != previous[$0] })
        table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
      }
    }

    @objc private func closeSheet() { dismiss?() }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if case .heading = entries[row] { return true }
      return false
    }

    func tableView(
      _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
      let heading = self.tableView(tableView, isGroupRow: row)
      let identifier = NSUserInterfaceItemIdentifier(heading ? "shortcut-heading" : "shortcut-row")
      let cell =
        tableView.makeView(withIdentifier: identifier, owner: self) as? ShortcutCell
        ?? ShortcutCell(heading: heading)
      cell.identifier = identifier
      switch entries[row] {
      case .heading(let text): cell.show(title: text, keys: nil)
      case .shortcut(let shortcut): cell.show(title: shortcut.title, keys: shortcut.keys)
      }
      return cell
    }
  }

  private final class ShortcutCell: NSTableCellView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let keys = NSTextField(labelWithString: "")

    init(heading: Bool) {
      super.init(frame: .zero)
      label.font = .preferredFont(forTextStyle: heading ? .headline : .body)
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      keys.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      keys.textColor = .secondaryLabelColor
      keys.setContentCompressionResistancePriority(.required, for: .horizontal)
      setAccessibilityElement(true)
      setAccessibilityRole(heading ? NSAccessibility.Role(rawValue: "AXHeading") : .staticText)
      for field in [label, keys] {
        field.setAccessibilityElement(false)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
      }
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
        label.topAnchor.constraint(equalTo: topAnchor, constant: heading ? 8 : 4),
        label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        label.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -12),
        keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        keys.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(title: String, keys: String?) {
      label.stringValue = title
      self.keys.stringValue = keys ?? ""
      setAccessibilityLabel(title)
      setAccessibilityValue(keys)
    }
  }
#endif
