import SwiftUI

struct TabCloseButton: View {
  static let help = "Close tab (Command-W)"
  static func label(_ title: String) -> String { "Close \(title)" }
  static func identifier(_ id: String) -> String { "tab-close-\(id)" }

  let id: String
  let title: String
  let close: (String) -> Void
  let hover: (Bool) -> Void
  var body: some View {
    Button {
      close(id)
    } label: {
      Image(systemName: "xmark")
        .font(.system(size: 10, weight: .bold))
        .frame(width: TabMetrics.closeSize, height: TabMetrics.closeSize)
        .contentShape(Circle())
        .touchTarget(width: TabMetrics.closeSize, height: TabMetrics.closeSize)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .hoverHighlight(cornerRadius: TabMetrics.closeSize / 2)
    .onHover { hover($0) }
    .help(Self.help)
    .accessibilityLabel(Self.label(title))
    .accessibilityIdentifier(Self.identifier(id))
  }
}
