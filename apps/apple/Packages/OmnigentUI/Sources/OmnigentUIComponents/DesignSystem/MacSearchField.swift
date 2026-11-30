#if os(macOS)
  import AppKit
  import SwiftUI

  /// A native search field that takes the keyboard when its focus token changes.
  struct MacSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let identifier: String
    var focusOnInsertion = false
    var dismiss: (@MainActor () -> Void)?
    /// Takes the keyboard each time this changes.
    let focusToken: Int
    let submit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
      let field = Field()
      field.placeholderString = placeholder
      field.sendsSearchStringImmediately = true
      field.delegate = context.coordinator
      field.setAccessibilityIdentifier(identifier)
      context.coordinator.focusToken = focusOnInsertion ? nil : focusToken
      return field
    }

    func updateNSView(_ field: Field, context: Context) {
      context.coordinator.parent = self
      if field.stringValue != text { field.stringValue = text }
      guard context.coordinator.focusToken != focusToken else { return }
      context.coordinator.focusToken = focusToken
      field.requestFocus()
    }

    final class Field: NSSearchField {
      private var needsKeyboard = false

      func requestFocus() {
        needsKeyboard = true
        focusWhenMounted()
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWhenMounted()
      }

      private func focusWhenMounted() {
        guard needsKeyboard, unsafe window != nil else { return }
        RunLoop.main.perform { [weak self] in
          guard let self, self.needsKeyboard, let window = unsafe self.window else { return }
          self.needsKeyboard = false
          window.makeFirstResponder(self)
        }
      }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
      var parent: MacSearchField
      /// The focus request already met.
      var focusToken: Int?

      init(_ parent: MacSearchField) { self.parent = parent }

      func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        parent.text = field.stringValue
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
          parent.submit()
          return true
        case #selector(NSResponder.cancelOperation(_:)) where parent.dismiss != nil:
          parent.dismiss?()
          return true
        case #selector(NSResponder.cancelOperation(_:)) where !parent.text.isEmpty:
          // Escape clears the query; with none, it goes on to leave Settings.
          (control as? NSSearchField)?.stringValue = ""
          parent.text = ""
          return true
        default:
          return false
        }
      }
    }
  }
#endif
