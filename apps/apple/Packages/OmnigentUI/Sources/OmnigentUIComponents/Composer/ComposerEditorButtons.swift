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

/// Shift-Command-E without a visible button, for the Mac's pill, which has no Expand button.
struct ComposerExpandShortcut: View {
  @Binding var isExpanded: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ComposerEditorShortcut(command: .expand(expanded: isExpanded)) {
      withAnimation(reduceMotion ? nil : Theme.Motion.animation(.snappy)) { isExpanded.toggle() }
    }
  }
}

/// Dictate and Expand in the composer's action row: symbols with tooltips, accessibility labels
/// and hints, and keyboard shortcuts (Option-Command-V, Shift-Command-E).
struct ComposerEditorButtons: View {
  let dictate: (@MainActor () -> Void)?
  let isEditable: Bool
  /// Expand is for wide layouts; compact widths keep the editor's usual height.
  let showsExpand: Bool
  @Binding var isExpanded: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Touch dictation is listening (the Mac's own shows its own indicator).
  private var isListening: Bool {
    #if os(iOS)
      SpeechDictation.shared.isListening
    #else
      false
    #endif
  }

  var body: some View {
    if let dictate {
      editorButton(.dictate(listening: isListening), action: dictate)
        .disabled(!isEditable)
    }
    if showsExpand {
      editorButton(.expand(expanded: isExpanded)) {
        withAnimation(reduceMotion ? nil : Theme.Motion.animation(.snappy)) { isExpanded.toggle() }
      }
    }
  }

  private func editorButton(
    _ command: ComposerEditorCommand, action: @escaping @MainActor () -> Void
  ) -> some View {
    NativeComposerEditorButton(command: command, action: action)
      #if os(iOS)
        // Keep the hardware shortcut available while the editor owns the first responder.
        .background {
          ComposerEditorShortcut(command: command, action: action)
        }
      #endif
  }
}

private struct ComposerEditorShortcut: View {
  let command: ComposerEditorCommand
  let action: @MainActor () -> Void

  var body: some View {
    #if os(macOS)
      NativeComposerEditorButton(command: command, shortcutOnly: true, action: action)
        .frame(width: 0, height: 0)
    #else
      Button(String(localized: command.title), action: action)
        .keyboardShortcut(command.shortcut)
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    #endif
  }
}
