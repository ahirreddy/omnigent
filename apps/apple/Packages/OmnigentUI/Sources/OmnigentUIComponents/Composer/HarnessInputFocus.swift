import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The inline group and reusable table have different view hierarchies at the fourth receipt.
@MainActor
struct HarnessInputFocus {
  let previewID: String
  #if os(macOS)
    private let range: NSRange?

    init?(in panel: HarnessInputStatusView) {
      guard let window = unsafe panel.window else { return nil }
      if let button = window.firstResponder as? NSButton,
        let row = unsafe button.superview as? HarnessInputRowView, row.isDescendant(of: panel)
      {
        previewID = row.preview.accessibilityIdentifier()
        range = nil
      } else if let editor = window.firstResponder as? NSTextView,
        let field = editor.delegate as? NSTextField,
        let row = unsafe field.superview as? HarnessInputRowView,
        field === row.preview, row.isDescendant(of: panel)
      {
        previewID = field.accessibilityIdentifier()
        range = editor.selectedRange()
      } else {
        return nil
      }
    }

    func restore(to row: HarnessInputRowView) {
      if let range {
        guard unsafe row.window?.makeFirstResponder(row.preview) == true,
          let editor = row.preview.currentEditor() as? NSTextView
        else { return }
        let length = editor.string.utf16.count
        let location = min(range.location, length)
        editor.setSelectedRange(
          NSRange(location: location, length: min(range.length, length - location)))
      } else if !row.button.isHidden, row.button.isEnabled {
        unsafe row.window?.makeFirstResponder(row.button)
      }
    }
  #else
    private enum Part { case title, preview, button }
    private let part: Part
    private let voiceOver: Bool

    init?(in panel: HarnessInputStatusView) {
      let spoken =
        unsafe UIAccessibility.isVoiceOverRunning
        ? UIAccessibility.focusedElement(using: .notificationVoiceOver) as? UIView : nil
      guard let focused = spoken ?? (UIFocusSystem.focusSystem(for: panel)?.focusedItem as? UIView),
        let row = focused.superview as? HarnessInputRowView, row.isDescendant(of: panel),
        let id = row.preview.accessibilityIdentifier
      else { return nil }
      previewID = id
      voiceOver = spoken != nil
      if focused === row.button {
        part = .button
      } else if focused === row.preview {
        part = .preview
      } else {
        part = .title
      }
    }

    func restore(to row: HarnessInputRowView) {
      let target: UIView
      switch part {
      case .title: target = row.title
      case .preview: target = row.preview
      case .button: target = row.button.isHidden || !row.button.isEnabled ? row.preview : row.button
      }
      if voiceOver {
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: target)
      } else if let system = UIFocusSystem.focusSystem(for: target) {
        system.requestFocusUpdate(to: target)
        system.updateFocusIfNeeded()
      }
    }
  #endif
}
