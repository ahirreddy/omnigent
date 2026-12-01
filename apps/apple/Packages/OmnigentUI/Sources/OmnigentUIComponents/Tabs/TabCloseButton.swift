import SwiftUI

struct TabCloseButton: View {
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
    .help("Close tab (Command-W)")
    .accessibilityLabel("Close \(title)")
    .accessibilityIdentifier("tab-close-\(id)")
  }
}
