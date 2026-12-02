#if os(macOS)
  import AppKit
  import SwiftUI

  @MainActor final class MacSidebarProjectIcons {
    let folder = NSImageView()
    private(set) var emoji: NSTextField?
    private(set) var muted: NSImageView?

    init() {
      folder.setAccessibilityElement(false)
      folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    }

    func show(
      _ project: SessionProject, font: NSFont, environment: EnvironmentValues, in parent: NSView
    ) {
      folder.isHidden = project.icon != nil
      folder.contentTintColor = NSColor(ThemeColor.controlTint.resolve(in: environment))
      if let icon = project.icon {
        let label = emoji ?? NSTextField(labelWithString: "")
        if emoji == nil {
          emoji = label
          label.alignment = .center
          label.setAccessibilityElement(false)
          parent.addSubview(label)
        }
        if label.font != font { label.font = font }
        if label.stringValue != icon { label.stringValue = icon }
      }
      emoji?.isHidden = project.icon == nil
      if project.isMuted, muted == nil {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "bell.slash", accessibilityDescription: nil)
        image.contentTintColor = .secondaryLabelColor
        image.setAccessibilityElement(false)
        parent.addSubview(image)
        muted = image
      }
      muted?.isHidden = !project.isMuted
    }
  }
#endif
