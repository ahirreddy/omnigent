#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacSidebarHeadingCell: NSTableCellView {
    private let name = NSTextField(labelWithString: "")
    private let activity = MacSidebarSessionActivity()
    private let disclosure = MacSidebarHeadingButton()
    private var controls: [MacSidebarHeadingButton] = []
    private var overflow: MacSidebarHeadingButton?
    private var inlineCount: Int?
    private var source: MacSidebarHeadingSource?
    private var environment = EnvironmentValues()
    private let observation = SidebarHiddenActivity()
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
      let alignment: NSTextAlignment = environment.layoutDirection == .rightToLeft ? .right : .left
      if name.alignment != alignment { name.alignment = alignment }
      name.textColor = NSColor(Theme.mutedText.resolve(in: environment))
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      setAccessibilityLabel(next.title)
      configureControls(next)
      updateMarker()
      needsLayout = true
    }

    private func configureControls(_ next: MacSidebarHeadingSource) {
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
      if next.controls.count > 1 { configureOverflow(for: next.title) }
      inlineCount = nil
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
      let gap = Theme.Spacing.tiny
      let rtl = environment.layoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor(bounds.midY - height / 2),
          width: width, height: height)
      }
      var trailing = max(inset, bounds.width - inset - buttonWidth)
      disclosure.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      let mark = activity.isHidden ? CGSize.zero : activity.idealSize
      let markRoom = mark.width > 0 ? mark.width + Theme.Spacing.extraSmall : 0
      // A truncating NSTextField also needs the two-point drawing inset on both ends.
      let titleWidth = ceil(name.intrinsicContentSize.width) + 4
      let room = trailing - inset - Theme.Spacing.extraSmall - titleWidth - markRoom
      let capacity = max(1, Int(floor(room / (buttonWidth + gap))))
      let count = controls.count <= capacity ? controls.count : capacity - 1
      updateControls(inline: count)
      if let overflow, !overflow.isHidden {
        trailing -= gap + buttonWidth
        overflow.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      }
      for button in controls.prefix(count).reversed() {
        trailing -= gap + buttonWidth
        button.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      }
      let width = max(0, trailing - inset - Theme.Spacing.extraSmall - markRoom)
      name.frame = slot(inset, width: width, height: ceil(name.intrinsicContentSize.height))
      if !activity.isHidden {
        let leading = inset + min(titleWidth, width) + Theme.Spacing.extraSmall
        activity.frame = slot(leading, width: mark.width, height: mark.height)
      }
    }

    private func configureOverflow(for section: String) {
      let button = overflow ?? MacSidebarHeadingButton()
      if overflow == nil {
        overflow = button
        addSubview(button)
      }
      let title = String(localized: "\(section) actions", locale: environment.locale)
      button.show(
        .init(
          id: "sidebar-more-\(section)", title: title, symbol: "ellipsis",
          menu: { [weak self] locale in
            let menu = NSMenu.sidebarMenu(title)
            self?.addOverflowItems(to: menu, locale: locale)
            return menu
          }),
        environment: environment)
    }

    private func addOverflowItems(to menu: NSMenu, locale: Locale) {
      guard let source, let inlineCount else { return }
      for control in source.controls.dropFirst(inlineCount) {
        if let submenu = control.menu?(locale) {
          let item = menu.addItem(withTitle: control.title, action: nil, keyEquivalent: "")
          submenu.title = control.title
          item.submenu = submenu
          item.setAccessibilityIdentifier(control.id)
        } else if let press = control.press {
          menu.sidebarAction(control.title, symbol: control.symbol, identifier: control.id) {
            press()
          }
        }
      }
    }

    private func updateControls(inline count: Int) {
      guard count != inlineCount else { return }
      inlineCount = count
      for (index, control) in controls.enumerated() { control.isHidden = index >= count }
      var children = Array(controls.prefix(count))
      if let overflow {
        overflow.isHidden = count == controls.count
        if !overflow.isHidden { children.append(overflow) }
      }
      setAccessibilityChildren(children + [disclosure])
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
