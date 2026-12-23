#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInspectorCommandBar: NSView {
    private var open: MacInspectorPullDown.Button?
    private var picker: MacInspectorPullDown.Button?
    private var zoom: MacInspectorFullScreen.Button?
    private var rightToLeft = false
    private static let side = MacWorkspaceInspectorHeader.controlSize

    var hasOpenButton: Bool { open != nil }

    func focusPicker() {
      if let picker { _ = unsafe window?.makeFirstResponder(picker) }
    }

    private var controls: [NSButton] { [open, picker, zoom].compactMap { $0 } }

    func show(
      _ model: InspectorTrailingControls, selection: InspectorTab?,
      sections: [InspectorMenuSection],
      isMaximized: Bool,
      environment: NativeViewContext
    ) {
      let prior = controls
      let newDirection = environment.layoutDirection == .rightToLeft
      let opener =
        sections.isEmpty
        ? nil
        : MacInspectorPullDown(
          title: "Open new", symbol: "plus", id: "inspector-open-new",
          populate: { menu, _ in Self.append(sections, to: menu) })
      install(&open, face: opener, environment: environment)
      install(
        &picker, face: Self.picker(for: model, selection: selection), environment: environment)
      let fullscreen = model.maximized.map { binding in
        MacInspectorFullScreen(
          isMaximized: isMaximized, escapesDocument: model.documents?.selected != nil,
          toggle: { binding.wrappedValue.toggle() })
      }
      install(&zoom, face: fullscreen, environment: environment)
      if prior != controls || newDirection != rightToLeft {
        rightToLeft = newDirection
        invalidateIntrinsicContentSize()
        needsLayout = true
      }
    }

    private func install<Face: MacInspectorCommand>(
      _ button: inout Face.Button?, face: Face?, environment: NativeViewContext
    ) {
      guard let face else {
        button?.removeFromSuperview()
        button = nil
        return
      }
      let control = button ?? face.makeButton()
      if button == nil {
        addSubview(control)
        button = control
      }
      face.update(control, in: environment)
    }

    override var intrinsicContentSize: NSSize {
      let count = CGFloat(controls.count)
      return NSSize(
        width: count * Self.side + max(0, count - 1) * Theme.Spacing.extraSmall, height: Self.side)
    }

    override func layout() {
      super.layout()
      let trailingInset = max(0, bounds.width - intrinsicContentSize.width)
      for (index, button) in controls.enumerated() {
        let offset = CGFloat(index) * (Self.side + Theme.Spacing.extraSmall)
        let leading = button === open ? 0 : trailingInset + offset
        button.place(
          in: NSRect(
            x: rightToLeft ? bounds.width - Self.side - leading : leading, y: 0,
            width: Self.side, height: Self.side))
      }
    }

    private static func picker(for model: InspectorTrailingControls, selection: InspectorTab?)
      -> MacInspectorPullDown
    {
      MacInspectorPullDown(
        title: "Select panel", symbol: "chevron.down", id: "inspector-select-panel"
      ) { menu, locale in
        menu.addItem(.sectionHeader(title: String(localized: "Panels", locale: locale)))
        let firstPanel = menu.numberOfItems
        MacTabMenu.append(
          model.panels.map { panel in
            .action(
              .init(title: model.label(panel), symbol: panel.systemImage) { model.select(panel) })
          }, to: menu)
        if let selection, let index = model.panels.firstIndex(of: selection) {
          menu.item(at: firstPanel + index)?.state = .on
        }
        guard let documents = model.documents, !documents.tabs.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Open Files", locale: locale)))
        let start = menu.numberOfItems
        let select = documents.select
        MacTabMenu.append(
          documents.tabs.map { tab in .action(.init(title: tab.detail) { select(tab.id) }) },
          to: menu)
        if let index = documents.tabs.firstIndex(where: { $0.id == documents.selected }) {
          menu.item(at: start + index)?.state = .on
        }
      }
    }

    private static func append(_ sections: [InspectorMenuSection], to menu: NSMenu) {
      for (index, section) in sections.enumerated() {
        if index > 0 { menu.addItem(.separator()) }
        if let title = section.title { menu.addItem(.sectionHeader(title: title)) }
        MacTabMenu.append(
          section.items.map { item in
            .action(
              .init(
                title: item.title, symbol: item.systemImage, enabled: item.isEnabled,
                run: item.action))
          }, to: menu)
      }
    }

  }

  @MainActor private protocol MacInspectorCommand {
    associatedtype Button: NSButton
    func makeButton() -> Button
    func update(_ button: Button, in environment: NativeViewContext)
  }

  private struct MacInspectorPullDown: MacInspectorCommand {
    let title: String.LocalizationValue
    let symbol: String
    let id: String
    let populate: (NSMenu, Locale) -> Void

    func makeButton() -> Button {
      let button = Button(frame: .zero, pullsDown: true)
      button.configureTabMenuFace(symbol, size: NSFont.systemFontSize, weight: .regular, id: id)
      button.menu?.delegate = button
      return button
    }

    func update(_ button: Button, in environment: NativeViewContext) {
      let label = String(localized: title, locale: environment.locale)
      if button.toolTip != label {
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.cell?.setAccessibilityLabel(label)
      }
      button.contentTintColor = ThemeColor.mutedText.resolve(in: environment)
      let locale = environment.locale
      button.populate = { populate($0, locale) }
    }

    final class Button: NSPopUpButton, NSMenuDelegate {
      var populate: ((NSMenu) -> Void)? { didSet { needsItems = true } }
      private var needsItems = true

      func menuNeedsUpdate(_ menu: NSMenu) {
        guard needsItems, let populate else { return }
        needsItems = false
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        populate(menu)
      }
    }
  }

  private struct MacInspectorFullScreen: MacInspectorCommand {
    let isMaximized: Bool
    let escapesDocument: Bool
    let toggle: () -> Void

    func makeButton() -> Button {
      let button = Button()
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .regular)
      button.setAccessibilityIdentifier("inspector-full-screen")
      button.cell?.setAccessibilityIdentifier("inspector-full-screen")
      button.target = button
      button.action = #selector(Button.activate)
      return button
    }

    func update(_ button: Button, in environment: NativeViewContext) {
      button.toggle = toggle
      let title = String(
        localized: isMaximized ? "Exit full screen" : "Full screen",
        locale: environment.locale)
      let help =
        isMaximized && escapesDocument
        ? String(localized: "Exit full screen (Esc)", locale: environment.locale) : title
      if button.accessibilityLabel() != title {
        button.image = NSImage(
          systemSymbolName: isMaximized
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
          accessibilityDescription: nil)
        button.setAccessibilityLabel(title)
        button.cell?.setAccessibilityLabel(title)
      }
      if button.toolTip != help {
        button.toolTip = help
        button.setAccessibilityHelp(help)
        button.cell?.setAccessibilityHelp(help)
      }
      button.contentTintColor = ThemeColor.mutedText.resolve(in: environment)
    }

    final class Button: NSButton {
      var toggle: (() -> Void)?
      @objc func activate() { toggle?() }
      override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        return sendAction(action, to: target)
      }
    }
  }
#endif
