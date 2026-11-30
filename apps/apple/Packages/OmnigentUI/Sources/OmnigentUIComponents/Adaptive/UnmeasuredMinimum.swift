import OmnigentPlatform
import SwiftUI

extension View {
  /// On Mac, gives the view a fixed minimum size without measuring it (``UnmeasuredMinimum``),
  /// for the root of a split view column or inspector, whose hosting controller would otherwise
  /// measure the whole view on every update. Elsewhere the view is unchanged.
  /// - Parameter minimum: The size reported for zero and unspecified proposals.
  /// - Returns: The view.
  @ViewBuilder func unmeasuredMinimum(_ minimum: CGSize) -> some View {
    #if os(macOS)
      UnmeasuredMinimum(minimum: minimum) { self }
    #else
      self
    #endif
  }
}

typealias UnmeasuredMinimum = MinimumSizeLayout

extension UnmeasuredMinimum {
  /// With the narrowest sidebar and inspector this column still fits the smallest window.
  static let column = CGSize(width: 240, height: 200)
}
