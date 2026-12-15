import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Reuses a control only for its own review anchor so active drafts survive header updates.
final class StackedReviewRow: WorkspaceSurface {
  private var item: NativeView?
  private var action: WorkspaceButton?
  private var identity: String?
  private var margins = ContentInsets.zero

  func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    let same = entry.id == identity
    let previous = same ? item : nil
    identity = entry.id
    var child: NativeView?
    var expand: (() -> Void)?
    switch entry.row {
    case .header(let file):
      let header = previous as? StackedFileHeader ?? StackedFileHeader(frame: .zero)
      header.show(file, model: model, context: context)
      child = header
      margins = .zero
    case .annotation(let location):
      child = location.view(in: model.content)?(previous)
      margins = ContentInsets(horizontal: 12, vertical: 4)
    case .notice(_, let text):
      child = label(text, reusing: previous)
      margins = ContentInsets(10)
    case .largeFile(let path, let lines):
      child = label("Large diff \u{2014} \(lines.formatted()) lines", reusing: previous)
      if let show = model.actions.showLargeFile { expand = { show(path) } }
      margins = ContentInsets(10)
    default: return
    }
    if child !== item {
      item?.removeFromSuperview()
      item = child
      if let child { addSubview(child) }
    }
    if let expand {
      let button = action ?? WorkspaceButton("Show diff")
      button.invoke = expand
      button.isEnabled = context.isEnabled
      display(button, when: true)
      action = button
    } else {
      action?.removeFromSuperview()
      action = nil
    }
    requestLayout()
  }

  private func label(_ text: String, reusing previous: NativeView?) -> WorkspaceLabel {
    let label = previous as? WorkspaceLabel ?? WorkspaceLabel(style: .caption, secondary: true)
    #if os(macOS)
      label.isSelectable = true
    #endif
    label.value = text
    return label
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let fitting = measure(width)
    return CGSize(
      width: width,
      height: ceil(max(fitting.item.height, fitting.button.height) + margins.vertical))
  }

  private func measure(_ width: CGFloat) -> (item: CGSize, button: CGSize) {
    let inner = max(1, width - margins.horizontal)
    let button = action?.contentSizeThatFits(width: inner / 2) ?? .zero
    let available = max(1, inner - (action == nil ? 0 : 12 + button.width))
    let size = item?.contentSizeThatFits(width: available) ?? .zero
    return (CGSize(width: available, height: size.height), button)
  }

  override func placeContents() {
    let sizes = measure(bounds.width)
    if let item {
      position(
        item, leading: margins.leading, top: margins.top, width: sizes.item.width,
        height: max(0, bounds.height - margins.vertical))
    }
    if let action {
      position(
        action, leading: bounds.width - margins.trailing - sizes.button.width,
        top: floor((bounds.height - sizes.button.height) / 2),
        width: sizes.button.width, height: sizes.button.height)
    }
  }
}
