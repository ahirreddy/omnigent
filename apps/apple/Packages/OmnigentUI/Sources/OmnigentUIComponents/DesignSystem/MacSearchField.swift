#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A native search field that takes the keyboard when its focus token changes.
  struct MacSearchField: NativeControlConfiguration {
    @NativeValue var text: String
    let placeholder: String
    let identifier: String
    var focusOnInsertion = false
    var dismiss: (@MainActor () -> Void)?
    /// Takes the keyboard each time this changes.
    let focusToken: Int
    let submit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    typealias Control = Field
    func makeControl(context: Context) -> Field {
      makeField(coordinator: context.coordinator)
    }

    func makeField(coordinator: Coordinator) -> Field {
      let field = Field()
      field.placeholderString = placeholder
      field.sendsSearchStringImmediately = true
      field.delegate = coordinator
      field.setAccessibilityIdentifier(identifier)
      coordinator.focusToken = focusOnInsertion ? nil : focusToken
      return field
    }

    func refresh(_ field: Field, context: Context) {
      update(field, coordinator: context.coordinator)
    }

    func update(_ field: Field, coordinator: Coordinator) {
      coordinator.parent = self
      if field.placeholderString != placeholder { field.placeholderString = placeholder }
      if field.stringValue != text { field.stringValue = text }
      guard coordinator.focusToken != focusToken else { return }
      coordinator.focusToken = focusToken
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
          MainActor.assumeIsolated {
            guard let self, self.needsKeyboard, let window = unsafe self.window else { return }
            self.needsKeyboard = false
            window.makeFirstResponder(self)
          }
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
