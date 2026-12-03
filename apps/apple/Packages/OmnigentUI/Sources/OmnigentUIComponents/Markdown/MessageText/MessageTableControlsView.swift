#if os(macOS)
  import AppKit
  import SwiftUI

  /// The same native action row for selectable transcript grids and drawn TextKit tables.
  final class MessageTableControlsView: NSView {
    var table: MarkdownTable?
    var onExpand: (() -> Void)?
    var direction: LayoutDirection? { didSet { if oldValue != direction { needsLayout = true } } }
    var showsExpand = true {
      didSet { if showsExpand != oldValue { subviews.last?.isHidden = !showsExpand } }
    }
    private let environment: TranscriptTableEnvironment?

    init(environment: TranscriptTableEnvironment?) {
      self.environment = environment
      super.init(frame: .zero)
      for control in MarkdownTableControl.allCases {
        let button: NSButton
        if control == .expand {
          button = NSButton()
          button.target = self
          button.action = #selector(openTable)
        } else {
          button = menuButton(actions: control.actions)
        }
        configure(button, for: control)
        addSubview(button)
      }
    }

    convenience init(table: MarkdownTable, palette: MessageTextPalette) {
      let style = palette.style
      var values = EnvironmentValues()
      values.typeRamp = style.ramp
      values.colorScheme = style.isDark ? .dark : .light
      let environment = TranscriptTableEnvironment()
      environment.values = values
      self.init(environment: environment)
      self.table = table
      appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
    }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let rightToLeft =
        direction.map { $0 == .rightToLeft }
        ?? (userInterfaceLayoutDirection == .rightToLeft)
      for (control, button) in zip(MarkdownTableControl.allCases, subviews) {
        let frame = control.frame(
          in: bounds, rightToLeft: rightToLeft)
        if button.frame != frame { button.frame = frame }
      }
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

    private func configure(_ button: NSButton, for control: MarkdownTableControl) {
      button.isBordered = false
      button.title = ""
      let image = NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil)
      if let menu = button as? NSPopUpButton {
        menu.item(at: 0)?.image = image
        menu.synchronizeTitleAndSelectedItem()
      } else {
        button.image = image
      }
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
      button.toolTip = control.label
      button.setAccessibilityLabel(control.label)
      button.setAccessibilityIdentifier(control.identifier)
    }

    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let action = MarkdownTableAction(rawValue: item.title) else { return }
      action.run(on: table) { file in
        MessageTextExport.save(file.text, name: file.name, type: file.type, from: self)
      }
    }

    func presentNativeTable(in values: EnvironmentValues?) -> Bool {
      guard let parent = unsafe window, let table, let values,
        values.layoutDirection == .leftToRight, values.dynamicTypeSize == .large,
        MacMarkdownTable.supports(table)
      else { return false }
      parent.beginSheet(MacExpandedMarkdownTable(table: table, values: values, owner: parent))
      return true
    }

    @objc private func openTable() {
      if let onExpand {
        onExpand()
        return
      }
      if presentNativeTable(in: environment?.values) { return }
      guard let table, let parent = unsafe window else { return }
      let sheet = NSWindow()
      let content = ExpandedTable(table: table) { [weak parent, weak sheet] in
        if let sheet { parent?.endSheet(sheet) }
      }
      .transformEnvironment(\.self) { [values = environment?.values] own in
        if let values { own = values }
      }
      sheet.contentViewController = NSHostingController(rootView: content)
      parent.beginSheet(sheet)
    }
  }
#endif
