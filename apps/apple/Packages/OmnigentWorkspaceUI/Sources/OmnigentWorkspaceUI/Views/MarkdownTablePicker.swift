import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Chooses one to six rows and columns. The highlighted rectangle previews the insertion.
final class MarkdownTablePicker: WorkspaceSurface {
  private let label = WorkspaceLabel("Insert Table", style: .caption)
  private var buttons: [WorkspaceButton] = []
  private let count = MarkdownTableSource.sizes.count
  private var hovered: Int?
  var insert: ((Int, Int) -> Void)?

  private var step: CGFloat {
    #if os(macOS)
      25
    #else
      42
    #endif
  }

  var size: CGSize {
    CGSize(width: CGFloat(count) * step + 20, height: CGFloat(count) * step + 48)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(label)
    for rows in MarkdownTableSource.sizes {
      for columns in MarkdownTableSource.sizes {
        let button = WorkspaceButton(
          "Insert \(rows) by \(columns) table", iconOnly: true
        ) { [weak self] in
          self?.insert?(rows, columns)
        }
        #if os(macOS)
          button.wantsLayer = true
          button.layer?.borderWidth = 1
          button.layer?.cornerRadius = 3
          button.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
        #else
          button.layer.borderWidth = 1
          button.layer.cornerRadius = 3
          button.layer.borderColor = UIColor.secondaryLabel.cgColor
        #endif
        buttons.append(button)
        addSubview(button)
      }
    }
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [
            .activeInKeyWindow, .mouseMoved,
            .mouseEnteredAndExited, .inVisibleRect,
          ], owner: self))
    #else
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    #endif
    highlight(nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    override func mouseMoved(with event: NSEvent) {
      hoveredAt(convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
  #else
    @objc private func hover(_ sender: UIHoverGestureRecognizer) {
      if sender.state == .ended { highlight(nil) } else { hoveredAt(sender.location(in: self)) }
    }
  #endif

  private func hoveredAt(_ point: CGPoint) {
    let index = buttons.firstIndex { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    if index != hovered { highlight(index) }
  }

  private func highlight(_ index: Int?) {
    hovered = index
    let rows = index.map { $0 / count + 1 } ?? 0
    let columns = index.map { $0 % count + 1 } ?? 0
    label.value = rows == 0 ? "Insert Table" : "\(rows) × \(columns) table"
    for (offset, button) in buttons.enumerated() {
      let active = offset / count < rows && offset % count < columns
      #if os(macOS)
        let color = active ? NSColor.controlAccentColor : .secondaryLabelColor
        button.layer?.backgroundColor = color.withAlphaComponent(active ? 0.3 : 0.12).cgColor
      #else
        let color = active ? tintColor ?? .systemBlue : .secondaryLabel
        button.backgroundColor = color.withAlphaComponent(active ? 0.3 : 0.12)
      #endif
    }
  }

  override func placeContents() {
    let leading = max(0, floor((bounds.width - CGFloat(count) * step) / 2))
    label.place(x: leading, y: 8, width: bounds.width - leading * 2, height: 26)
    for (index, button) in buttons.enumerated() {
      position(
        button, leading: leading + CGFloat(index % count) * step,
        top: 38 + CGFloat(index / count) * step, width: step - 2, height: step - 2)
    }
  }
}
