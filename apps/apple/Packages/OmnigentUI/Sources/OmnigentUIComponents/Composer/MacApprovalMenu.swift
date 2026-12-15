#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension NativeApprovalMenu: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MacApprovalMenuButton
    func makeControl(context: Context) -> MacApprovalMenuButton {
      MacApprovalMenuButton(frame: .zero)
    }

    func refresh(_ button: MacApprovalMenuButton, context: Context) {
      button.source = self
      button.locale = context.environment.locale
      let enabled = context.environment.isEnabled && select != nil
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.show(Face(self, environment: context.environment))
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacApprovalMenuButton, context: Context
    )
      -> CGSize?
    {
      nsView.face?.size(nsView.intrinsicContentSize, proposal: proposal)
    }

    static func releaseControl(_ nsView: MacApprovalMenuButton, coordinator: ()) {
      nsView.source = nil
    }
  }

  final class MacApprovalMenuButton: NSButton {
    var source: NativeApprovalMenu?
    var locale = Locale.current
    private(set) var face: NativeApprovalMenu.Face?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      bezelStyle = .regularSquare
      alignment = .natural
      cell?.lineBreakMode = .byTruncatingTail
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityRole(.popUpButton)
      identify("composer-approval-mode")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: NativeApprovalMenu.Face) {
      guard next != face else { return }
      face = next
      font = next.font
      imagePosition = next.symbol == nil ? .noImage : .imageLeading
      image = next.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
        .withSymbolConfiguration(
          .init(pointSize: next.font.pointSize, weight: .regular)
            .applying(.init(paletteColors: [next.symbolColor])))
      let title = NSMutableAttributedString(
        string: next.title, attributes: [.foregroundColor: next.text, .font: next.font])
      if next.touch,
        let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
          .withSymbolConfiguration(
            .init(textStyle: .caption2).applying(.init(paletteColors: [.secondaryLabelColor])))
      {
        title.append(NSAttributedString(string: " "))
        let attachment = NSTextAttachment()
        attachment.image = arrow
        title.append(NSAttributedString(attachment: attachment))
      }
      attributedTitle = title
      toolTip = next.help
      setAccessibilityLabel(next.label)
      setAccessibilityValue(next.value)
      setAccessibilityHelp(next.help)
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let source else { return false }
      let menu = NSMenu()
      menu.autoenablesItems = false
      if !source.style.isStatusLine { menu.addItem(.sectionHeader(title: source.modes.title)) }
      for option in source.options {
        let item = menu.addItem(
          withTitle: option.label, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = option.id
        item.state = option.id == source.modes.selectedID ? .on : .off
        item.isEnabled = source.canSelect(option)
        item.setAccessibilityIdentifier("composer-approval-mode-\(option.id)")
        if !source.style.isStatusLine {
          item.subtitle = option.detail
          item.image = NSImage(
            systemSymbolName: option.risk.systemImage, accessibilityDescription: nil)
        }
      }
      if !source.style.isStatusLine {
        menu.addItem(.separator())
        menu.addItem(withTitle: source.note(locale), action: nil, keyEquivalent: "").isEnabled =
          false
      }
      return menu.popUp(
        positioning: nil, at: CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard isEnabled, let id = sender.representedObject as? String else { return }
      source?.choose(id)
    }
  }
#endif
