import OmnigentPlatform

#if os(macOS)
  import AppKit

  struct SidebarSearchBox: NativeControlConfiguration {
    typealias Control = NSSearchField

    @NativeValue var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeControl(context: Context) -> NSSearchField {
      let field = NSSearchField()
      field.placeholderString = String(
        localized: "Search sessions", locale: context.environment.locale)
      field.controlSize = .large
      field.delegate = context.coordinator
      return field
    }

    func refresh(_ field: NSSearchField, context: Context) {
      context.coordinator.text = $text
      if field.stringValue != text { field.stringValue = text }
    }

    func measure(_ proposal: ControlSizeLimit, control field: NSSearchField, context: Context)
      -> CGSize?
    {
      let size = field.intrinsicContentSize
      return CGSize(width: proposal.width ?? max(0, size.width), height: size.height)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
      var text: NativeValue<String>

      init(text: NativeValue<String>) {
        self.text = text
      }

      func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        text.wrappedValue = field.stringValue
      }

      /// The field's clear button, which empties it without a text change.
      func searchFieldDidEndSearching(_ sender: NSSearchField) {
        text.wrappedValue = ""
      }
    }
  }

#endif
