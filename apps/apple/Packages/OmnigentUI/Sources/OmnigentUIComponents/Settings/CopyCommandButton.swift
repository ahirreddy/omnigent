import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A command to run on the host. The copy action keeps the command visible.
struct CopyCommandButton: SettingsContent {
  let command: String

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let button = contentCopy(command, label: command, showsLabel: true, in: context)
    button.identify("harness-setup-command")
    button.explain("Copy command")
    let font = Theme.codeFont
    #if os(macOS)
      button.isBordered = true
      button.bezelStyle = .rounded
      button.font = font
    #else
      button.configuration?.titleTextAttributesTransformer = .init { attributes in
        var transformed = attributes
        transformed.font = font
        return transformed
      }
    #endif
    let copy = button.invoke
    button.invoke = { [weak button] in
      copy()
      button?.explain("Copied")
      #if os(macOS)
        button?.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      #else
        button?.configuration?.image = UIImage(systemName: "checkmark")
      #endif
    }
    return button
  }
}
