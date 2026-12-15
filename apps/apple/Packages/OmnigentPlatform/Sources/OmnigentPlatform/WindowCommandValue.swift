extension NativeViewContext {
  private enum WorkspaceCommands: NativeContextKey {
    static let defaultValue: (@MainActor (NativeViewContext?) -> Void)? = nil
  }

  /// Publishes the selected workspace's actions without redrawing the surrounding window.
  public var workspaceCommands: (@MainActor (NativeViewContext?) -> Void)? {
    get { self[WorkspaceCommands.self] }
    set { self[WorkspaceCommands.self] = newValue }
  }
}

#if os(macOS)
  import AppKit

  /// Supplies actions for the selected pane of an AppKit workspace.
  @MainActor public protocol MacWorkspaceCommandProvider: AnyObject {
    var workspaceCommandValues: NativeViewContext? { get }
  }

  extension NativeViewContext {
    /// Sheets and panels handle their own commands without forwarding to the covered workspace.
    public static var activeWorkspace: NativeViewContext? {
      guard let window = NSApp?.keyWindow, window.attachedSheet == nil,
        window.sheetParent == nil,
        let owner = window.windowController as? any MacWorkspaceCommandProvider
      else { return nil }
      return owner.workspaceCommandValues
    }
  }

  /// Resolves commands at validation and invocation time so focus cannot go stale.
  @propertyWrapper @MainActor public struct WindowCommandValue<Value> {
    private let key: KeyPath<NativeViewContext, Value?>
    /// Select a value supplied by the focused workspace.
    public init(_ key: KeyPath<NativeViewContext, Value?>) { self.key = key }

    /// Read the current pane’s command value, if available.
    public var wrappedValue: Value? {
      NativeViewContext.activeWorkspace?[keyPath: key]
    }
  }
#endif
