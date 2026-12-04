public import SwiftUI

#if os(macOS)
  public import AppKit

  /// An existing AppKit settings control that a native form can lay out directly.
  public struct AppKitSettingsContent: Sendable {
    /// A control that can be rebound after its form leaves the window.
    public struct ReuseID: Hashable, Sendable {
      fileprivate let name: String
      fileprivate let type: ObjectIdentifier
    }

    /// Stable across presentations when this control supports being rebound.
    public let reuseID: ReuseID?
    /// Creates the section’s control tree once.
    public let makeView: @MainActor @Sendable () -> NSView
    /// Applies the current values and Settings search request to that tree.
    public let update: @MainActor @Sendable (NSView, EnvironmentValues) -> Void
    /// Measures the retained tree at its actual content width.
    public let height: @MainActor @Sendable (NSView, CGFloat) -> CGFloat

    /// Builds a section from the same native view, update and measurement used in a form row.
    public init<Content: NSView>(
      reuseID: String? = nil, makeView: @escaping @MainActor @Sendable () -> Content,
      update: @escaping @MainActor @Sendable (Content, EnvironmentValues) -> Void,
      height: @escaping @MainActor @Sendable (Content, CGFloat) -> CGFloat
    ) {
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

  extension AppKitSettingsContent: NSViewRepresentable {
    /// Creates the control for a SwiftUI form.
    public func makeNSView(context: Context) -> NSView { makeView() }

    /// Applies the SwiftUI form’s environment and bindings.
    public func updateNSView(_ nsView: NSView, context: Context) {
      update(nsView, context.environment)
    }

    /// Measures the native control for the SwiftUI form.
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: height(nsView, width))
    }

    /// The same control for SwiftUI containers and for an AppKit-owned row.
    public var formRow: some View { containerValue(\.appKitSettingsContent, self) }
  }

  extension ContainerValues {
    /// Text that the enclosing AppKit form can render as a standard section label.
    @Entry public var settingsFormLabel: LocalizedStringResource?

    /// Native representation of the row or section, when provided by its owner.
    @Entry public var appKitSettingsContent: AppKitSettingsContent?
  }
#endif

/// A settings section label that also supplies its localized text to native forms.
public struct SettingsFormLabel: View {
  private let title: LocalizedStringResource

  /// Creates a section header or footer with the same copy on every platform.
  public init(_ title: LocalizedStringResource) { self.title = title }

  /// The label in a SwiftUI section.
  public var body: some View {
    #if os(macOS)
      Text(title).containerValue(\.settingsFormLabel, title)
    #else
      Text(title)
    #endif
  }
}
