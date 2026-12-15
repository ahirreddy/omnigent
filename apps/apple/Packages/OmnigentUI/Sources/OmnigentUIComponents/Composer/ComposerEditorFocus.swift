import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

/// Focus belongs to the mounted editor. Kept tabs can hide without leaving their window.
final class ComposerEditorFocus {
  let binding = NativeValue.local(false)
  private var request: Int?
  private var isShowing = false
  private var owesFocus = false
  private var canEdit = false
  #if os(macOS)
    private var scheduled: Task<Void, Never>?
  #endif

  func update(
    attached: Bool, editable: Bool, focusRequest: Int, in context: NativeViewContext
  ) {
    canEdit = editable
    let explicit = request != nil && request != focusRequest
    request = focusRequest
    // A menu command can target a visible secondary pane. Only automatic focus needs the active pane.
    let visible = attached && !context.isTabContentHidden
    let showing = visible && context.isActiveTabPane
    let appeared = !isShowing && showing
    isShowing = showing
    guard showing || (visible && explicit) else {
      #if os(macOS)
        scheduled?.cancel()
        scheduled = nil
      #endif
      owesFocus = false
      if binding.value { binding.value = false }
      return
    }
    if explicit {
      #if os(macOS)
        scheduled?.cancel()
      #endif
      owesFocus = !editable
      binding.value = editable
    } else if editable && owesFocus {
      owesFocus = false
      if keyboardIsFree { binding.value = true }
    } else if !editable && binding.value {
      binding.value = false
    }
    #if os(macOS)
      guard appeared, !explicit else { return }
      scheduleInitialFocus()
    #else
      if appeared && !explicit && binding.value { binding.value = false }
    #endif
  }

  #if os(macOS)
    private func scheduleInitialFocus() {
      let event = NSApp.currentEvent
      guard
        !ComposerShowingKey.keepsFocusElsewhere(
          isKeyDown: event?.type == .keyDown,
          hasCommand: event?.modifierFlags.contains(.command) ?? false)
      else { return }
      scheduled = Task { [weak self] in
        try? await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        guard !Task.isCancelled, let self, self.isShowing, !self.binding.value, self.keyboardIsFree
        else { return }
        if self.canEdit {
          self.binding.value = true
        } else {
          self.owesFocus = true
        }
      }
    }
  #endif

  private var keyboardIsFree: Bool {
    #if os(macOS)
      OwedFocus.isFree(firstResponder: NSApp.keyWindow?.firstResponder)
    #else
      true
    #endif
  }
}
