import Accessibility
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerShellHintRow {
  let hint: ComposerShellHint

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(insets: .init(horizontal: Theme.Spacing.medium, vertical: 0))
    line.append(
      contentCaption(hint.text, symbol: "terminal", in: context, color: context.controlAccent))
    line.attachmentDidChange = { attached in
      if attached { AccessibilityNotification.Announcement(hint.text).post() }
    }
    return line.named("composer-shell-mode-indicator")
  }
}
