#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacDiffHeader: NSViewRepresentable {
    let symbol: String
    let name: String
    let path: String
    let added: UInt64
    let removed: UInt64
    let navigator: HunkNavigator
    @Binding var mode: DiffLayoutMode
    let move: (Bool) -> Void
    let fileMenu: () -> NSMenu

    func makeNSView(context: Context) -> MacDiffHeaderView { MacDiffHeaderView() }

    func updateNSView(_ view: MacDiffHeaderView, context: Context) {
      view.show(self, direction: context.environment.layoutDirection)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacDiffHeaderView, context: Context
    ) -> CGSize? {
      guard let width = proposal.width else { return nil }
      return CGSize(width: width, height: nsView.arrange(width: width, place: false))
    }
  }

  final class MacDiffHeaderView: NSView, NSMenuDelegate {
    private let glyph = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private let arrows = NSSegmentedControl()
    private let modes = NSPopUpButton(frame: .zero, pullsDown: false)
    private let options = NSPopUpButton(frame: .zero, pullsDown: true)
    private var model: MacDiffHeader?
    private var reversed = false
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .preferredFont(forTextStyle: .headline)
      path.font = .preferredFont(forTextStyle: .caption1)
      path.textColor = .secondaryLabelColor
      path.isSelectable = true
      name.lineBreakMode = .byTruncatingTail
      path.lineBreakMode = .byTruncatingHead
      glyph.contentTintColor = .secondaryLabelColor
      glyph.setAccessibilityElement(false)
      position.font = .monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize, weight: .regular)
      position.textColor = .secondaryLabelColor
      position.cell?.wraps = true
      position.cell?.usesSingleLineMode = false
      arrows.segmentCount = 2
      arrows.trackingMode = .momentary
      arrows.target = self
      arrows.action = #selector(moveChange)
      for (index, symbol) in ["chevron.up", "chevron.down"].enumerated() {
        let title =
          index == 0 ? String(localized: "Previous change") : String(localized: "Next change")
        arrows.setImage(
          NSImage(systemSymbolName: symbol, accessibilityDescription: title), forSegment: index)
        arrows.setToolTip(title, forSegment: index)
      }
      for layout in DiffLayoutMode.allCases {
        let item = WorkspaceMenuItem(title: layout.title) { [weak self] in
          self?.model?.mode = layout
        }
        modes.menu?.addItem(item)
      }
      modes.setAccessibilityLabel(String(localized: "Layout"))
      options.isBordered = false
      options.imagePosition = .imageOnly
      options.addItem(withTitle: "")
      options.item(at: 0)?.image = NSImage(
        systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      options.setAccessibilityLabel(String(localized: "File actions"))
      options.toolTip = String(localized: "File actions")
      options.menu?.delegate = self
      for view in [glyph, name, path, counts, position, arrows, modes, options] as [NSView] {
        addSubview(view)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: MacDiffHeader, direction: LayoutDirection) {
      if model?.symbol != next.symbol {
        glyph.image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      if name.stringValue != next.name { name.stringValue = next.name }
      if path.stringValue != next.path { path.stringValue = next.path }
      if model?.added != next.added || model?.removed != next.removed {
        let value = NSMutableAttributedString()
        func append(_ count: UInt64, prefix: String, color: NSColor) {
          let space = value.length == 0 ? "" : " "
          value.append(
            NSAttributedString(
              string: "\(space)\(prefix)\(count)",
              attributes: [
                .foregroundColor: color,
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
              ]))
        }
        append(next.added, prefix: "+", color: .systemGreen)
        append(next.removed, prefix: "-", color: .systemRed)
        counts.attributedStringValue = value
      }
      if position.stringValue != next.navigator.label {
        position.stringValue = next.navigator.label
      }
      arrows.isEnabled = next.navigator.total > 0
      modes.selectItem(withTitle: next.mode.title)
      reversed = direction == .rightToLeft
      model = next
      needsLayout = true
    }

    @objc private func moveChange() { model?.move(arrows.selectedSegment == 1) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      if arrows.isEnabled, modifiers == [.command, .option],
        event.keyCode == 125 || event.keyCode == 126
      {
        model?.move(event.keyCode == 125)
        return true
      }
      return super.performKeyEquivalent(with: event)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard let items = model?.fileMenu() else { return }
      while menu.numberOfItems > 1 { menu.removeItem(at: 1) }
      for item in items.items {
        items.removeItem(item)
        menu.addItem(item)
      }
    }

    override func layout() {
      super.layout()
      _ = arrange(width: bounds.width, place: true)
    }

    private func controlSizes(_ controls: [NSView], available: CGFloat) -> ([CGSize], CGFloat) {
      var sizes = controls.map { $0.intrinsicContentSize }
      var controlGap: CGFloat = 8
      let naturalWidth = sizes.reduce(0) { $0 + ceil($1.width) }
      if naturalWidth + controlGap * CGFloat(controls.count - 1) > available {
        controlGap = 4
        let captionWidth = min(
          sizes[1].width,
          available - naturalWidth + sizes[1].width - 4 * CGFloat(controls.count - 1))
        if captionWidth >= 36, let cell = position.cell {
          let box = CGRect(x: 0, y: 0, width: floor(captionWidth), height: 1000)
          sizes[1] = CGSize(width: box.width, height: cell.cellSize(forBounds: box).height)
        }
      }
      return (sizes, controlGap)
    }

    func arrange(width: CGFloat, place: Bool) -> CGFloat {
      let margin: CGFloat = 12
      let gap: CGFloat = 8
      let available = max(0, width - 2 * margin)
      let controls: [NSView] = [counts, position, arrows, modes, options]
      let (sizes, controlGap) = controlSizes(controls, available: available)
      let controlsWidth =
        sizes.reduce(0) { $0 + ceil($1.width) } + controlGap * CGFloat(controls.count - 1)
      let controlHeight = ceil(sizes.map(\.height).max() ?? 0)
      let nameHeight = ceil(name.intrinsicContentSize.height)
      let pathHeight = ceil(path.intrinsicContentSize.height)
      let titleHeight = nameHeight + 1 + pathHeight
      let titleWidth = 24 + max(name.intrinsicContentSize.width, path.intrinsicContentSize.width)
      let inline = titleWidth + gap + controlsWidth <= available
      let textWidth = max(0, available - 24 - (inline ? controlsWidth + gap : 0))
      let firstHeight = inline ? max(titleHeight, controlHeight) : titleHeight
      func frame(
        _ view: NSView, _ leading: CGFloat, _ top: CGFloat, _ viewWidth: CGFloat, _ height: CGFloat
      ) {
        guard place else { return }
        view.frame = CGRect(
          x: reversed ? width - leading - viewWidth : leading, y: top, width: viewWidth,
          height: height)
      }
      let titleY = 8 + floor((firstHeight - titleHeight) / 2)
      frame(glyph, margin, 8 + floor((firstHeight - 16) / 2), min(16, available), 16)
      frame(name, margin + 24, titleY, textWidth, nameHeight)
      frame(path, margin + 24, titleY + nameHeight + 1, textWidth, pathHeight)
      var leading = margin + max(0, available - controlsWidth)
      var top: CGFloat = inline ? 8 + floor((firstHeight - controlHeight) / 2) : 8 + titleHeight + 6
      for (view, size) in zip(controls, sizes) {
        let viewWidth = min(available, ceil(size.width))
        if leading > margin && leading + viewWidth > width - margin + 0.5 {
          leading = margin
          top += controlHeight + 6
        }
        let height = ceil(size.height)
        frame(view, leading, top + floor((controlHeight - height) / 2), viewWidth, height)
        leading += viewWidth + controlGap
      }
      return inline ? firstHeight + 16 : top + controlHeight + 8
    }
  }
#endif
