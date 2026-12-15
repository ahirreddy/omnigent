import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerDraftInput {
  @NativeValue var draft: String
  let source: ComposerTokenSource
  let focus: NativeValue<Bool>
  let pasted: ComposerPasteReferences
  let state: ComposerViewState
  let actions: ComposerActions
  let keyboard: () -> ComposerKeyboard
  let prompts: (full: String, compact: String?)
  let minLines: Int
  let maxLines: Int
  let style: ComposerDraftStyle
  var expansion: NativeValue<Bool>?
  var pasteProviders: @MainActor ([NSItemProvider]) -> Void

  #if os(macOS)
    typealias Editor = MacComposerTextEditor
  #else
    typealias Editor = TouchComposerTextEditor
  #endif

  func editor() -> Editor {
    #if os(macOS)
      pasted.pasteOwner = actions.extras.pasteTarget?.owner
      pasted.retainFiles(state.attachments.map(\.id))
      return MacComposerTextEditor(
        text: $draft, source: source, style: style, placeholder: prompts.full,
        compactPlaceholder: prompts.compact,
        minLines: minLines, maxLines: maxLines, focus: focus, expansion: expansion,
        paste: paste, shortcut: shortcut, references: pasted)
    #else
      return TouchComposerTextEditor(
        text: $draft, source: source, style: style, placeholder: prompts.full,
        minLines: minLines, maxLines: maxLines, focus: focus, shortcut: shortcut)
    #endif
  }

  private func shortcut(
    _ key: ShortcutKey, _ modifiers: ShortcutModifiers,
    _ atBoundary: Bool, _ undoManager: UndoManager?
  ) -> ShortcutResult {
    switch key {
    case .return: keyboard().handleReturn(modifiers)
    case .tab: keyboard().handleTab(modifiers)
    case .upArrow, .downArrow:
      keyboard().handleArrow(
        key, modifiers: modifiers, atBoundary: atBoundary, editor: pasted)
    case .escape: keyboard().handleEscape()
    case .delete:
      actions.deleteLastMention(
        draft: draft, state: state, modifiers: modifiers, undoManager: undoManager)
    default: .ignored
    }
  }
}
