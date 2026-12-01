#if os(macOS)
  import AppKit
  import SwiftUI

  @MainActor
  final class MacTabInlineControls: NSObject {
    private(set) var mode: MacTabModeButtons?
    private(set) var close: MacTabCloseButton?
    var setCloseHovered: ((Bool) -> Void)?
    private lazy var closeButton: MacTabCloseButton = {
      let button = MacTabCloseButton()
      button.target = self
      button.action = #selector(closeTab)
      button.hoverChanged = { [weak self] in self?.setCloseHovered?($0) }
      return button
    }()
    private var tabID = ""
    private var tabTitle = ""
    private var hoverColor = NSColor.clear
    private weak var strip: MacTabStripGroupView?

    init(strip: MacTabStripGroupView) {
      self.strip = strip
    }

    func update(
      tab: TabItemState, environment: EnvironmentValues, in owner: NSView
    ) {
      tabID = tab.id
      tabTitle = tab.displayTitle
      hoverColor = NSColor(ThemeColor.hover.resolve(in: environment))
      close?.show(title: tabTitle, id: tabID, hoverColor: hoverColor)
      if !tab.isPinned, let value = tab.viewMode, strip?.actions?.setViewMode != nil {
        let buttons: MacTabModeButtons
        if let mode {
          buttons = mode
        } else {
          buttons = MacTabModeButtons { [weak self] side in
            guard let self else { return }
            self.strip?.actions?.setViewMode?(self.tabID, side)
          }
          mode = buttons
          owner.addSubview(buttons)
          updateAccessibility(on: owner)
        }
        buttons.show(value, environment: environment, hoverColor: hoverColor)
      } else if let mode {
        mode.removeFromSuperview()
        self.mode = nil
        updateAccessibility(on: owner)
      }
    }

    func showClose(_ show: Bool, in owner: NSView) {
      guard (close != nil) != show else { return }
      if show {
        let button = closeButton
        button.show(title: tabTitle, id: tabID, hoverColor: hoverColor)
        close = button
        owner.addSubview(button)
      } else {
        close?.clearHover()
        close?.removeFromSuperview()
        close = nil
      }
      updateAccessibility(on: owner)
    }

    @objc private func closeTab() { strip?.actions?.close(tabID) }

    func hitTest(_ point: NSPoint) -> NSView? {
      close?.hitTest(point) ?? mode?.hitTest(point)
    }

    private func updateAccessibility(on owner: NSView) {
      owner.setAccessibilityChildren(([mode, close] as [NSView?]).compactMap { $0 })
    }
  }

  final class MacTabCloseButton: NSButton {
    var hoverChanged: ((Bool) -> Void)?
    private var displayedTitle: String?
    private var displayedID: String?
    private var hovered = false
    private var hoverColor = NSColor.clear

    init() {
      super.init(frame: .zero)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      image = MacTabFaceView.symbol("xmark", size: 10, weight: .bold)
      contentTintColor = .secondaryLabelColor
      toolTip = TabCloseButton.help
      setAccessibilityHelp(TabCloseButton.help)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(title: String, id: String, hoverColor: NSColor) {
      if displayedTitle != title {
        displayedTitle = title
        setAccessibilityLabel(TabCloseButton.label(title))
      }
      if displayedID != id {
        displayedID = id
        setAccessibilityIdentifier(TabCloseButton.identifier(id))
      }
      if self.hoverColor != hoverColor {
        self.hoverColor = hoverColor
        if hovered { needsDisplay = true }
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      let local = convert(point, from: unsafe superview)
      let radius = bounds.width / 2
      return hypot(local.x - bounds.midX, local.y - bounds.midY) <= radius ? hit : nil
    }

    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }

    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        hoverColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
      super.draw(dirtyRect)
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      clearHover()
    }

    func clearHover() { setHovered(false) }

    private func setHovered(_ value: Bool) {
      guard value != hovered else { return }
      hovered = value
      needsDisplay = true
      hoverChanged?(value)
    }
  }
#endif
