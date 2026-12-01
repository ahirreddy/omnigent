import SwiftUI

/// The action strip below an inline table and beside Done on the expanded table.
struct MarkdownTableControls {
  let table: MarkdownTable
  @Binding var isExpanded: Bool

  var size: CGSize {
    let last: MarkdownTableControl = isExpanded ? .download : .expand
    let rect = last.frame(in: .zero, rightToLeft: false)
    return CGSize(width: rect.maxX, height: rect.height)
  }
}

#if os(macOS)
  import AppKit

  extension MarkdownTableControls: NSViewRepresentable {
    func makeNSView(context: Context) -> MessageTableControlsView {
      MessageTableControlsView(environment: TranscriptTableEnvironment())
    }

    func updateNSView(_ view: MessageTableControlsView, context: Context) {
      view.table = table
      view.onExpand = { isExpanded = true }
      view.direction = context.environment.layoutDirection
      view.showsExpand = !isExpanded
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MessageTableControlsView, context: Context
    ) -> CGSize? { size }
  }
#else
  import UIKit

  extension MarkdownTableControls: UIViewRepresentable {
    func makeCoordinator() -> TranscriptTableEnvironment { TranscriptTableEnvironment() }

    func makeUIView(context: Context) -> MessageTextTableControls {
      MessageTextTableControls(
        table: table, environment: context.coordinator,
        size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func updateUIView(_ view: MessageTextTableControls, context: Context) {
      let previousDirection = context.coordinator.values?.layoutDirection
      context.coordinator.values = context.environment
      view.table = table
      view.onExpand = { isExpanded = true }
      view.showsExpand = !isExpanded
      if previousDirection != context.environment.layoutDirection { view.setNeedsLayout() }
      view.updateSymbols(size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: MessageTextTableControls, context: Context
    ) -> CGSize? {
      CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }
  }
#endif
