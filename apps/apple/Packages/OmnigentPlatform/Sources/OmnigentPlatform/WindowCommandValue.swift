public import SwiftUI

#if os(macOS)
  import AppKit

  /// Supplies the focused actions for one AppKit-owned workspace.
  @MainActor public protocol MacWorkspaceCommandProvider: AnyObject {
    /// The focused values reported by the content in this window.
    var workspaceCommandValues: FocusedValues? { get }
  }

  extension FocusedValues {
    fileprivate var workspaceCommandSnapshot: FocusedValues? { self }
  }

  /// Reads actions beside the hosted content that publishes them.
  @MainActor public struct MacWorkspaceCommandReader: View {
    @FocusedValue(\.workspaceCommandSnapshot) private var values
    let report: (FocusedValues?) -> Void

    /// Reports the current focus when the workspace or its first responder changes.
    public init(report: @escaping (FocusedValues?) -> Void) { self.report = report }
    /// The observer occupies no space in the workspace.
    public var body: some View {
      Color.clear.frame(width: 0, height: 0)
        .onChange(of: values, initial: true) { _, value in report(value) }
    }
  }

  /// Reads a command from the key AppKit workspace or the containing SwiftUI scene.
  @propertyWrapper @MainActor public struct WindowCommandValue<Value>: DynamicProperty {
    @FocusedValue private var sceneValue: Value?
    private let key: KeyPath<FocusedValues, Value?>
    /// Creates a reader for the focused value at this key path.
    public init(_ key: KeyPath<FocusedValues, Value?>) {
      self.key = key
      _sceneValue = FocusedValue(key)
    }
    /// The current value, including sheet and utility-window focus.
    public var wrappedValue: Value? {
      let window = CommandKeyWindow.shared.window
      if window?.sheetParent?.windowController is any MacWorkspaceCommandProvider { return nil }
      if let window,
        let owner = window.windowController as? any MacWorkspaceCommandProvider
      {
        guard window.attachedSheet == nil else { return nil }
        return owner.workspaceCommandValues?[keyPath: key]
      }
      return sceneValue
    }
  }
  @MainActor @Observable private final class CommandKeyWindow: NSObject {
    static let shared = CommandKeyWindow()
    private(set) weak var window: NSWindow?

    override init() {
      super.init()
      window = NSApp.keyWindow
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
      center.addObserver(
        self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: nil
      )
    }

    @objc private func becameKey(_ notification: Notification) {
      window = notification.object as? NSWindow
    }
    @objc private func resignedKey(_ notification: Notification) {
      if let prior = notification.object as? NSWindow, prior === window { window = nil }
    }
  }

#else
  /// Reads the focused command from the current scene.
  public typealias WindowCommandValue<Value> = FocusedValue<Value>
#endif
