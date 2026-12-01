#if os(macOS)
  import AppKit
  import SwiftUI

  /// Trailing actions for the session under the pointer. The menu is built only when requested.
  final class MacSidebarSessionControls: NSView {
    let pin = NSButton()
    let archive = NSButton()
    private let more = NSButton()
    private var current: SessionRowMenu?
    private var environment = EnvironmentValues()

    override init(frame: NSRect) {
      super.init(frame: frame)
      for (button, action) in [
        (pin, #selector(togglePin)), (archive, #selector(toggleArchive)),
        (more, #selector(openMenu)),
      ] {
        button.title = ""
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        addSubview(button)
      }
      set(more, title: String(localized: "More actions"), symbol: "ellipsis")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ menu: SessionRowMenu, quickActions: Bool, in environment: EnvironmentValues) {
      current = menu
      self.environment = environment
      let session = menu.session
      let hidePin = !quickActions || !menu.offersPin
      let hideArchive = !quickActions || menu.actions.setArchived == nil || !session.canArchive
      if pin.isHidden != hidePin || archive.isHidden != hideArchive {
        pin.isHidden = hidePin
        archive.isHidden = hideArchive
        needsLayout = true
      }
      pin.isEnabled = environment.isEnabled && (session.isPinned || !menu.pinLimitReached)
      archive.isEnabled = environment.isEnabled
      more.isEnabled = environment.isEnabled
      if !pin.isHidden {
        set(
          pin, title: session.isPinned ? String(localized: "Unpin") : String(localized: "Pin"),
          symbol: session.isPinned ? "pin.slash" : "pin")
      }
      if !archive.isHidden {
        set(
          archive,
          title: session.isArchived ? String(localized: "Unarchive") : String(localized: "Archive"),
          symbol: session.isArchived ? "tray.and.arrow.up" : "archivebox")
      }
    }

    private func set(_ button: NSButton, title: String, symbol: String) {
      guard button.toolTip != title else { return }
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
      button.toolTip = title
      button.setAccessibilityLabel(title)
    }

    @objc private func togglePin() { current?.togglePin() }

    @objc private func toggleArchive() {
      guard let current, current.session.canArchive else { return }
      current.actions.setArchived?(current.session, !current.session.isArchived)
    }

    @objc private func openMenu() {
      guard let current else { return }
      NSHostingMenu(rootView: SessionRowMenuItems(menu: current).environment(\.self, environment))
        .popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    private static let buttonWidth: CGFloat = 19
    private var buttons: [NSButton] { [pin, archive, more].filter { !$0.isHidden } }
    var width: CGFloat {
      CGFloat(buttons.count) * (Self.buttonWidth + Theme.Spacing.tiny) - Theme.Spacing.tiny
    }

    override func layout() {
      super.layout()
      let shown = buttons
      let spacing = Theme.Spacing.tiny
      let width = min(
        Self.buttonWidth,
        max(0, (bounds.width - CGFloat(shown.count - 1) * spacing) / CGFloat(shown.count)))
      for (index, button) in shown.enumerated() {
        button.frame = NSRect(
          x: CGFloat(index) * (width + spacing), y: 0, width: width, height: bounds.height)
      }
    }
  }

  struct MacSidebarRowHighlight: Equatable {
    let selection: Color?
    let hover: Color?
    let border: Color?

    init(selected: Bool, hovered: Bool, in environment: EnvironmentValues) {
      let fill = environment.appearsActive ? Theme.selection : ThemeColor.primary.opacity(0.08)
      selection = selected ? fill.resolve(in: environment) : nil
      hover = hovered ? ThemeColor.hover.resolve(in: environment) : nil
      border =
        selected && environment.colorSchemeContrast == .increased
        ? ThemeColor.border.resolve(in: environment) : nil
    }

    func draw(in bounds: CGRect, box: SidebarBoxPart?, indent: CGFloat) {
      guard selection != nil || hover != nil else { return }
      let inset = 2 * Theme.Spacing.medium
      let top = box?.opens == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      let bottom = box?.closes == true ? SidebarBoxMetrics.padding + SidebarBoxMetrics.gap : 1
      let rect = CGRect(
        x: inset + indent, y: top, width: bounds.width - 2 * inset - indent,
        height: bounds.height - top - bottom)
      guard rect.width > 0, rect.height > 0 else { return }
      let shape = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      if let selection {
        NSColor(selection).setFill()
        shape.fill()
      }
      if let hover {
        NSColor(hover).setFill()
        shape.fill()
      }
      if let border {
        NSColor(border).setStroke()
        shape.stroke()
      }
    }
  }
#endif
