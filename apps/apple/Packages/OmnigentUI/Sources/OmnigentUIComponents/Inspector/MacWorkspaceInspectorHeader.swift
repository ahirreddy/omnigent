#if os(macOS)
  import AppKit
  import SwiftUI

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

    func show<Panel: View>(_ model: MacWorkspaceInspector<Panel>, environment: EnvironmentValues) {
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
      heading.textColor = NSColor(ThemeColor.primary.resolve(in: environment))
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
      row.frame = NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight)
      let pad = Theme.Spacing.small
      let width = max(0, bounds.width - 2 * pad)
      let commandWidth = min(width, commands.intrinsicContentSize.width)
      let tabWidth = min(
        tabs.intrinsicContentSize.width, max(0, width - commandWidth - Theme.Spacing.extraSmall))
      tabs.frame = NSRect(
        x: rightToLeft ? bounds.width - pad - tabWidth : pad, y: pad, width: tabWidth,
        height: tabs.intrinsicContentSize.height)
      commands.frame = NSRect(
        x: rightToLeft ? pad : bounds.width - pad - commandWidth,
        y: (rowHeight - commands.intrinsicContentSize.height) / 2, width: commandWidth,
        height: commands.intrinsicContentSize.height)
      var top = rowHeight
      if let documents {
        documents.frame = NSRect(x: 0, y: top, width: bounds.width, height: 24)
        top += 24 + pad
      }
      if !heading.isHidden {
        heading.alignment = rightToLeft ? .right : .left
        heading.frame = NSRect(
          x: Theme.Spacing.large, y: top, width: max(0, bounds.width - 2 * Theme.Spacing.large),
          height: heading.intrinsicContentSize.height)
      }
      divider.frame = NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
  }
#endif
