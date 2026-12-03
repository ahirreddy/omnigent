#if os(macOS)
  import AppKit
  import SwiftUI

  /// The expanded table shares the inline grid's cells, link routing and export actions.
  final class MacExpandedMarkdownTable: NSPanel {
    init(table: MarkdownTable, values: EnvironmentValues, owner: NSWindow) {
      let size = owner.contentLayoutRect.size
      super.init(
        contentRect: CGRect(
          x: 0, y: 0, width: min(960, max(320, size.width)),
          height: min(640, max(240, size.height))),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      title = "Expanded table"
      titleVisibility = .hidden
      isReleasedWhenClosed = false
      isRestorable = false
      contentMinSize = CGSize(width: 320, height: 240)
      let style = MessageTextStyle(environment: values, code: MessageCodeFont())
      appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
      backgroundColor = NSColor(Color(style.tableColors.grid))
      let grid = ExpandedScroll(table: table, style: style, values: values)
      let controls = MessageTableControlsView(environment: nil)
      controls.table = table
      controls.showsExpand = false
      let done = closeButton()
      let root = NSView()
      contentView = root
      for item in [grid, controls, done] as [NSView] {
        item.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(item)
      }
      let margin = MessageTextMetrics.large
      let buttonSize = Theme.Control.target
      NSLayoutConstraint.activate([
        done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
        done.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
        done.widthAnchor.constraint(equalToConstant: buttonSize),
        done.heightAnchor.constraint(equalToConstant: buttonSize),
        controls.trailingAnchor.constraint(
          equalTo: done.leadingAnchor, constant: -MessageTextMetrics.extraSmall),
        controls.topAnchor.constraint(equalTo: done.topAnchor),
        controls.widthAnchor.constraint(
          equalToConstant: MarkdownTableControl.download.frame(in: .zero, rightToLeft: false).maxX),
        controls.heightAnchor.constraint(equalTo: done.heightAnchor),
        grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
        grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -margin),
        grid.topAnchor.constraint(equalTo: done.bottomAnchor, constant: margin),
        grid.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -margin),
      ])
      initialFirstResponder = done
    }

    private func closeButton() -> NSButton {
      let done = MacPressButton(title: "", target: self, action: #selector(closeTable))
      done.isBordered = false
      done.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
      done.imagePosition = .imageOnly
      done.contentTintColor = .secondaryLabelColor
      done.toolTip = "Exit fullscreen"
      done.setAccessibilityLabel("Exit fullscreen")
      done.setAccessibilityIdentifier("markdown.table.done")
      done.keyEquivalent = "\u{1b}"
      done.keyEquivalentModifierMask = []
      return done
    }

    @objc private func closeTable() { sheetParent?.endSheet(self) }
    override func cancelOperation(_ sender: Any?) { closeTable() }

    private final class ExpandedScroll: NSScrollView {
      let cells = MacMarkdownTable.Cells()
      let header = Header()

      init(table: MarkdownTable, style: MessageTextStyle, values: EnvironmentValues) {
        super.init(frame: .zero)
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        backgroundColor = NSColor(Color(style.tableColors.grid))
        borderType = .lineBorder
        cells.openURL = TranscriptTableTextCell.openURL(in: values)
        cells.show(table, style: style)
        header.colors = style.tableColors
        cells.installPinnedHeader(header)
        documentView = cells
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func layout() {
        super.layout()
        cells.fit(minimumWidth: contentView.bounds.width)
        pinHeader()
      }

      override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if clip === contentView { pinHeader() }
      }

      private func pinHeader() {
        let rect = NSRect(
          x: 0, y: max(0, contentView.bounds.minY), width: cells.frame.width,
          height: cells.headerHeight + 1)
        if header.frame != rect { header.frame = rect }
      }
    }

    private final class Header: NSView {
      var colors: MessageTableColors?
      override var isFlipped: Bool { true }

      override func draw(_ dirtyRect: NSRect) {
        guard let colors else { return }
        NSColor(Color(colors.grid)).setFill()
        dirtyRect.fill()
        NSColor(Color(colors.header)).setFill()
        dirtyRect.fill()
        NSColor(Color(colors.border)).setFill()
        let border = NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1)
        border.intersection(dirtyRect).fill()
      }
    }
  }
#endif
