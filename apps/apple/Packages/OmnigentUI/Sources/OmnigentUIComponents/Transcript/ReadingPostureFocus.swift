#if os(macOS)
  import AppKit
#endif

#if os(macOS)
  enum OwedFocus {
    /// Whether nothing is being typed into: a text field's editor is not the first responder.
    static func isFree(firstResponder: NSResponder?) -> Bool {
      !(firstResponder is NSText)
    }
  }
#endif

/// The key press that brought a composer on screen, and whether the keyboard stays where it was.
enum ComposerShowingKey {
  /// A plain key (an arrow moving through the sidebar) keeps the keyboard in its list. A Command
  /// shortcut (New Session, the next session) asked for the page, so its composer takes it.
  static func keepsFocusElsewhere(isKeyDown: Bool, hasCommand: Bool) -> Bool {
    isKeyDown && !hasCommand
  }
}
