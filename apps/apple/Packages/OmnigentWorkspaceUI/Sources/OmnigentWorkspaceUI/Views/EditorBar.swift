import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Status on the leading edge, actions on the trailing edge or below at compact widths.
final class EditorBar: WorkspaceSurface {
  private let label = WorkspaceLabel(style: .caption)
  private let commands = WorkspaceControlRow(frame: .zero)
  private let icon = WorkspaceSymbol()
  private lazy var saving = LoadingCaptionView(title: "Saving…")
  private var loading = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    commands.trailing = true
    addSubview(label)
    addSubview(commands)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func showStatus(
    _ status: FileEditor.Status, controls: [WorkspaceButton], context: NativeViewContext
  ) {
    switch status {
    case .clean:
      show("Edits save automatically", symbol: "pencil", controls: controls, context: context)
    case .unsaved:
      show(
        "Unsaved", symbol: "circle.fill", color: .systemOrange, controls: controls, context: context
      )
    case .saving:
      show("Saving…", controls: controls, context: context)
      loading = true
      label.isHidden = true
      display(saving, when: true)
    case .saved:
      show(
        "Saved", symbol: "checkmark.circle", color: .systemGreen, controls: controls,
        context: context)
    case .failed(let message):
      show(
        "Save failed: \(message)", symbol: "exclamationmark.triangle.fill", color: .systemRed,
        controls: controls, context: context)
    }
  }

  func show(
    _ message: String, symbol: String? = nil, color: NativeColor? = nil,
    controls: [WorkspaceButton], context: NativeViewContext
  ) {
    use(context)
    label.isHidden = false
    if loading { saving.removeFromSuperview() }
    loading = false
    label.value = message
    display(icon, when: symbol != nil)
    if let symbol { icon.show(symbol: symbol) } else { icon.image = nil }
    #if os(macOS)
      label.textColor = color ?? .secondaryLabelColor
      icon.contentTintColor = color ?? .secondaryLabelColor
    #else
      label.textColor = color ?? .secondaryLabel
      icon.tintColor = color ?? .secondaryLabel
    #endif
    commands.use(context)
    commands.show(controls)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let available = max(1, width - 24)
    let symbol: CGFloat = icon.image == nil ? 0 : 22
    let controls = min(available, commands.preferredWidth)
    let actionsHeight = commands.height(for: controls)
    let stacked = controls + 120 + symbol > available
    let textWidth = max(1, available - symbol - (stacked ? 0 : controls + 8))
    let textHeight = loading ? 24 : max(16, label.height(for: textWidth))
    let total = stacked ? textHeight + 6 + actionsHeight : max(textHeight, actionsHeight)
    if place {
      let top = stacked ? 5 : 5 + floor((total - textHeight) / 2)
      if symbol > 0 { position(icon, leading: 12, top: top, width: 16, height: 16) }
      if loading {
        position(saving, leading: 12, top: top, width: min(textWidth, 128), height: textHeight)
      } else {
        position(label, leading: 12 + symbol, top: top, width: textWidth, height: textHeight)
      }
      position(
        commands, leading: width - controls - 12,
        top: 5 + (stacked ? total - actionsHeight : floor((total - actionsHeight) / 2)),
        width: controls, height: actionsHeight)
    }
    return CGSize(width: width, height: total + 10)
  }
}
