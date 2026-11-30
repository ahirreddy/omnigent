public import SwiftUI

/// Reports the proposal clamped to `minimum`, without asking its child.
public struct MinimumSizeLayout: Layout {
  private let minimum: CGSize

  /// Creates a fixed sizing boundary around a window or split view column.
  /// - Parameter minimum: The smallest size of the window or column.
  public init(minimum: CGSize) {
    self.minimum = minimum
  }

  /// Answers sizing probes without measuring the content.
  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ())
    -> CGSize
  {
    Self.size(for: proposal, minimum: minimum)
  }

  /// The enclosing split view aligns the column's frame horizontally.
  public func explicitAlignment(
    of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGFloat? { nil }

  /// A text baseline inside the column aligns its controls locally.
  public func explicitAlignment(
    of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
    cache: inout ()
  ) -> CGFloat? { nil }

  /// Places the content at the actual window or column size.
  public func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }

  /// The proposal with unspecified dimensions read as the minimum, never below it.
  public static func size(for proposal: ProposedViewSize, minimum: CGSize) -> CGSize {
    CGSize(
      width: max(minimum.width, proposal.width ?? minimum.width),
      height: max(minimum.height, proposal.height ?? minimum.height))
  }
}
