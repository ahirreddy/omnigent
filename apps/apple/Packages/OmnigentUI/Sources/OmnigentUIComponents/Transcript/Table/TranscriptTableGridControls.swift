#if os(macOS)
  import AppKit
  import SwiftUI

  /// Plain grids can enter the transcript window with their controls already drawn by AppKit.
  final class TranscriptTableGridControls: NSView {
    var table: MarkdownTable?
    private let environment: TranscriptTableEnvironment

    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
      super.init(frame: .zero)
      let copy = menuButton(actions: MarkdownTableAction.copy)
      let download = menuButton(actions: MarkdownTableAction.download)
      let expand = NSButton()
      expand.target = self
      expand.action = #selector(openTable)
      configure(copy, position: 0, icon: "doc.on.doc", label: "Copy table", id: "copy")
      configure(
        download, position: 1, icon: "arrow.down.circle", label: "Download table", id: "download")
      configure(
        expand, position: 2, icon: "arrow.up.left.and.arrow.down.right", label: "Expand table",
        id: "expand")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func menuButton(actions: [MarkdownTableAction]) -> NSPopUpButton {
      let button = NSPopUpButton(frame: .zero, pullsDown: true)
      (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      button.addItem(withTitle: "")
      for action in actions {
        let item = NSMenuItem(
          title: action.rawValue, action: #selector(performItem(_:)), keyEquivalent: "")
        item.target = self
        button.menu?.addItem(item)
      }
      return button
    }

    private func configure(
      _ button: NSButton, position: Int, icon: String, label: String, id: String
    ) {
      let size = Theme.Control.target
      button.frame = CGRect(
        x: CGFloat(position) * (size + Theme.Spacing.extraSmall), y: 0, width: size, height: size)
      button.isBordered = false
      button.title = ""
      let image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      if let menu = button as? NSPopUpButton {
        menu.item(at: 0)?.image = image
        menu.synchronizeTitleAndSelectedItem()
      } else {
        button.image = image
      }
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
      button.toolTip = label
      button.setAccessibilityLabel(label)
      button.setAccessibilityIdentifier("markdown.table.\(id)")
      addSubview(button)
    }

    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let action = MarkdownTableAction(rawValue: item.title) else { return }
      action.run(on: table) { file in
        MessageTextExport.save(file.text, name: file.name, type: file.type, from: self)
      }
    }

    @objc private func openTable() {
      guard let table, let parent = unsafe window else { return }
      let sheet = NSWindow()
      let content = ExpandedTable(table: table) { [weak parent, weak sheet] in
        if let sheet { parent?.endSheet(sheet) }
      }
      .transformEnvironment(\.self) { [values = environment.values] own in
        if let values { own = values }
      }
      sheet.contentViewController = NSHostingController(rootView: content)
      parent.beginSheet(sheet)
    }
  }
#endif
