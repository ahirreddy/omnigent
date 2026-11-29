import SwiftUI

#if os(macOS)
  import AppKit

  enum FileCitationMenu {
    static func menu(_ copy: @escaping @MainActor () -> Void) -> NSMenu {
      let target = TranscriptMenuAction(copy)
      let item = NSMenuItem(
        title: "Copy Path", action: #selector(TranscriptMenuAction.performAction(_:)),
        keyEquivalent: "")
      item.target = target
      item.representedObject = target
      item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
      let menu = NSMenu()
      menu.addItem(item)
      return menu
    }
  }
#else
  import UIKit

  enum FileCitationMenu {
    static func action(_ copy: @escaping @MainActor () -> Void) -> UIAction {
      UIAction(title: "Copy Path", image: UIImage(systemName: "doc.on.doc")) { _ in copy() }
    }
  }
#endif
