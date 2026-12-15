import CoreGraphics
public import OmnigentPlatform

typealias UnmeasuredMinimum = MinimumSizeLayout

extension UnmeasuredMinimum {
  /// With the narrowest sidebar and inspector this column still fits the smallest window.
  nonisolated static let column = CGSize(width: 240, height: 200)
}

extension NativeViewContext {
  /// Reports how many trailing controls the active pane needs beside its tabs.
  public var titlebarTrailingItems: (@MainActor (Int?) -> Void)? {
    get { self[TrailingItemsKey.self] }
    set { self[TrailingItemsKey.self] = newValue }
  }

  private enum TrailingItemsKey: NativeContextKey {
    static let defaultValue: (@MainActor (Int?) -> Void)? = nil
  }
}
