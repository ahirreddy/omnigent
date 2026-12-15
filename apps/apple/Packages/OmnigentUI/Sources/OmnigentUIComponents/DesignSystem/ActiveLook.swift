public import OmnigentPlatform

extension NativeViewContext {
  /// Keeps controls active in appearance while animations can follow the real window state.
  public func keepingActiveLook() -> Self {
    setting(\.appearsActive, true)
  }
}
