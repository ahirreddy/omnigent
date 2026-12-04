public import SwiftUI

/// The native General controls one server window can reuse when returning from its workspace.
@MainActor
public final class MacGeneralSettingsRetention {
  private(set) var scope: ServerWindowID?
  var document: SettingsDocument?

  /// Creates empty storage for one window.
  public init() {}

  fileprivate func bind(to next: ServerWindowID) {
    if scope != next {
      scope = next
      document = nil
    }
  }
}

struct GeneralSettingsOwner {
  weak var value: MacGeneralSettingsRetention?
  var window: ServerWindowID?
}

extension EnvironmentValues {
  @Entry var generalSettingsOwner = GeneralSettingsOwner()
}

extension View {
  /// Connects a Settings page to the General controls of its owning window.
  @MainActor public func retainsGeneralSettings(
    in owner: MacGeneralSettingsRetention, for window: ServerWindowID
  ) -> some View {
    owner.bind(to: window)
    return environment(\.generalSettingsOwner, GeneralSettingsOwner(value: owner, window: window))
      .id(window)
  }
}
