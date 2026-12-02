#if os(macOS)
  import AppKit
  import SwiftUI

  private struct MacSidebarHostedContent: View {
    let row: MacSidebarTable.Row
    var body: some View { VStack(alignment: .leading, spacing: 0) { row.content() } }
  }

  final class MacSidebarCell: NSTableCellView {
    let host = NSHostingView(rootView: AnyView(EmptyView()))

    func show(_ row: MacSidebarTable.Row, environment: EnvironmentValues, hovered: Bool = false) {
      host.rootView = AnyView(
        MacSidebarHostedContent(row: row)
          .frame(maxWidth: .infinity, minHeight: Theme.Control.sidebarRow, alignment: .leading)
          .padding(.horizontal, Theme.Spacing.medium)
          .id(row.id)
          .environment(\.appKitSessionHovered, hovered)
          .environment(\.isAppKitSidebarList, true)
          .environment(\.self, environment))
    }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      host.sizingOptions = [.intrinsicContentSize]
      host.translatesAutoresizingMaskIntoConstraints = false
      addSubview(host)
      NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: leadingAnchor),
        host.trailingAnchor.constraint(equalTo: trailingAnchor),
        host.topAnchor.constraint(equalTo: topAnchor),
        host.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }
  }
#endif
