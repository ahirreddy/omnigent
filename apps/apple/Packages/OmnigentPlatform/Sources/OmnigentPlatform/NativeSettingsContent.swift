#if os(macOS)
  public import AppKit

  /// An existing AppKit settings control that a native form can lay out directly.
  public struct NativeSettingsContent: Sendable {
    /// A control that can be rebound after its form leaves the window.
    public struct ReuseID: Hashable, Sendable {
      fileprivate let name: String
      fileprivate let type: ObjectIdentifier
    }

    /// Stable across presentations when this control supports being rebound.
    public let reuseID: ReuseID?
    /// Concrete control type for matching a row at the same position in a retained form.
    public let viewType: ObjectIdentifier
    /// Creates the section’s control tree once.
    public let makeView: @MainActor @Sendable () -> NSView
    /// Applies the current values and Settings search request to that tree.
    public let update: @MainActor @Sendable (NSView, NativeViewContext) -> Void
    /// Measures the retained tree at its actual content width.
    public let height: @MainActor @Sendable (NSView, CGFloat) -> CGFloat

    /// Builds a section from the same native view, update and measurement used in a form row.
    public init<Content: NSView>(
      reuseID: String? = nil, makeView: @escaping @MainActor @Sendable () -> Content,
      update: @escaping @MainActor @Sendable (Content, NativeViewContext) -> Void,
      height: @escaping @MainActor @Sendable (Content, CGFloat) -> CGFloat
    ) {
      viewType = ObjectIdentifier(Content.self)
      self.reuseID = reuseID.map { ReuseID(name: $0, type: ObjectIdentifier(Content.self)) }
      self.makeView = makeView
      self.update = { view, environment in
        guard let view = view as? Content else { return }
        update(view, environment)
      }
      self.height = { view, width in
        guard let view = view as? Content else { return 0 }
        return height(view, width)
      }
    }
  }
#endif
