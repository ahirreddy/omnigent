import OmnigentPlatform

/// The actions above the grid, shared with the expanded table.
struct MarkdownTableControls {
  let table: MarkdownTable
  @NativeValue var isExpanded: Bool

  var size: CGSize {
    let last: MarkdownTableControl = isExpanded ? .download : .expand
    let rect = last.frame(in: .zero, rightToLeft: false)
    return CGSize(width: rect.maxX, height: rect.height)
  }
}

#if os(macOS)
  import AppKit

  extension MarkdownTableControls: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MessageTableControlsView
    func makeControl(context: Context) -> MessageTableControlsView {
      MessageTableControlsView(environment: nil)
    }

    func refresh(_ view: MessageTableControlsView, context: Context) {
      view.table = table
      view.onExpand = { [weak view, values = context.environment] in
        if view?.presentNativeTable(in: values) != true { isExpanded = true }
      }
      view.direction = context.environment.layoutDirection
      view.showsExpand = !isExpanded
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MessageTableControlsView, context: Context
    ) -> CGSize? { size }
  }
#else
  import UIKit

  extension MarkdownTableControls: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MessageTextTableControls
    func makeControl(context: Context) -> MessageTextTableControls {
      MessageTextTableControls(
        table: table, environment: nil,
        size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func refresh(_ view: MessageTextTableControls, context: Context) {
      view.table = table
      view.onExpand = { [weak view, values = context.environment] in
        if let view, view.window != nil { view.presentTable(in: values) } else { isExpanded = true }
      }
      view.showsExpand = !isExpanded
      view.direction = context.environment.layoutDirection
      view.updateSymbols(size: context.environment.typeRamp.body, tint: .secondaryLabel)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MessageTextTableControls, context: Context
    ) -> CGSize? {
      CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }
  }
#endif
