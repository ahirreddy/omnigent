internal import CoreGraphics

#if os(macOS)
  import AppKit
  typealias BrowserDesignInputLayer = BrowserDesignInputView
#else
  import UIKit
  typealias BrowserDesignInputLayer = BrowserDesignTouchView
#endif

/// What the tools' input layer reports, in its points from the top left.
struct BrowserDesignInputHandlers {
  var move: (CGPoint) -> Void = { _ in }
  var press: (CGPoint) -> Void = { _ in }
  var drag: (CGPoint) -> Void = { _ in }
  var release: (CGPoint) -> Void = { _ in }
  var escape: () -> Void = {}
  /// The layer scrolled the page under it.
  var scrolled: () -> Void = {}
  /// Apple Pencil's double tap where the system's setting is to switch to the eraser.
  var undo: () -> Void = {}
  /// Apple Pencil's double tap where the system's setting is to switch to the previous tool.
  var previousTool: () -> Void = {}
}

extension BrowserDesignInputLayer {
  /// Forward wheel or multi-touch scroll only where the current tool allows it.
  func configure(model: BrowserTabModel, aims: Bool, scrolls: Bool, draws: Bool = false) {
    #if os(macOS)
      scrollTarget = scrolls ? model.tab?.platformView : nil
      pageKeyboard = model.tab?.keyboardView
      let next: NSCursor = aims ? .crosshair : .arrow
      if cursor != next {
        cursor = next
        window?.invalidateCursorRects(for: self)
      }
    #else
      self.scrolls = scrolls
      self.draws = draws
      page = model.tab?.platformView
      applyTouchTypes()
    #endif
  }

  func releaseFocus() {
    #if os(macOS)
      handBackKeys()
    #else
      if isFirstResponder { resignFirstResponder() }
    #endif
  }
}
