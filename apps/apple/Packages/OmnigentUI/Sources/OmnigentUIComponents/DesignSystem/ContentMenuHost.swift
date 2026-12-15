public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Menus use the same commands as the toolbar and accessibility actions.
class ContentMenuHost: NativeSlot {
  let entries: @MainActor (NativeView) -> [TabMenuEntry]

  init(_ view: NativeView?, entries: @escaping @MainActor (NativeView) -> [TabMenuEntry]) {
    self.entries = entries
    super.init(frame: .zero)
    content = view
    #if os(iOS)
      addInteraction(UIContextMenuInteraction(delegate: self))
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return MobileTabMenu.accessible(self.entries(self)).map { item in
          UIAccessibilityCustomAction(name: item.title) { _ in
            item.run()
            return true
          }
        }
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func menu(for event: NSEvent) -> NSMenu? {
      let commands = entries(self)
      guard !commands.isEmpty else { return nil }
      let menu = NSMenu()
      MacTabMenu.append(commands, to: menu)
      return menu
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
      entries(self).compactMap { entry in
        guard case .action(let item) = entry, item.enabled else { return nil }
        return NSAccessibilityCustomAction(name: item.title) {
          MainActor.assumeIsolated { item.run() }
          return true
        }
      }
    }
  #endif
}

#if os(iOS)
  extension ContentMenuHost: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      let items = entries(self)
      guard !items.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        MobileTabMenu.menu(items)
      }
    }
  }
#endif

extension NativeView {
  /// Opens the system share interface for the supplied text.
  public func shareContent(_ text: String) {
    #if os(macOS)
      NSSharingServicePicker(items: [text]).show(relativeTo: bounds, of: self, preferredEdge: .minY)
    #else
      presentFromFront(UIActivityViewController(activityItems: [text], applicationActivities: nil))
    #endif
  }

  /// Provides the view's spoken accessibility label.
  public func describeContent(_ label: String) {
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
  }

  /// Sets the view's opacity as a fraction of full visibility.
  public func fade(_ fraction: CGFloat) {
    #if os(macOS)
      alphaValue = fraction
    #else
      alpha = fraction
    #endif
  }
}
