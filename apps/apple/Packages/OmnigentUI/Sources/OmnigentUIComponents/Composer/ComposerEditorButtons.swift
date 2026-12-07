import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// The Mac's own dictation (Edit › Start Dictation), which Mic starts.
enum SystemDictation {
  /// Starts dictation into the focused text view.
  /// - Returns: Whether a responder took the request.
  @MainActor static func start() -> Bool {
    #if os(macOS)
      NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
    #else
      false
    #endif
  }
}

/// The secondary controls adjacent to Send. A shortcut-only Expand is available in the Mac pill.
struct ComposerEditorActions {
  var dictate: NativeComposerEditorButton?
  var dictateEnabled = true
  var expand: NativeComposerEditorButton?
  enum SendChord {
    case enter, commandEnter

    var title: String { self == .enter ? "↵" : "⌘↵" }
    var help: String { self == .enter ? "Return sends" : "Command-Return sends" }
  }

  var sendChord: SendChord?
  var beforeSend = false
  var spacing = Theme.Spacing.extraSmall
}

#if os(iOS)
  struct ComposerEditorShortcut: View {
    let command: ComposerEditorCommand
    let action: @MainActor () -> Void

    var body: some View {
      Button(String(localized: command.title), action: action)
        .keyboardShortcut(command.shortcut)
    }
  }
#endif
