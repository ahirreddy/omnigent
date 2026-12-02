#if os(macOS)
  import AppKit
  import SwiftUI

  extension PaneHeaderControls: NSViewRepresentable {
    func makeNSView(context: Context) -> MacPaneHeaderBar { MacPaneHeaderBar() }

    func updateNSView(_ view: MacPaneHeaderBar, context: Context) {
      view.show(
        self, mirrored: context.environment.layoutDirection == .rightToLeft,
        enabled: context.environment.isEnabled)
    }
  }

  final class MacPaneHeaderBar: NSVisualEffectView {
    private var controls: PaneHeaderControls?
    private let badge = NSTextField(labelWithString: "")
    private let picker = PaneMenuButton()
    private let more = PaneMenuButton()
    private let right = PaneActionButton()
    private let down = PaneActionButton()
    private let hide = PaneActionButton()
    private let close = PaneActionButton()
    private var mirrored = false
    private var visibleButtons: [NSButton] = []
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      material = .headerView
      blendingMode = .withinWindow
      badge.font = .monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
      badge.alignment = .center
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 3
      for view in [badge, picker, right, down, hide, more, close] { addSubview(view) }
      for button in [picker, right, down, hide, more, close] {
        button.isBordered = false
        button.controlSize = .small
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.setAccessibilityElement(true)
      }
      picker.cell?.lineBreakMode = .byTruncatingTail
      picker.provider = { [weak self] in self?.tabMenu() }
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.setAccessibilityLabel(String(localized: "Pane Actions"))
      more.provider = { [weak self] in self?.actionMenu() }
      install(right, .splitRight)
      install(down, .splitDown)
      install(hide, .hide)
      install(close, .close)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func install(_ button: NSButton, _ command: PaneHeaderAction) {
      button.title = ""
      button.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      button.setAccessibilityLabel(command.title)
      button.toolTip = command.title
      button.tag = command.rawValue
      button.target = self
      button.action = #selector(performCommand(_:))
    }

    func show(_ next: PaneHeaderControls, mirrored: Bool, enabled: Bool) {
      let previous = controls?.state
      controls = next
      let state = next.state
      if picker.isEnabled != enabled {
        for button in [picker, right, down, hide, more, close] { button.isEnabled = enabled }
      }
      guard state != previous || self.mirrored != mirrored else { return }
      if previous?.focused != state.focused {
        picker.setAccessibilitySelected(state.focused)
        needsDisplay = true
      }
      self.mirrored = mirrored
      badge.stringValue = String(state.number)
      badge.setAccessibilityLabel(String(localized: "Pane \(state.number)"))
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      if previous?.symbol != state.symbol {
        picker.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)
      }
      if previous?.title != state.title { picker.title = state.title }
      picker.alignment = mirrored ? .right : .left
      picker.imagePosition = mirrored ? .imageRight : .imageLeft
      picker.setAccessibilityLabel(String(localized: "Pane \(state.number), \(state.title)"))
      picker.setAccessibilityIdentifier("workspace-pane-tab-\(state.id)")
      picker.toolTip = String(localized: "Choose a tab for pane \(state.number)")
      more.setAccessibilityIdentifier("workspace-pane-actions-\(state.id)")
      more.toolTip = String(localized: "Actions for pane \(state.number)")
      hide.setAccessibilityIdentifier("workspace-pane-hide-\(state.id)")
      hide.toolTip = String(localized: "Hide pane \(state.number) and keep its tab open")
      close.setAccessibilityIdentifier("workspace-pane-close-\(state.id)")
      close.setAccessibilityLabel(state.closeLabel)
      close.toolTip =
        state.canClose
        ? state.closeLabel : String(localized: "Close this pane and keep the session tab open")
      needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      needsDisplay = true
    }

    override func layout() {
      super.layout()
      guard let state = controls?.state else { return }
      let buttons =
        bounds.width < 280
        ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
      if buttons != visibleButtons {
        visibleButtons = buttons
        for button in [right, down, hide, more, close] {
          let visible = buttons.contains(button)
          button.isHidden = !visible
          button.setAccessibilityElement(visible)
        }
        let children: [NSView] = [badge, picker] + buttons
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      }
      let frames = PaneHeaderFrames(
        bounds: bounds, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
        mirrored: mirrored)
      badge.frame = frames.badge
      picker.frame = frames.picker
      for (index, button) in buttons.enumerated() { button.frame = frames.action(at: index) }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      (controls?.state.focused == true ? NSColor.controlAccentColor : NSColor.separatorColor)
        .setFill()
      NSBezierPath.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }

    private func tabMenu() -> NSMenu? {
      guard let controls else { return nil }
      let menu = NSMenu()
      for choice in controls.tabChoices() {
        let item = menu.addItem(
          withTitle: choice.title, action: #selector(selectTab(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = controls.state.id
        item.identifier = NSUserInterfaceItemIdentifier(choice.id)
        item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
        item.state = choice.isCurrent ? .on : .off
      }
      return menu
    }

    private func actionMenu() -> NSMenu? {
      guard let controls else { return nil }
      let menu = NSMenu()
      let commands: [PaneHeaderAction] =
        controls.state.canClose ? [.splitRight, .splitDown, .hide] : [.splitRight, .splitDown]
      for command in commands {
        let item = menu.addItem(
          withTitle: command.title, action: #selector(performMenuCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = controls.state.id
        item.tag = command.rawValue
        item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
      }
      return menu
    }

    @objc private func selectTab(_ sender: NSMenuItem) {
      guard picker.isEnabled, let controls, let pane = sender.representedObject as? String,
        controls.state.id == pane, let id = sender.identifier?.rawValue
      else { return }
      controls.store.showTab(id, inPane: pane)
    }

    @objc private func performCommand(_ sender: NSButton) {
      if let action = PaneHeaderAction(rawValue: sender.tag) { controls?.perform(action) }
    }

    @objc private func performMenuCommand(_ sender: NSMenuItem) {
      guard picker.isEnabled, let controls, let pane = sender.representedObject as? String,
        controls.state.id == pane, let action = PaneHeaderAction(rawValue: sender.tag)
      else { return }
      controls.perform(action)
    }
  }

  private class PaneActionButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHiddenOrHasHiddenAncestor && sendAction(action, to: target)
    }
  }

  private final class PaneMenuButton: PaneActionButton {
    var provider: (() -> NSMenu?)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func menu(for event: NSEvent) -> NSMenu? { isEnabled ? provider?() : nil }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, !isHiddenOrHasHiddenAncestor, let menu = provider?() else { return false }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
  }
#endif
