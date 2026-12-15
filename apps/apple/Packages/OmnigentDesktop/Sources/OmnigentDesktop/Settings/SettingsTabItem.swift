public import AppKit
public import OmnigentPlatform

/// The title and lazily created pane of a Settings category.
public struct SettingsTabItem: Identifiable {
  /// The tab title, also its identity.
  public let title: String
  /// An SF Symbol.
  public let systemImage: String
  /// A split view takes the whole width instead of a readable column.
  public let isWide: Bool
  private let make: @MainActor (NativeViewContext) -> NSView
  private let refresh: @MainActor (NSView, NativeViewContext) -> Void

  /// Creates a tab. Only the visible pane is built.
  public init(
    _ title: String, systemImage: String, isWide: Bool = false,
    content: @escaping @MainActor (NativeViewContext) -> NSView,
    update: (@MainActor (NSView, NativeViewContext) -> Void)? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.isWide = isWide
    make = content
    refresh =
      update ?? { view, context in
        (view as? MacGeneralSettingsForm)?.update(in: context)
        (view as? NotificationSettingsForm.Form)?.update(in: context)
      }
  }

  /// The title.
  public var id: String { title }

  /// Builds this pane in the window's current appearance and search context.
  @MainActor public func makeView(in context: NativeViewContext = .init()) -> NSView {
    make(context)
  }

  /// Reapplies search or appearance state without moving focus out of the form.
  @MainActor public func update(_ view: NSView, in context: NativeViewContext) {
    refresh(view, context)
  }
}
