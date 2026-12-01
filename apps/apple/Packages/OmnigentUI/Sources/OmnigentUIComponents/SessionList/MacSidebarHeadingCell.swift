#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacSidebarHeadingCell: NSTableCellView {
    private let name = NSTextField(labelWithString: "")
    private let activity = MacSidebarSessionActivity()
    private let disclosure = MacSidebarHeadingButton()
    private var controls: [MacSidebarHeadingButton] = []
    private var source: MacSidebarHeadingSource?
    private var environment = EnvironmentValues()
    private let observation = MacSidebarHiddenActivity()
    private var targeted = false

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(
          Theme.Control.sidebarRow, name.intrinsicContentSize.height + Theme.Spacing.small))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingTail
      name.setAccessibilityElement(false)
      activity.isHidden = true
      for view in [name, activity, disclosure] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacSidebarHeadingSource, environment: EnvironmentValues, fontSize: CGFloat) {
      if (source?.drop == nil) != (next.drop == nil) {
        if next.drop != nil { registerForDraggedTypes([.string]) } else { unregisterDraggedTypes() }
      }
      if source?.title != next.title {
        observation.cancel()
        showMarker(nil)
      }
      if source?.title != next.title || next.drop == nil { setTargeted(false) }
      source = next
      self.environment = environment
      if name.stringValue != next.title { name.stringValue = next.title }
      name.textColor = NSColor(Theme.mutedText.resolve(in: environment))
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      setAccessibilityLabel(next.title)
      while controls.count < next.controls.count {
        let control = MacSidebarHeadingButton()
        controls.append(control)
        addSubview(control)
      }
      while controls.count > next.controls.count { controls.removeLast().removeFromSuperview() }
      for (button, control) in zip(controls, next.controls) {
        button.show(control, environment: environment)
      }
      disclosure.show(next.disclosure, environment: environment)
      disclosure.setAccessibilityExpanded(next.expanded)
      setAccessibilityChildren(controls + [disclosure])
      updateMarker()
      needsLayout = true
    }

    private func updateMarker() {
      if !activity.isHidden { showMarker(activity.marker) }
      if unsafe window != nil { observeMarker() }
    }

    private func observeMarker() {
      observation.show(source?.marker) { [weak self] in self?.showMarker($0) }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { observation.cancel() } else { observeMarker() }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      setTargeted(false)
    }

    private func showMarker(_ marker: SidebarMarker?) {
      if let marker {
        let help: String =
          if case .needsYou(let count) = marker {
            NeedsYouCapsule.help(requests: count)
          } else { marker.accessibilityText }
        activity.show(marker, appearance: .init(marker, in: environment), help: help)
      }
      activity.isHidden = marker == nil
      setAccessibilityValue(marker?.accessibilityText)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded()
      let inset = Theme.Spacing.medium
      let buttonWidth = max(Theme.Control.target, ceil(name.intrinsicContentSize.height))
      let gap = Theme.Spacing.small
      let rtl = environment.layoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor(bounds.midY - height / 2),
          width: width, height: height)
      }
      let trailing = max(inset, bounds.width - inset - buttonWidth)
      disclosure.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      let mark = activity.isHidden ? CGSize.zero : activity.idealSize
      let available = trailing - inset - gap - CGFloat(controls.count) * (buttonWidth + gap)
      let width = min(
        ceil(name.intrinsicContentSize.width),
        max(0, available - (mark.width > 0 ? mark.width + gap : 0)))
      name.frame = slot(inset, width: width, height: ceil(name.intrinsicContentSize.height))
      var leading = inset + width + gap
      if !activity.isHidden {
        activity.frame = slot(leading, width: mark.width, height: mark.height)
        leading += mark.width + gap
      }
      for button in controls {
        button.frame = slot(leading, width: buttonWidth, height: bounds.height)
        leading += buttonWidth + gap
      }
    }

    private func setTargeted(_ value: Bool) {
      guard targeted != value else { return }
      targeted = value
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard targeted else { return }
      NSColor(ThemeColor.border.resolve(in: environment)).setStroke()
      let edge = NSBezierPath(
        roundedRect: bounds.insetBy(dx: Theme.Spacing.medium, dy: 1),
        xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      edge.lineWidth = 1.5
      edge.stroke()
    }

    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      guard source?.drop != nil else { return nil }
      return sender.draggingPasteboard.string(forType: .string).flatMap(
        SidebarDragItem.init(payload:))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard dragItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
      setTargeted(!operation.isEmpty)
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setTargeted(false) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      setTargeted(false)
      guard let item = dragItem(sender) else { return false }
      return source?.drop?(item) == true
    }
  }
#endif
