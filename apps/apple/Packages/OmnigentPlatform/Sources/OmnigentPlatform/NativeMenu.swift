#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Cross-platform menu entry built dynamically when a menu opens.
public struct NativeMenuItem {
  /// Visible menu title.
  public var title: String
  /// Optional SF Symbol name.
  public var symbol: String?
  /// Optional accessibility or UI identifier.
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
  /// Inserts a separator immediately before this item.
  public var separatorBefore: Bool
  /// Nested submenu items.
  public var children: [Self]
  /// Optional keyboard shortcut character on macOS.
  public var keyEquivalent: String
  /// Action executed on the main actor when selected.
  public var perform: @MainActor () -> Void
  /// Creates a menu entry.
  public init(
    title: String, symbol: String? = nil, identifier: String? = nil, isEnabled: Bool = true,
    isSelected: Bool = false, isDestructive: Bool = false, help: String? = nil,
    group: String? = nil, separatorBefore: Bool = false, children: [Self] = [],
    keyEquivalent: String = "", perform: @escaping @MainActor () -> Void = {}
  ) {
    (self.title, self.symbol, self.identifier, self.isEnabled, self.isSelected, self.isDestructive) = (title, symbol, identifier, isEnabled, isSelected, isDestructive)
    (self.help, self.group, self.separatorBefore, self.children, self.keyEquivalent, self.perform) = (help, group, separatorBefore, children, keyEquivalent, perform)
  }
}
/// Converts ``NativeMenuItem`` trees into `NSMenu` or `UIMenu`.
@MainActor
public enum NativeMenu {
  #if os(macOS)
    /// Builds an `NSMenu` honoring groups, separators, key equivalents, and submenus.
    public static func makeNSMenu(_ items: [NativeMenuItem], title: String = "") -> NSMenu {
      let menu = NSMenu(title: title)
      menu.autoenablesItems = false
      populate(menu, with: items)
      return menu
    }
    static func populate(_ menu: NSMenu, with items: [NativeMenuItem]) {
      var currentGroup: String?
      for entry in items {
        if currentGroup != entry.group, let group = entry.group { menu.addItem(.sectionHeader(title: group)) }
        else if entry.separatorBefore && !menu.items.isEmpty { menu.addItem(.separator()) }
        currentGroup = entry.group
        menu.addItem(entry.makeNSMenuItem())
      }
    }
  #else
    /// Builds a `UIMenu` honoring groups, separators, and nested submenus.
    public static func makeUIMenu(_ items: [NativeMenuItem], title: String = "") -> UIMenu { UIMenu(title: title, children: makeUIElements(items)) }
    static func makeUIElements(_ items: [NativeMenuItem]) -> [UIMenuElement] {
      guard !items.isEmpty else { return [] }
      guard items.contains(where: { $0.group != nil || $0.separatorBefore }) else { return items.map(makeUIElement) }
      var sections: [(title: String?, entries: [NativeMenuItem])] = []
      for entry in items {
        if sections.last.map({ entry.group != $0.title || (entry.separatorBefore && !$0.entries.isEmpty) }) ?? true {
          sections.append((entry.group, [entry]))
        } else { sections[sections.count - 1].entries.append(entry) }
      }
      if sections.count == 1 && sections[0].title == nil { return sections[0].entries.map(makeUIElement) }
      return sections.map { UIMenu(title: $0.title ?? "", options: .displayInline, children: $0.entries.map(makeUIElement)) }
    }
    static func makeUIElement(_ entry: NativeMenuItem) -> UIMenuElement {
      let image = NativeImage.plainSymbol(entry.symbol)
      if !entry.children.isEmpty {
        return UIMenu(title: entry.title, subtitle: entry.help, image: image, children: makeUIElements(entry.children))
      }
      var attributes: UIMenuElement.Attributes = []
      if !entry.isEnabled { attributes.insert(.disabled) }
      if entry.isDestructive { attributes.insert(.destructive) }
      return UIAction(title: entry.title, subtitle: entry.help, image: image, attributes: attributes, state: entry.isSelected ? .on : .off) { _ in entry.perform() }
    }
  #endif
}
extension NativeView {
  /// Attaches a dynamic context menu evaluated lazily when opened.
  public func attachContextMenu(_ builder: @escaping @MainActor () -> [NativeMenuItem]) {
    #if os(macOS)
      menu = DynamicContextMenu(builder: builder)
    #else
      for interaction in interactions where interaction is RetainingContextMenuInteraction { removeInteraction(interaction) }
      addInteraction(RetainingContextMenuInteraction(builder: builder))
    #endif
  }
}
#if os(macOS)
  /// An `NSMenu` whose items are rebuilt immediately for shortcuts and whenever AppKit validates or opens it.
  public nonisolated final class NativeDynamicMenu: NSMenu, NSMenuDelegate {
    @MainActor private let populate: (NSMenu) -> Void
    /// Builds the menu immediately for shortcuts and again when AppKit asks to validate it.
    @MainActor public init(_ title: String, populate: @escaping (NSMenu) -> Void) {
      self.populate = populate
      super.init(title: title)
      delegate = self
      menuNeedsUpdate(self)
    }
    @available(*, unavailable) public required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    /// Rebuilds the menu items from current state.
    @MainActor public func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      populate(menu)
    }
  }
  /// Self-targeting `NSMenuItem` running an optional main-actor closure and validating its availability.
  public nonisolated final class NativeMenuActionItem: NSMenuItem, NSMenuItemValidation {
    @MainActor private var perform: (() -> Void)?
    /// Creates an action item that disables itself when `perform` is `nil`.
    @MainActor public init(
      _ title: String, keyEquivalent: String = "", modifiers: NSEvent.ModifierFlags = .command,
      symbol: String? = nil, identifier: String? = nil, perform: (() -> Void)?
    ) {
      self.perform = perform
      super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
      (target, isEnabled) = (self, perform != nil)
      keyEquivalentModifierMask = keyEquivalent.isEmpty ? [] : modifiers
      configurePresentation(symbol: symbol, identifier: identifier)
    }
    @available(*, unavailable) public required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    /// Enables the item only while an action handler is attached.
    @MainActor public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { perform != nil }
    @MainActor @objc private func invoke() { perform?() }
  }
  extension NSMenuItem {
    @MainActor func configurePresentation(symbol: String?, identifier: String?) {
      image = NativeImage.plainSymbol(symbol)
      if let identifier {
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
      }
    }
    /// Creates a self-targeting `NSMenuItem` running `perform` on the main actor.
    @MainActor public static func action(
      title: String, symbol: String? = nil, identifier: String? = nil, keyEquivalent: String = "",
      perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      NativeMenuActionItem(title, keyEquivalent: keyEquivalent, symbol: symbol, identifier: identifier, perform: perform)
    }
  }
  extension NativeMenuItem {
    /// Converts this entry into a configured `NSMenuItem`.
    @MainActor public func makeNSMenuItem() -> NSMenuItem {
      let item: NSMenuItem
      if children.isEmpty {
        item = NativeMenuActionItem(title, keyEquivalent: keyEquivalent, symbol: symbol, identifier: identifier, perform: perform)
      } else {
        item = NSMenuItem(title: title, action: nil, keyEquivalent: keyEquivalent)
        item.configurePresentation(symbol: symbol, identifier: identifier)
        item.submenu = NativeMenu.makeNSMenu(children, title: title)
      }
      (item.toolTip, item.isEnabled, item.state) = (help, isEnabled, isSelected ? .on : .off)
      item.setAccessibilityHelp(help)
      return item
    }
  }
  @MainActor
  private final class DynamicContextMenu: NSMenu, NSMenuDelegate {
    let builder: @MainActor () -> [NativeMenuItem]
    init(builder: @escaping @MainActor () -> [NativeMenuItem]) {
      self.builder = builder
      super.init(title: "")
      (autoenablesItems, delegate) = (false, self)
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      NativeMenu.populate(menu, with: builder())
    }
  }
  /// Pull-down menu button whose items are evaluated lazily on open.
  @MainActor
  public final class NativeMenuButton: NSPopUpButton, NSMenuDelegate {
    private struct Presentation: Equatable {
      let label, symbol: String
      let iconOnly: Bool
      let help: String?
    }
    private var presentation: Presentation?
    /// Supplies menu items whenever the menu opens.
    public var items: @MainActor () -> [NativeMenuItem] = { [] }
    /// Creates a pull-down menu button.
    public init() {
      super.init(frame: .zero, pullsDown: true)
      (autoenablesItems, lineBreakMode) = (false, .byTruncatingMiddle)
      addItem(withTitle: "")
      menu?.delegate = self
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    /// Configures label, SF Symbol, icon-only chrome, and tooltip.
    public func show(_ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil) {
      let next = Presentation(label: label, symbol: symbol, iconOnly: iconOnly, help: help)
      guard next != presentation else { return }
      presentation = next
      (isBordered, imagePosition, toolTip) = (!iconOnly, iconOnly ? .imageOnly : .imageLeading, help ?? label)
      (cell as? NSPopUpButtonCell)?.arrowPosition = iconOnly ? .noArrow : .arrowAtBottom
      if let first = item(at: 0) { (first.title, first.image) = (iconOnly ? "" : label, NativeImage.plainSymbol(symbol)) }
      synchronizeTitleAndSelectedItem()
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
    }
    /// Rebuilds the pull-down menu from ``items`` before presentation.
    public func menuNeedsUpdate(_ menu: NSMenu) {
      while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
      NativeMenu.populate(menu, with: items())
    }
  }
#else
  @MainActor
  private final class NativeContextMenuDelegate: NSObject, UIContextMenuInteractionDelegate {
    let builder: @MainActor () -> [NativeMenuItem]
    init(builder: @escaping @MainActor () -> [NativeMenuItem]) { self.builder = builder }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
      let items = builder()
      return items.isEmpty ? nil : UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in NativeMenu.makeUIMenu(items) }
    }
  }
  @MainActor
  private final class RetainingContextMenuInteraction: UIContextMenuInteraction {
    let menuHandler: NativeContextMenuDelegate
    init(builder: @escaping @MainActor () -> [NativeMenuItem]) {
      let handler = NativeContextMenuDelegate(builder: builder)
      menuHandler = handler
      super.init(delegate: handler)
    }
  }
  /// Pull-down menu button whose items are evaluated lazily on open.
  @MainActor
  public final class NativeMenuButton: UIButton {
    /// Supplies menu items whenever the menu opens.
    public var items: @MainActor () -> [NativeMenuItem] = { [] }
    public override init(frame: CGRect) {
      super.init(frame: frame)
      showsMenuAsPrimaryAction = true
      menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] complete in complete(NativeMenu.makeUIElements(self?.items() ?? [])) }])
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
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    /// Configures label, SF Symbol, icon-only chrome, and accessibility hint.
    public func show(_ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil) {
      var presentation = UIButton.Configuration.plain()
      (presentation.title, presentation.image, presentation.imagePadding, presentation.titleLineBreakMode, presentation.contentInsets) = (
        iconOnly ? nil : label, NativeImage.plainSymbol(symbol), 4, .byTruncatingMiddle, .init(top: 2, leading: 2, bottom: 2, trailing: 2))
      (configuration, accessibilityLabel, accessibilityHint) = (presentation, label, help)
    }
  }
#endif
