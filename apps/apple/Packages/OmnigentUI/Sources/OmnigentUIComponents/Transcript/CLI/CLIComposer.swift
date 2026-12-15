public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct TranscriptComposer {
  let draft: ComposerDraft
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let hasTextChanged: @MainActor (Bool) -> Void
  private func composer(in context: NativeViewContext) -> ComposerView {
    var composer = ComposerView(
      draft: draft.binding, state: state, actions: actions, focusRequest: focusRequest)
    composer.isCLI = context.transcriptAppearance.isCLI
    composer.hasTextChanged = hasTextChanged
    return composer
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    composer(in: context).makeView(in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    composer(in: context).update(view, in: context)
  }
}

nonisolated enum ComposerDraftText {
  /// The draft has something to send besides whitespace.
  static func hasText(_ text: String) -> Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

/// The CLI composer: a full-width band with a `›` prompt and a dim placeholder, then a status
/// line (model and effort · directory · branch, task indicators and warnings on the right). Only
/// the presentation differs from ``ComposerView``: it shares the keys (``ComposerKeyboard``), the
/// send rules, command output, completions and pickers (``ComposerSuggestions``,
/// ``View/composerPickerRequests(state:actions:)``). Queued messages, delivery problems, command
/// output, completions, attachments, `@` mentions and the connection row keep their native views.
/// The touch bar's controls (``ComposerControlParts``: Add with photos, files and paste, Mic,
/// Stop and Send) sit at the band's trailing edge: always on touch, in the thumb zone, and on
/// hover or focus on the Mac. Touch never mentions Esc.
public struct CLIComposer {
  private let composer: ComposerView

  /// Binds the CLI editor to a conversation draft, actions and focus requests.
  public init(
    draft: NativeValue<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0
  ) {
    var content = ComposerView(
      draft: draft, state: state, actions: actions, focusRequest: focusRequest)
    content.isCLI = true
    composer = content
  }

  /// Builds a terminal-style composer with the conversation's native text editor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    composer.makeView(in: context)
  }

  /// Refreshes state without remounting the text editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    composer.update(view, in: context)
  }
}
