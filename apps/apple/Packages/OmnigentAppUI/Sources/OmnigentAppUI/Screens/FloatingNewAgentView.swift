#if os(macOS)
  public import OmnigentStores
  import OmnigentUIComponents
  public import AppKit
  public import OmnigentPlatform

  /// The floating New Agent panel's content (the desktop app's `/compose/floating`): the New
  /// Session composer as the panel's whole content, offering only this Mac and new sandboxes.
  /// Command-Return starts the session (shown beside Send; Return adds a line); `opened`
  /// receives it once its first message is on its way, and a start that fails keeps the prompt
  /// here with the reason.
  public struct FloatingNewAgentView {
    private let connection: ConnectionStore
    private let opened: @MainActor (String) -> Void
    private let claimsEscape: @MainActor (Bool) -> Void

    /// Creates the panel's content.
    /// - Parameters:
    ///   - connection: The server the session starts on.
    ///   - claimsEscape: Told whether the composer answers Escape itself (its completion list
    ///     is open), so the panel leaves Escape to it.
    ///   - opened: Receives the started session's id.
    public init(
      connection: ConnectionStore, claimsEscape: @escaping @MainActor (Bool) -> Void = { _ in },
      opened: @escaping @MainActor (String) -> Void
    ) {
      self.connection = connection
      self.claimsEscape = claimsEscape
      self.opened = opened
    }

    private var composer: NewSessionContainer {
      NewSessionContainer(
        connection: connection, open: opened, isFloating: true, onlyThisMachine: true)
    }

    private func panelContext(_ context: NativeViewContext) -> NativeViewContext {
      var child = context
      child.composerFillsWindow = true
      child.composerClaimsEscape = claimsEscape
      return child
    }

    /// The composer's top inset clears the panel's Close button.
    public func makeView(in context: NativeViewContext = .init()) -> NSView {
      let stack = NativeStack(insets: .init(top: 24, leading: 12, bottom: 12, trailing: 12))
      stack.identify("floating-new-agent")
      stack.append(composer.makeView(in: panelContext(context)), share: 1)
      return stack
    }

    /// Refreshes the panel while retaining its draft and first responder.
    public func update(_ view: NSView, in context: NativeViewContext) {
      if let content = view.subviews.first { composer.update(content, in: panelContext(context)) }
    }
  }
#endif
