import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class MacWorkspaceInspectorHeader: NSView {
    static let controlSize: CGFloat = 24
    private let tabs = MacInspectorTabControl()
    private let commands = MacInspectorCommandBar()
    private var documents: MacInspectorDocumentsScrollView?
    private let divider = NSBox()
    private let separator = NSBox()
    private var rightToLeft = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("inspector-tabs")
      setAccessibilityLabel(String(localized: "Workspace tabs"))
      addSubview(tabs)
      addSubview(commands)
      for line in [divider, separator] {
        line.boxType = .separator
        addSubview(line)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: Self.controlSize + 2 * Theme.Spacing.medium + 1)
    }

    private struct LayoutMetrics: Equatable {
      let tabWidth: CGFloat
      let commandWidth: CGFloat
      let hasOpenButton: Bool
      let minimumLabelWidth: CGFloat?
      let rightToLeft: Bool
    }

    private var layoutMetrics: LayoutMetrics {
      LayoutMetrics(
        tabWidth: tabs.preferredWidth, commandWidth: commands.intrinsicContentSize.width,
        hasOpenButton: commands.hasOpenButton, minimumLabelWidth: documents?.minimumLabelWidth,
        rightToLeft: rightToLeft)
    }

    func show(_ model: InspectorHeader, environment: NativeViewContext) {
      let previousMetrics = layoutMetrics
      rightToLeft = environment.isRightToLeft
      tabs.update(
        tabs: model.commands.panels, selected: model.selection, label: model.commands.label,
        select: model.commands.select, environment: environment)
      commands.show(
        model.commands, selection: model.selection, sections: model.sections,
        isMaximized: model.isMaximized, environment: environment)
      if let next = model.commands.documents, !next.tabs.isEmpty {
        let strip = documents ?? MacInspectorDocumentsScrollView()
        if documents == nil {
          addSubview(strip, positioned: .below, relativeTo: commands)
          documents = strip
        }
        strip.show(next, environment: environment)
      } else if let strip = documents {
        strip.removeFromSuperview()
        documents = nil
      }
      let files = model.commands.documents
      let label = model.heading ?? files?.tabs.first { $0.id == files?.selected }?.title
      if accessibilityValue() as? String != label { setAccessibilityValue(label) }
      if previousMetrics != layoutMetrics { needsLayout = true }
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small
      let gap = Theme.Spacing.extraSmall
      let width = max(0, bounds.width - 2 * inset)
      let commandWidth = commands.intrinsicContentSize.width
      let separatorWidth = documents != nil || commands.hasOpenButton ? 2 * inset + 1 : 0
      // With files open, narrow panels keep the file strip and put the tools in the picker.
      let compact = documents != nil && bounds.width < 400
      let fileSpace = documents.map { $0.minimumLabelWidth + gap } ?? 0
      let tabWidth =
        compact ? 0 : tabs.width(fitting: width - commandWidth - separatorWidth - fileSpace)
      let middle = tabWidth > 0 ? tabWidth + separatorWidth : 0
      let center = floor((bounds.height - 1) / 2)
      func slot(_ leading: CGFloat, _ span: CGFloat, height: CGFloat = Self.controlSize) -> NSRect {
        NSRect(
          x: inset + (rightToLeft ? width - leading - span : leading),
          y: center - height / 2, width: span, height: height)
      }

      if tabWidth == 0, !tabs.isHidden, let focused = unsafe window?.firstResponder as? NSView,
        focused.isDescendant(of: tabs)
      {
        commands.focusPicker()
      }
      tabs.isHidden = tabWidth == 0
      tabs.place(in: slot(0, tabWidth))
      separator.isHidden = tabWidth == 0 || separatorWidth == 0
      separator.place(in: slot(tabWidth + inset, 1, height: 14))
      let actionStart = documents == nil ? middle : max(0, width - commandWidth)
      documents?.place(in: slot(middle, max(0, actionStart - middle - gap)))
      commands.place(in: slot(actionStart, max(0, width - actionStart)))
      divider.place(in: NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
  }
#endif
