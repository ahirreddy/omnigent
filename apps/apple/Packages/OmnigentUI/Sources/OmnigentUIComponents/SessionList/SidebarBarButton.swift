import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias SidebarBarButtonBase = MacPressButton
#else
  import UIKit
  typealias SidebarBarButtonBase = TouchPrimaryActionButton
#endif

final class SidebarBarButton: SidebarBarButtonBase {
  private var command: SidebarBarAction?
  private(set) var measuredSize = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      target = self
      action = #selector(press)
      isBordered = false
      bezelStyle = .regularSquare
    #else
      isPointerInteractionEnabled = true
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(_ next: SidebarBarAction, environment: NativeViewContext, redraw: Bool) -> Bool {
    let previous = command
    command = next
    let enabled = next.enabled && environment.isEnabled
    if isEnabled != enabled { isEnabled = enabled }
    let sameMenu =
      previous?.choices.elementsEqual(next.choices) {
        $0.id == $1.id && $0.title == $1.title
      } == true
    if !redraw, sameMenu, previous?.id == next.id, previous?.title == next.title,
      previous?.symbol == next.symbol, previous?.hint == next.hint
    {
      return false
    }
    let style = environment.font(.callout, weight: next.id == "undo-action" ? .semibold : nil)
    let font = style
    measuredSize = size(for: next, font: font)
    let tint =
      next.id == "undo-dismiss"
      ? Theme.secondary.resolve(in: environment)
      : Theme.accent.resolve(in: environment)
    toolTip = next.hint ?? next.title
    #if os(macOS)
      if previous?.id != next.id { cancelPress() }
      self.font = font
      contentTintColor = tint
      image = next.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      imagePosition = next.symbol == nil ? .noImage : .imageOnly
      title = next.symbol == nil ? next.title : ""
      keyEquivalent = next.id == "undo-action" ? "z" : ""
      keyEquivalentModifierMask = .command
      setAccessibilityIdentifier(next.id)
      setAccessibilityLabel(next.title)
      setAccessibilityHelp(next.hint)
      cell?.setAccessibilityIdentifier(next.id)
      cell?.setAccessibilityLabel(next.title)
      setAccessibilityRole(next.choices.isEmpty ? .button : .popUpButton)
    #else
      accessibilityIdentifier = next.id
      accessibilityLabel = next.title
      accessibilityHint = next.hint
      tintColor = tint
      setImage(next.symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
      setTitle(next.symbol == nil ? next.title : nil, for: .normal)
      setTitleColor(tint, for: .normal)
      titleLabel?.font = font
      titleLabel?.adjustsFontForContentSizeCategory = true
      if !sameMenu { updateMenu(next.choices) }
    #endif
    return true
  }

  private func size(for action: SidebarBarAction, font: PlatformFont) -> CGSize {
    let side = max(Theme.Control.target, ceil(font.pointSize * 1.5))
    guard action.symbol == nil else { return CGSize(width: side, height: side) }
    let width = NSAttributedString(string: action.title, attributes: [.font: font]).size().width
    return CGSize(width: max(side, ceil(width) + Theme.Spacing.small), height: side)
  }

  @objc private func press() {
    guard isEnabled, let command else { return }
    #if os(macOS)
      if !command.choices.isEmpty {
        let menu = NSMenu()
        for choice in command.choices {
          if choice.id == nil { menu.addItem(.separator()) }
          let item = NSMenuItem(
            title: choice.title, action: #selector(choose(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = choice.id
          menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: bounds.maxY), in: self)
        return
      }
    #endif
    command.run?()
  }

  private func select(_ id: String?) {
    guard isEnabled else { return }
    command?.choices.first { $0.id == id }?.run()
  }

  #if os(macOS)
    @objc private func choose(_ item: NSMenuItem) { select(item.representedObject as? String) }
  #else
    override func accessibilityActivate() -> Bool {
      guard showsMenuAsPrimaryAction else { return super.accessibilityActivate() }
      guard isEnabled, window != nil, menu != nil else { return false }
      performPrimaryAction()
      return true
    }

    private func updateMenu(_ choices: [SidebarBarAction.Choice]) {
      showsMenuAsPrimaryAction = !choices.isEmpty
      guard !choices.isEmpty else {
        menu = nil
        return
      }
      menu = UIMenu(
        children: choices.map { choice -> UIMenuElement in
          let id = choice.id
          let action = UIAction(title: choice.title) { [weak self] _ in self?.select(id) }
          return id == nil ? UIMenu(options: .displayInline, children: [action]) : action
        })
    }
  #endif
}
