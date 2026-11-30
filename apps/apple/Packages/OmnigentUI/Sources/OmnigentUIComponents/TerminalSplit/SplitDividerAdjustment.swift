import SwiftUI

/// Only the focused grip handles arrow keys. Other panes keep their own key handling.
struct SplitDividerAdjustment: ViewModifier {
  let axis: TerminalSplitAxis
  let adjust: (AccessibilityAdjustmentDirection) -> Void

  #if os(macOS)
    @FocusState private var focused: Bool
  #endif

  func body(content: Content) -> some View {
    content
      #if os(macOS)
        .focusable(interactions: .edit)
        .focused($focused)
        .simultaneousGesture(TapGesture().onEnded { focused = true })
        .onKeyPress(
          keys: axis == .columns ? [.leftArrow, .rightArrow] : [.upArrow, .downArrow],
          phases: [.down, .repeat]
        ) { press in
          guard focused, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift])
          else { return .ignored }
          adjust(press.key == .leftArrow || press.key == .upArrow ? .decrement : .increment)
          return .handled
        }
      #endif
      .accessibilityAdjustableAction(adjust)
  }
}
