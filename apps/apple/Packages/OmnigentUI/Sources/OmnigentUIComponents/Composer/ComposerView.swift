public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A native message editor and its surrounding conversation controls.
public struct ComposerView {
  let draft: NativeValue<String>
  let state: ComposerViewState
  let actions: ComposerActions
  let focusRequest: Int
  let showsContextDetails: Bool
  var isCLI = false
  var isStartCard = false
  var hasTextChanged: (@MainActor (Bool) -> Void)?

  /// Binds the editor to a draft, conversation state, actions and focus requests.
  public init(
    draft: NativeValue<String>, state: ComposerViewState, actions: ComposerActions,
    focusRequest: Int = 0, showsContextDetails: Bool = false
  ) {
    self.draft = draft
    self.state = state
    self.actions = actions
    self.focusRequest = focusRequest
    self.showsContextDetails = showsContextDetails
  }

  /// Creates one editor for the lifetime of this conversation.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    NativeComposerView(self, in: context)
  }

  /// Updates controls while preserving the text input, selection and undo history.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? NativeComposerView)?.apply(self, in: context)
  }
}

extension NativeViewContext {
  /// Lets a floating composer close its suggestions before Escape closes its window.
  public var composerClaimsEscape: (@MainActor (Bool) -> Void)? {
    get { self[ClaimsEscapeKey.self] }
    set { self[ClaimsEscapeKey.self] = newValue }
  }

  private enum ClaimsEscapeKey: NativeContextKey {
    static let defaultValue: (@MainActor (Bool) -> Void)? = nil
  }
}
