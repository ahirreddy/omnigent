#if os(macOS)
  import AppKit
  import SwiftUI

  /// The field editor receives Tab before SwiftUI processes key presses.
  struct MarkdownTableCellField: NSViewRepresentable {
    @Binding var text: String
    let finish: () -> Void
    let navigate: (_ backwards: Bool) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
      let field = NSTextField()
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.delegate = context.coordinator
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      Task { @MainActor [weak field] in
        guard let field, let window = unsafe field.window else { return }
        window.makeFirstResponder(field)
      }
      return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
      context.coordinator.parent = self
      if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
      var parent: MarkdownTableCellField
      init(_ parent: MarkdownTableCellField) { self.parent = parent }

      func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField { parent.text = field.stringValue }
      }

      func controlTextDidEndEditing(_ notification: Notification) {
        let finish = parent.finish
        Task { @MainActor in finish() }
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        switch selector {
        case #selector(NSResponder.insertTab(_:)): return parent.navigate(false)
        case #selector(NSResponder.insertBacktab(_:)): return parent.navigate(true)
        case #selector(NSResponder.insertNewline(_:)):
          parent.finish()
          return true
        default: return false
        }
      }
    }
  }
#endif
