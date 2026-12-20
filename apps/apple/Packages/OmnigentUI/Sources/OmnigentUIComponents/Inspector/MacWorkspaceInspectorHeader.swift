import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacWorkspaceInspectorHeader: NSView {
    private let row = NSView()
    private let tabs = MacInspectorTabControl()
    private let commands = MacInspectorCommandBar()
    private var documents: MacInspectorDocumentsScrollView?
    private let heading = NSTextField(labelWithString: "")
    private let divider = NSBox()
    private var rightToLeft = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      row.setAccessibilityElement(true)
      row.setAccessibilityRole(.group)
      row.setAccessibilityIdentifier("inspector-tabs")
      row.addSubview(tabs)
      row.addSubview(commands)
      addSubview(row)
      let font = NSFont.preferredFont(forTextStyle: .callout)
      heading.font = NSFont.systemFont(ofSize: font.pointSize, weight: .medium)
      heading.lineBreakMode = .byTruncatingTail
      heading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
      heading.cell?.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
      addSubview(heading)
      divider.boxType = .separator
      addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var rowHeight: CGFloat { tabs.intrinsicContentSize.height + 2 * Theme.Spacing.small }
    override var intrinsicContentSize: NSSize {
      let strip = documents == nil ? 0 : 24 + Theme.Spacing.small
      let title = heading.isHidden ? 0 : heading.intrinsicContentSize.height + Theme.Spacing.small
      return NSSize(width: NSView.noIntrinsicMetric, height: rowHeight + strip + title + 1)
    }

    func show(_ model: InspectorHeader, environment: NativeViewContext) {
      let priorHeight = intrinsicContentSize.height
      let priorTabsWidth = tabs.intrinsicContentSize.width
      let priorCommandWidth = commands.intrinsicContentSize.width
      let direction = environment.layoutDirection == .rightToLeft
      tabs.update(
        tabs: model.commands.panels, selected: model.selection, label: model.commands.label,
        select: model.commands.select, environment: environment)
      commands.show(
        model.commands, sections: model.sections, isMaximized: model.isMaximized,
        environment: environment)
      if let next = model.commands.documents, !next.tabs.isEmpty {
        let strip = documents ?? MacInspectorDocumentsScrollView()
        if documents == nil {
          addSubview(strip)
          documents = strip
        }
        strip.show(next, environment: environment)
      } else if let strip = documents {
        strip.removeFromSuperview()
        documents = nil
      }
      if heading.stringValue != model.heading ?? "" { heading.stringValue = model.heading ?? "" }
      heading.isHidden = model.heading == nil
      heading.textColor = ThemeColor.primary.resolve(in: environment)
      if priorHeight != intrinsicContentSize.height {
        invalidateIntrinsicContentSize()
        unsafe superview?.needsLayout = true
        needsLayout = true
      }
      if direction != rightToLeft || priorTabsWidth != tabs.intrinsicContentSize.width
        || priorCommandWidth != commands.intrinsicContentSize.width
      {
        rightToLeft = direction
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      row.place(in: bounds)
      let pad = Theme.Spacing.small
      let width = max(0, bounds.width - 2 * pad)
      let size = commands.intrinsicContentSize
      let commandWidth = min(width, size.width)
      let reserved = commandWidth + Theme.Spacing.extraSmall
      // On narrow panels the actions share the heading or the open-files strip instead.
      let wrapped = width - reserved < tabs.minimumSymbolWidth
      let tabWidth = min(tabs.intrinsicContentSize.width, wrapped ? width : width - reserved)
      tabs.place(
        in: NSRect(
          x: rightToLeft ? bounds.width - pad - tabWidth : pad, y: bounds.height - rowHeight + pad,
          width: tabWidth, height: tabs.intrinsicContentSize.height))
      var commandCenter = rowHeight / 2
      var top = rowHeight
      if let documents {
        let inset = wrapped && heading.isHidden ? reserved + pad : 0
        if inset > 0 { commandCenter = top + 12 }
        documents.place(
          in: NSRect(
            x: rightToLeft ? inset : 0, y: top, width: max(0, bounds.width - inset), height: 24))
        top += 24 + pad
      }
      if !heading.isHidden {
        let inset = wrapped ? reserved : 0
        if wrapped { commandCenter = top + heading.intrinsicContentSize.height / 2 }
        heading.alignment = rightToLeft ? .right : .left
        heading.place(
          in: NSRect(
            x: Theme.Spacing.large + (rightToLeft ? inset : 0), y: top,
            width: max(0, bounds.width - 2 * Theme.Spacing.large - inset),
            height: heading.intrinsicContentSize.height))
      }
      commands.place(
        in: NSRect(
          x: rightToLeft ? pad : bounds.width - pad - commandWidth,
          y: floor(bounds.height - commandCenter - size.height / 2),
          width: commandWidth, height: size.height))
      divider.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
  }
#endif
