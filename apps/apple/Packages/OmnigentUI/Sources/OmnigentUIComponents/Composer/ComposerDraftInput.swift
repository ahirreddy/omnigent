import SwiftUI

struct ComposerDraftInput: View {
  @Binding var draft: String
  let source: ComposerTokenSource
  let focus: FocusState<Bool>.Binding
  let pasted: ComposerPasteReferences
  let state: ComposerViewState
  let actions: ComposerActions
  let keyboard: () -> ComposerKeyboard
  #if os(macOS)
    @Environment(\.usesAppKitComposer) private var usesAppKitComposer
  #endif

  @ViewBuilder var body: some View {
    #if os(macOS)
      if usesAppKitComposer {
        MacComposerTextEditor(
          text: $draft, source: source,
          focus: Binding(get: { focus.wrappedValue }, set: { focus.wrappedValue = $0 })
        ) { key, modifiers, atBoundary, undoManager in
          switch key {
          case .return: keyboard().handleReturn(modifiers)
          case .tab: keyboard().handleTab(key, modifiers: modifiers)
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
      } else {
        tintedInput
      }
    #else
      tintedInput
    #endif
  }

  private var tintedInput: some View {
    TintedTextEditor(text: $draft, source: source) {
      keyboard().handleArrow($0.key, modifiers: $0.modifiers, atBoundary: $1, editor: pasted)
    }
    .proseStyle()
    .scrollContentBackground(.hidden)
    .accessibilityIdentifier("composer-input")
    .deletesLastMention(draft: draft, state: state, actions: actions)
    .shiftTabKey(isActive: focus.wrappedValue) { keyboard().cycleApprovalMode() }
    .onKeyPress(.return, phases: .down) { press in keyboard().handleReturn(press.modifiers) }
    .onKeyPress(keys: ComposerKeyboard.tabKeys, phases: .down) { press in
      keyboard().handleTab(press.key, modifiers: press.modifiers)
    }
    .onKeyPress(.escape, phases: .down) { _ in keyboard().handleEscape() }
  }
}
