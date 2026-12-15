public import OmnigentPlatform

/// The native General controls one server window can reuse when returning from its workspace.
@MainActor
public final class MacGeneralSettingsRetention {
  private(set) var scope: ServerWindowID?
  var document: SettingsDocument?

  /// Creates empty storage for one window.
  public init() {}

  /// Connects a Settings page to the General controls of its owning window.
  public func bind(to next: ServerWindowID, in context: inout NativeViewContext) {
    if scope != next {
      scope = next
      document = nil
    }
    context[GeneralSettingsOwner.self] = GeneralSettingsOwner(value: self, window: next)
  }
}

struct GeneralSettingsOwner: NativeContextKey {
  weak var value: MacGeneralSettingsRetention?
  var window: ServerWindowID?
  static var defaultValue: Self { Self() }
}
