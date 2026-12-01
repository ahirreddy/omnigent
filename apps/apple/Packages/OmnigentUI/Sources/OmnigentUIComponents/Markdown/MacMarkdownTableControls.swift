#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacMarkdownTableControls: NSViewRepresentable {
    let table: MarkdownTable
    let showsExpand: Bool
    let expand: () -> Void

    func makeNSView(context: Context) -> MessageTableControlsView {
      MessageTableControlsView(environment: TranscriptTableEnvironment())
    }

    func updateNSView(_ view: MessageTableControlsView, context: Context) {
      view.table = table
      view.onExpand = expand
      view.direction = context.environment.layoutDirection
      view.showsExpand = showsExpand
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MessageTableControlsView, context: Context
    ) -> CGSize? {
      let last: MarkdownTableControl = showsExpand ? .expand : .download
      let rect = last.frame(in: .zero, rightToLeft: false)
      return CGSize(width: rect.maxX, height: rect.height)
    }
  }
#endif
