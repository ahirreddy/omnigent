import OmnigentPlatform

#if os(macOS)
  import AppKit

  extension MacComposerTextEditor {
    final class Input: NSTextView {
      let measurement = ComposerDraftMeasurement()
      private var hintWidth: CGFloat = 0
      var placeholder: NSAttributedString? {
        didSet { hintWidth = ceil(placeholder?.size().width ?? 0) }
      }
      var compactPlaceholder: NSAttributedString?
      weak var owner: Coordinator?
      var focusBinding: MacComposerFocusBinding?

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { focusBinding?.save(self) }
        super.viewWillMove(toWindow: newWindow)
      }

      func prompt(fitting width: CGFloat) -> NSAttributedString? {
        if width < hintWidth, let compactPlaceholder { return compactPlaceholder }
        return placeholder
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let rect = bounds.insetBy(dx: ComposerDraftStyle.horizontalPadding, dy: 0)
        prompt(fitting: rect.width)?.draw(
          with: rect,
          options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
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

      override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), isEditable, owner?.parent.references != nil,
          let types = NSPasteboard.general.types,
          types.contains(.fileURL) || types.contains(.tiff) || types.contains(.png)
        {
          return true
        }
        return super.validateMenuItem(menuItem)
      }

      override func deleteBackward(_ sender: Any?) {
        if isEditable, !hasMarkedText(), owner?.parent.references?.backspace() == true { return }
        super.deleteBackward(sender)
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
