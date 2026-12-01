#if os(macOS)
  import AppKit
  import SwiftUI

  struct AgentTreeCellStyle: Equatable {
    let scheme: ColorScheme
    let scale: CGFloat
    let failure: Color
    let attention: Color
    let success: Color

    init(environment: EnvironmentValues) {
      scheme = environment.colorScheme
      scale = environment.displayScale
      failure = Theme.failure.resolve(in: environment)
      attention = Theme.attention.resolve(in: environment)
      success = Theme.success.resolve(in: environment)
    }

    func tint(_ activity: AgentTreeActivity) -> NSColor {
      switch activity {
      case .needsYou: NSColor(attention)
      case .failed: NSColor(failure)
      case .done: NSColor(success)
      default: .secondaryLabelColor
      }
    }
  }

  private struct AgentHarnessImageKey: Hashable {
    let identifier: String
    let scheme: ColorScheme
    let scale: CGFloat

    private static var images: [Self: NSImage] = [:]

    func image() -> NSImage? {
      if let image = Self.images[self] { return image }
      let renderer = ImageRenderer(
        content: HarnessIcon(harness: identifier)
          .environment(\.colorScheme, scheme))
      renderer.scale = scale
      guard let rendered = renderer.cgImage else { return nil }
      let image = NSImage(cgImage: rendered, size: NSSize(width: 16, height: 16))
      Self.images[self] = image
      return image
    }
  }

  private final class AgentOpenButton: NSButton {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }

  final class AgentTreeTableCell: NSTableCellView {
    private let fold = NSButton()
    private let button = AgentOpenButton()
    private let status = NSImageView()
    private let identity = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let preview = NSTextField(labelWithString: "")
    private let model = NSTextField(labelWithString: "")
    private let cost = NSTextField(labelWithString: "")
    private var spinner: NSProgressIndicator?
    var open: ((String) -> Void)?
    var toggle: ((String) -> Void)?

    private struct Presentation: Equatable {
      let node: AgentTreeNode
      let current: Bool
      let collapsed: Bool
      let canOpen: Bool
      let style: AgentTreeCellStyle
    }
    private var displayed: Presentation?

    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      for control in [fold, button] {
        control.title = ""
        control.isBordered = false
        control.target = self
        addSubview(control)
      }
      fold.action = #selector(toggleChildren)
      fold.imagePosition = .imageOnly
      fold.contentTintColor = .secondaryLabelColor
      button.action = #selector(openChat)
      for element in [identity, status, title, preview, model, cost] {
        element.setAccessibilityElement(false)
        button.addSubview(element)
      }
      status.wantsLayer = true
      status.layer?.cornerRadius = 6
      status.imageScaling = .scaleNone
      for text in [title, preview, model, cost] {
        text.lineBreakMode = .byTruncatingTail
        text.maximumNumberOfLines = 1
      }
      for text in [preview, model, cost] { text.textColor = .secondaryLabelColor }
      preview.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      model.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
      cost.font = .monospacedDigitSystemFont(
        ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ node: AgentTreeNode, current: Bool, collapsed: Bool, canOpen: Bool,
      style: AgentTreeCellStyle
    ) {
      let next = Presentation(
        node: node, current: current, collapsed: collapsed, canOpen: canOpen, style: style)
      guard displayed != next else { return }
      displayed = next
      let root = node.depth == 0
      title.stringValue = node.name
      title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: root ? .semibold : .regular)
      preview.stringValue = node.preview ?? ""
      preview.isHidden = node.preview == nil
      model.stringValue = node.routedModel ?? ""
      model.toolTip = node.routedModel.map { "Smart routing picked \($0)" }
      cost.stringValue = node.costLabel ?? ""
      cost.toolTip = node.costLabel.map { $0.hasPrefix("~") ? "Estimated cost" : "Cost" }
      updateIcons(node, style: style)
      fold.isHidden = root || node.childCount == 0
      fold.image = NSImage(
        systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
        accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
      fold.setAccessibilityLabel(collapsed ? "Expand sub-agents" : "Collapse sub-agents")
      fold.setAccessibilityIdentifier("agents.fold-\(node.id)")
      button.isEnabled = canOpen
      button.setAccessibilityIdentifier(root ? "agents.main" : "agents.child-\(node.id)")
      button.setAccessibilityLabel(node.accessibilityLabel)
      button.setAccessibilityValue(
        [
          node.statusDetail, node.preview, model.toolTip,
          node.costLabel.map { "\(cost.toolTip ?? "Cost") \($0)" },
        ].compactMap { $0 }.joined(separator: ", "))
      button.setAccessibilitySelected(current)
      button.toolTip = [
        current ? "This chat" : "Open \(node.name)", node.statusHelp, model.toolTip,
        node.costLabel.map { "\(cost.toolTip ?? "Cost") \($0)" },
      ].compactMap { $0 }.joined(separator: "\n")
      alphaValue = node.isSettled && !current ? 0.6 : 1
      needsDisplay = true
      needsLayout = true
    }

    private func updateIcons(_ node: AgentTreeNode, style: AgentTreeCellStyle) {
      let root = node.depth == 0
      if let harness = node.knownHarness {
        identity.image = AgentHarnessImageKey(
          identifier: harness.identifier, scheme: style.scheme, scale: style.scale
        ).image()
        identity.contentTintColor = nil
      } else {
        identity.image = NSImage(
          systemSymbolName: node.role.systemImage, accessibilityDescription: nil)
        identity.contentTintColor = .secondaryLabelColor
      }
      status.isHidden = root
      let tint = style.tint(node.activity)
      status.contentTintColor = tint
      status.layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor
      let spins = node.activity == .working || (!root && node.activity == .launching)
      status.image =
        spins
        ? nil
        : NSImage(systemSymbolName: node.activity.tileSymbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
      status.toolTip = node.statusHelp
      setSpinning(spins)
    }

    private func setSpinning(_ spins: Bool) {
      if spins, spinner == nil {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.setAccessibilityElement(false)
        button.addSubview(indicator)
        indicator.startAnimation(nil)
        spinner = indicator
      } else if !spins, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    override func layout() {
      super.layout()
      guard let displayed else { return }
      let node = displayed.node
      let root = node.depth == 0
      let indent = min(bounds.width / 2, 8 + CGFloat(max(0, node.depth - 1)) * Theme.Spacing.large)
      let start = indent + (root ? 0 : 18)
      fold.frame = NSRect(x: indent, y: 3, width: 14, height: 22)
      button.frame = NSRect(
        x: start, y: 0, width: max(0, bounds.width - start - 6), height: bounds.height)
      let nameStart: CGFloat = root ? 20 : 48
      let width = button.bounds.width
      let hasPreview = !preview.isHidden
      let top = hasPreview ? 5 : max(0, (bounds.height - 20) / 2)
      status.frame = NSRect(x: 0, y: top, width: 22, height: 22)
      identity.frame = NSRect(x: nameStart - 20, y: top + 2, width: 16, height: 16)
      let costWidth = min(cost.intrinsicContentSize.width, width * 0.25)
      let costX = width - (node.costLabel == nil ? 0 : costWidth)
      cost.frame = NSRect(x: costX, y: top + 2, width: width - costX, height: 16)
      let modelEnd = max(0, costX - (node.costLabel == nil ? 0 : 4))
      let modelWidth =
        node.routedModel == nil ? 0 : min(model.intrinsicContentSize.width, width * 0.36)
      let modelX = max(0, modelEnd - modelWidth)
      model.frame = NSRect(x: modelX, y: top + 2, width: modelWidth, height: 16)
      let titleWidth = max(0, modelX - nameStart - (modelWidth == 0 ? 0 : 4))
      let spinnerWidth: CGFloat = root && spinner != nil ? 16 : 0
      title.frame = NSRect(
        x: nameStart, y: top, width: max(0, titleWidth - spinnerWidth), height: 20)
      let spinnerX =
        root ? nameStart + min(title.frame.width, title.intrinsicContentSize.width) + 2 : 5
      spinner?.frame = NSRect(x: spinnerX, y: top + 5, width: 12, height: 12)
      let previewX: CGFloat = root ? 0 : 28
      preview.frame = NSRect(x: previewX, y: top + 20, width: max(0, width - previewX), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if displayed?.current == true {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 5, yRadius: 5).fill()
      }
    }

    @objc private func openChat() {
      if let displayed, !displayed.current { open?(displayed.node.id) }
    }
    @objc private func toggleChildren() {
      if let displayed { toggle?(displayed.node.id) }
    }
  }
#endif
