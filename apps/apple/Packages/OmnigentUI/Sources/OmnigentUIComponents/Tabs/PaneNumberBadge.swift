public import SwiftUI

/// Matches a visible tab to its pane in the workspace.
public struct PaneNumberBadge: View {
  let number: Int

  /// The pane's one-based position in the layout.
  public init(_ number: Int) { self.number = number }

  /// The position shown beside the tab title.
  public var body: some View {
    Text(verbatim: String(number))
      .font(.caption2.monospacedDigit().weight(.semibold))
      .padding(.horizontal, 3)
      .frame(minWidth: 14, minHeight: 15)
      .foregroundStyle(.primary)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
      .fixedSize()
      .accessibilityLabel("Pane \(number)")
  }
}
