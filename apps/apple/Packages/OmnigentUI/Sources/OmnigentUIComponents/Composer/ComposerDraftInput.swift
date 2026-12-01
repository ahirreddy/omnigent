import SwiftUI

struct ComposerDraftInput: View {
  @Binding var draft: String
  let source: ComposerTokenSource
  let focus: ComposerEditorFocus.Bindings
  let pasted: ComposerPasteReferences
  let state: ComposerViewState
  let actions: ComposerActions
  let keyboard: () -> ComposerKeyboard
  let placeholder: String
  let minLines: Int
  let maxLines: Int
  let style: ComposerDraftStyle
  var expansion: Binding<Bool>?
  #if os(macOS)
    @Environment(\.usesAppKitComposer) private var usesAppKitComposer
  #elseif os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #endif

  @ViewBuilder var body: some View {
    #if os(macOS)
      if usesAppKitComposer {
        MacComposerTextEditor(
          text: $draft, source: source, style: style, placeholder: placeholder,
          minLines: minLines, maxLines: maxLines,
          focus: focus.binding, expansion: expansion,
          paste: { pasted.host?.handlePaste(from: $0) == true },
          shortcut: shortcut
        )
        .frame(maxWidth: .infinity)
      } else {
        growingInput.focused(focus.framework)
      }
    #elseif os(iOS)
      TouchComposerTextEditor(
        text: $draft, source: source, style: style, placeholder: placeholder,
        minLines: minLines, maxLines: maxLines,
        focus: focus.binding,
        shortcut: shortcut
      )
      .frame(maxWidth: .infinity)
      .focused(focus.framework)
      .animation(
        reduceMotion ? nil : Theme.Motion.feedback,
        value: reduceMotion || style.cli != nil ? 0 : Theme.lineCount(draft, upTo: maxLines))
    #else
      growingInput.focused(focus.framework)
    #endif
  }

  private func shortcut(
    _ key: KeyEquivalent, _ modifiers: EventModifiers,
    _ atBoundary: Bool, _ undoManager: UndoManager?
  ) -> KeyPress.Result {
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

  private var growingInput: some View {
    GrowingTextEditor(
      text: draft, style: style, placeholder: placeholder, minLines: minLines, maxLines: maxLines
    ) {
      styledInput
        .accessibilityIdentifier("composer-input")
        .deletesLastMention(draft: draft, state: state, actions: actions)
        .shiftTabKey(isActive: focus.binding.wrappedValue) { keyboard().cycleApprovalMode() }
        .onKeyPress(.return, phases: .down) { keyboard().handleReturn($0.modifiers) }
        .onKeyPress(keys: ComposerKeyboard.tabKeys, phases: .down) {
          keyboard().handleTab($0.key, modifiers: $0.modifiers)
        }
        .onKeyPress(.escape, phases: .down) { _ in keyboard().handleEscape() }
    }
  }

  @ViewBuilder private var styledInput: some View {
    let color = style.cli?.text.color ?? TintedTextEditor.systemText
    let editor = TintedTextEditor(text: $draft, source: source, textColor: color) {
      keyboard().handleArrow($0.key, modifiers: $0.modifiers, atBoundary: $1, editor: pasted)
    }
    .font(style.font)
    .lineSpacing(style.leading)
    .scrollContentBackground(.hidden)
    if style.cli != nil {
      editor.foregroundStyle(color).textEditorStyle(.plain)
    } else {
      editor
    }
  }
}
