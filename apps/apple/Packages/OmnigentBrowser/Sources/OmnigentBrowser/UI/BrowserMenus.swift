import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias BrowserMenuElement = NSMenuItem
  typealias BrowserPopupBase = NSPopUpButton
#else
  import UIKit
  typealias BrowserMenuElement = UIMenuElement
  typealias BrowserPopupBase = UIButton
#endif

/// Creates platform menu items directly, including checkmarks for model-backed toggles.
enum BrowserMenus {
  static func action(
    _ title: String, icon: String? = nil, checked: Bool = false, identifier: String? = nil,
    destructive: Bool = false, perform: @escaping () -> Void
  ) -> BrowserMenuElement {
    #if os(macOS)
      let item = BrowserMenuItem(title: title) { perform() }
      item.image = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      item.state = checked ? .on : .off
      item.setAccessibilityIdentifier(identifier)
      return item
    #else
      let action = UIAction(
        title: title, image: icon.flatMap { UIImage(systemName: $0) },
        attributes: destructive ? .destructive : [], state: checked ? .on : .off
      ) { _ in perform() }
      action.accessibilityIdentifier = identifier
      return action
    #endif
  }

  static func submenu(_ title: String, items: [BrowserMenuElement]) -> BrowserMenuElement {
    #if os(macOS)
      let item = NSMenuItem()
      item.title = title
      let menu = NSMenu(title: title)
      for child in items { menu.addItem(child) }
      item.submenu = menu
      return item
    #else
      return UIMenu(title: title, children: items)
    #endif
  }
}

/// A native pull-down control, used for the page menu and bookmark folders.
final class BrowserPopupButton: BrowserPopupBase {
  private let label: String
  private let symbol: String?

  init(_ label: String, symbol: String? = nil, identifier: String? = nil) {
    self.label = label
    self.symbol = symbol
    #if os(macOS)
      super.init(frame: .zero, pullsDown: true)
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      if symbol != nil { imagePosition = .imageOnly }
      toolTip = label
      setAccessibilityLabel(label)
    #else
      super.init(frame: .zero)
      configuration = .plain()
      configuration?.baseForegroundColor = .label
      configuration?.contentInsets = .zero
      if let symbol {
        configuration?.image = UIImage(systemName: symbol)
      } else {
        configuration?.title = label
      }
      showsMenuAsPrimaryAction = true
      accessibilityLabel = label
    #endif
    if let identifier { browserID(identifier) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func setGroups(_ groups: [[BrowserMenuElement]]) {
    #if os(macOS)
      let result = NSMenu()
      let title = result.addItem(withTitle: label, action: nil, keyEquivalent: "")
      if let symbol {
        title.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
      }
      for group in groups where !group.isEmpty {
        if result.numberOfItems > 1 { result.addItem(.separator()) }
        for item in group { result.addItem(item) }
      }
      menu = result
    #else
      menu = UIMenu(
        children: groups.filter { !$0.isEmpty }.map {
          UIMenu(options: .displayInline, children: $0)
        })
    #endif
  }
}
