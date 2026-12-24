#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Cross-platform menu entry built dynamically when a menu or context menu opens.
public struct NativeMenuItem {
  /// Visible menu title.
  public var title: String
  /// Optional SF Symbol name.
  public var symbol: String?
  /// Optional accessibility / UI identifier.
  public var identifier: String?
  /// Whether the item can be chosen.
  public var isEnabled: Bool
  /// Whether the item displays a checkmark.
  public var isSelected: Bool
  /// Whether the item represents a destructive action.
  public var isDestructive: Bool
  /// Optional tooltip (macOS) or subtitle (iOS).
  public var help: String?
  /// Optional section group header title.
  public var group: String?
  /// Inserts a visual separator immediately before this item.
  public var separatorBefore: Bool
  /// Nested submenu items; non-empty entries open a submenu instead of invoking ``perform``.
  public var children: [NativeMenuItem]
  /// Optional keyboard shortcut character on macOS.
  public var keyEquivalent: String
  /// Action executed on the main actor when selected.
  public var perform: @MainActor () -> Void

  /// Creates a menu entry.
  public init(
    title: String, symbol: String? = nil, identifier: String? = nil, isEnabled: Bool = true,
    isSelected: Bool = false, isDestructive: Bool = false, help: String? = nil,
    group: String? = nil, separatorBefore: Bool = false, children: [NativeMenuItem] = [],
    keyEquivalent: String = "", perform: @escaping @MainActor () -> Void = {}
  ) {
    self.title = title
    self.symbol = symbol
    self.identifier = identifier
    self.isEnabled = isEnabled
    self.isSelected = isSelected
    self.isDestructive = isDestructive
    self.help = help
    self.group = group
    self.separatorBefore = separatorBefore
    self.children = children
    self.keyEquivalent = keyEquivalent
    self.perform = perform
  }
}

/// Cross-platform menu builders turning ``NativeMenuItem`` trees into `NSMenu` or `UIMenu`.
@MainActor
public enum NativeMenu {
  #if os(macOS)
    /// Builds an `NSMenu` honoring groups, separators, key equivalents, and nested submenus.
    public static func makeNSMenu(_ items: [NativeMenuItem], title: String = "") -> NSMenu {
      let menu = NSMenu(title: title)
      menu.autoenablesItems = false
      populate(menu, with: items)
      return menu
    }

    static func populate(_ menu: NSMenu, with items: [NativeMenuItem]) {
      var currentGroup: String?
      for entry in items {
        if currentGroup != entry.group {
          currentGroup = entry.group
          if let group = entry.group {
            menu.addItem(.sectionHeader(title: group))
          } else if entry.separatorBefore && !menu.items.isEmpty {
            menu.addItem(.separator())
          }
        } else if entry.separatorBefore && !menu.items.isEmpty {
          menu.addItem(.separator())
        }
        menu.addItem(entry.makeNSMenuItem())
      }
    }
  #else
    /// Builds a `UIMenu` honoring groups, separators, and nested submenus.
    public static func makeUIMenu(_ items: [NativeMenuItem], title: String = "") -> UIMenu {
      UIMenu(title: title, children: makeUIElements(items))
    }

    static func makeUIElements(_ items: [NativeMenuItem]) -> [UIMenuElement] {
      guard !items.isEmpty else { return [] }
      guard items.contains(where: { $0.group != nil || $0.separatorBefore }) else {
        return items.map(makeUIElement)
      }
      var sections: [(title: String?, entries: [NativeMenuItem])] = []
      for entry in items {
        let startsNew =
          sections.last.map { last in
            entry.group != last.title || (entry.separatorBefore && !last.entries.isEmpty)
          } ?? true
        if startsNew {
          sections.append((title: entry.group, entries: [entry]))
        } else {
          sections[sections.count - 1].entries.append(entry)
        }
      }
      if sections.count == 1 && sections[0].title == nil {
        return sections[0].entries.map(makeUIElement)
      }
      return sections.map {
        UIMenu(
          title: $0.title ?? "", options: .displayInline, children: $0.entries.map(makeUIElement))
      }
    }

    static func makeUIElement(_ entry: NativeMenuItem) -> UIMenuElement {
      let image = entry.symbol.flatMap { UIImage(systemName: $0) }
      if !entry.children.isEmpty {
        return UIMenu(
          title: entry.title, subtitle: entry.help, image: image,
          children: makeUIElements(entry.children))
      }
      var attributes: UIMenuElement.Attributes = []
      if !entry.isEnabled { attributes.insert(.disabled) }
      if entry.isDestructive { attributes.insert(.destructive) }
      return UIAction(
        title: entry.title, subtitle: entry.help, image: image, attributes: attributes,
        state: entry.isSelected ? .on : .off
      ) { _ in entry.perform() }
    }
  #endif
}

extension NativeView {
  /// Attaches a dynamic context menu evaluated lazily whenever the user opens it.
  public func attachContextMenu(_ builder: @escaping @MainActor () -> [NativeMenuItem]) {
    #if os(macOS)
      menu = DynamicContextMenu(builder: builder)
    #else
      for interaction in interactions where interaction is RetainingContextMenuInteraction {
        removeInteraction(interaction)
      }
      addInteraction(RetainingContextMenuInteraction(builder: builder))
    #endif
  }
}

#if os(macOS)
  private nonisolated final class ClosureMenuItem: NSMenuItem {
    private let performAction: @MainActor () -> Void

    @MainActor init(
      title: String, symbol: String? = nil, identifier: String? = nil, keyEquivalent: String = "",
      perform: @escaping @MainActor () -> Void
    ) {
      performAction = perform
      super.init(title: title, action: #selector(choose), keyEquivalent: keyEquivalent)
      target = self
      image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      if let identifier {
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor @objc private func choose() { performAction() }
  }

  extension NSMenuItem {
    /// Creates a self-targeting `NSMenuItem` that executes a main-actor closure.
    @MainActor public static func action(
      title: String, symbol: String? = nil, identifier: String? = nil, keyEquivalent: String = "",
      perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      ClosureMenuItem(
        title: title, symbol: symbol, identifier: identifier, keyEquivalent: keyEquivalent,
        perform: perform)
    }
  }

  extension NativeMenuItem {
    /// Converts this entry into a configured `NSMenuItem`.
    @MainActor public func makeNSMenuItem() -> NSMenuItem {
      let item: NSMenuItem
      if children.isEmpty {
        item = ClosureMenuItem(
          title: title, symbol: symbol, identifier: identifier, keyEquivalent: keyEquivalent,
          perform: perform)
      } else {
        item = NSMenuItem(title: title, action: nil, keyEquivalent: keyEquivalent)
        item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        if let identifier {
          item.identifier = NSUserInterfaceItemIdentifier(identifier)
          item.setAccessibilityIdentifier(identifier)
        }
        item.submenu = NativeMenu.makeNSMenu(children, title: title)
      }
      item.toolTip = help
      item.setAccessibilityHelp(help)
      item.isEnabled = isEnabled
      item.state = isSelected ? .on : .off
      return item
    }
  }

  @MainActor
  private final class DynamicContextMenu: NSMenu, NSMenuDelegate {
    let builder: @MainActor () -> [NativeMenuItem]

    init(builder: @escaping @MainActor () -> [NativeMenuItem]) {
      self.builder = builder
      super.init(title: "")
      autoenablesItems = false
      delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      NativeMenu.populate(menu, with: builder())
    }
  }

  /// Pull-down menu button whose entries are evaluated lazily each time the menu opens.
  @MainActor
  public final class NativeMenuButton: NSPopUpButton, NSMenuDelegate {
    /// Supplies the current menu entries whenever the menu opens.
    public var items: @MainActor () -> [NativeMenuItem] = { [] }

    /// Creates a pull-down menu button.
    public init() {
      super.init(frame: .zero, pullsDown: true)
      autoenablesItems = false
      addItem(withTitle: "")
      menu?.delegate = self
      lineBreakMode = .byTruncatingMiddle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Configures the button's label, SF Symbol, icon-only chrome, and tooltip.
    public func show(
      _ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil
    ) {
      isBordered = !iconOnly
      imagePosition = iconOnly ? .imageOnly : .imageLeading
      (cell as? NSPopUpButtonCell)?.arrowPosition = iconOnly ? .noArrow : .arrowAtBottom
      item(at: 0)?.title = iconOnly ? "" : label
      item(at: 0)?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      toolTip = help ?? label
    }

    /// Rebuilds the pull-down menu from ``items`` just before presentation.
    public func menuNeedsUpdate(_ menu: NSMenu) {
      while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
      NativeMenu.populate(menu, with: items())
    }

    /// Refreshes the cached pull-down menu items immediately.
    public func refreshMenu() {
      if let menu { menuNeedsUpdate(menu) }
    }
  }
#else
  @MainActor
  private final class NativeContextMenuDelegate: NSObject, UIContextMenuInteractionDelegate {
    let builder: @MainActor () -> [NativeMenuItem]
    init(builder: @escaping @MainActor () -> [NativeMenuItem]) { self.builder = builder }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      let items = builder()
      guard !items.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        NativeMenu.makeUIMenu(items)
      }
    }
  }

  @MainActor
  private final class RetainingContextMenuInteraction: UIContextMenuInteraction {
    let retainedDelegate: NativeContextMenuDelegate
    init(builder: @escaping @MainActor () -> [NativeMenuItem]) {
      let menuDelegate = NativeContextMenuDelegate(builder: builder)
      retainedDelegate = menuDelegate
      super.init(delegate: menuDelegate)
    }
  }

  /// Pull-down menu button whose entries are evaluated lazily each time the menu opens.
  @MainActor
  public final class NativeMenuButton: UIButton {
    /// Supplies the current menu entries whenever the menu opens.
    public var items: @MainActor () -> [NativeMenuItem] = { [] }

    public override init(frame: CGRect) {
      super.init(frame: frame)
      showsMenuAsPrimaryAction = true
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          complete(NativeMenu.makeUIElements(self?.items() ?? []))
        }
      ])
      accessibilityActivateBlock = { [weak self] in
        guard let self, isEnabled, !isHidden else { return false }
        performPrimaryAction()
        return true
      }
      accessibilityCustomActionsBlock = { [weak self] in
        self?.items().filter(\.isEnabled).map { entry in
          UIAccessibilityCustomAction(name: entry.title) { _ in
            entry.perform()
            return true
          }
        } ?? []
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Configures the button's label, SF Symbol, icon-only chrome, and accessibility hint.
    public func show(
      _ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil
    ) {
      var presentation = UIButton.Configuration.plain()
      presentation.title = iconOnly ? nil : label
      presentation.image = UIImage(systemName: symbol)
      presentation.imagePadding = 4
      presentation.titleLineBreakMode = .byTruncatingMiddle
      presentation.contentInsets = .init(top: 2, leading: 2, bottom: 2, trailing: 2)
      configuration = presentation
      accessibilityLabel = label
      accessibilityHint = help
    }

    /// Flat list of `UIAction` entries for programmatic or test inspection.
    public func menuActions() -> [UIAction] {
      items().compactMap { NativeMenu.makeUIElement($0) as? UIAction }
    }

    /// No-op on iOS where menu items are evaluated lazily on open.
    public func refreshMenu() {}
  }
#endif
