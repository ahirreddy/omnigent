#if os(macOS)
  import AppKit
  import SwiftUI

  extension MacComposerTextEditor {
    final class Input: NSTextView {
      let measurement = ComposerDraftMeasurement()
      var placeholder: NSAttributedString?
      weak var owner: Coordinator?
      var focusBinding: MacComposerFocusBinding?

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { focusBinding?.save(self) }
        super.viewWillMove(toWindow: newWindow)
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let placeholder else { return }
        let rect = bounds.insetBy(dx: ComposerDraftStyle.horizontalPadding, dy: 0)
        placeholder.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }

      override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        owner?.setFocus(true)
        return true
      }

      override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        owner?.setFocus(false)
        return true
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        owner?.scheduleFocus()
      }

      override func accessibilityCustomActions() -> [NSAccessibilityCustomAction] {
        guard let expansion = owner?.parent.expansion else {
          return super.accessibilityCustomActions() ?? []
        }
        let title = expansion.wrappedValue ? "Collapse Editor" : "Expand Editor"
        let action = NSAccessibilityCustomAction(name: title) { [weak self] in
          MainActor.assumeIsolated {
            guard let current = self?.owner?.parent.expansion else { return false }
            current.wrappedValue.toggle()
            return true
          }
        }
        return (super.accessibilityCustomActions() ?? []) + [action]
      }

      override func paste(_ sender: Any?) {
        if isEditable, owner?.parent.paste(.general) == true { return }
        super.paste(sender)
      }

      override func keyDown(with event: NSEvent) {
        if owner?.handle(event) != true { super.keyDown(with: event) }
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if unsafe window?.firstResponder === self, event.modifierFlags.contains(.command),
          owner?.handle(event) == true
        {
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      override func unmarkText() {
        super.unmarkText()
        owner?.edited()
      }
    }
  }
#endif
