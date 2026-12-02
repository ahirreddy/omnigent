#if os(macOS)
  import AppKit
  import SwiftUI

  extension InspectorTrailingControls {
    func macControls(_ sections: [InspectorMenuSection]) -> some View {
      HStack(spacing: Theme.Spacing.tiny) {
        if !sections.isEmpty {
          MacInspectorPullDown(
            title: "Open new", symbol: "plus", id: "inspector-open-new",
            populate: { menu, _ in Self.append(sections, to: menu) })
        }
        if let documents, !documents.tabs.isEmpty {
          MacInspectorPullDown(
            title: "Select panel", symbol: "chevron.down", id: "inspector-select-panel"
          ) { menu, locale in
            menu.addItem(.sectionHeader(title: String(localized: "Panels", locale: locale)))
            MacTabMenu.append(
              panels.map { panel in
                .action(.init(title: label(panel), symbol: panel.systemImage) { select(panel) })
              }, to: menu)
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: String(localized: "Open Files", locale: locale)))
            let start = menu.numberOfItems
            let selectDocument = documents.select
            MacTabMenu.append(
              documents.tabs.map { tab in
                .action(.init(title: tab.detail) { selectDocument(tab.id) })
              }, to: menu)
            if let index = documents.tabs.firstIndex(where: { $0.id == documents.selected }) {
              menu.item(at: start + index)?.state = .on
            }
          }
        }
        if let maximized {
          MacInspectorFullScreen(
            isMaximized: maximized.wrappedValue,
            escapesDocument: documents?.selected != nil,
            toggle: { maximized.wrappedValue.toggle() })
        }
      }.fixedSize()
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

  private struct MacInspectorPullDown: NSViewRepresentable {
    let title: String.LocalizationValue
    let symbol: String
    let id: String
    let populate: (NSMenu, Locale) -> Void

    func makeNSView(context: Context) -> Button {
      let button = Button(frame: .zero, pullsDown: true)
      button.configureTabMenuFace(symbol, size: NSFont.systemFontSize, weight: .regular, id: id)
      button.menu?.delegate = button
      return button
    }

    func updateNSView(_ button: Button, context: Context) {
      let label = String(localized: title, locale: context.environment.locale)
      if button.toolTip != label {
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.cell?.setAccessibilityLabel(label)
      }
      button.contentTintColor = NSColor(ThemeColor.mutedText.resolve(in: context.environment))
      let locale = context.environment.locale
      button.populate = { populate($0, locale) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
      CGSize(width: 20, height: 20)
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

  private struct MacInspectorFullScreen: NSViewRepresentable {
    let isMaximized: Bool
    let escapesDocument: Bool
    let toggle: () -> Void

    func makeNSView(context: Context) -> Button {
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

    func updateNSView(_ button: Button, context: Context) {
      button.toggle = toggle
      let title = String(
        localized: isMaximized ? "Exit full screen" : "Full screen",
        locale: context.environment.locale)
      let help =
        isMaximized && escapesDocument
        ? String(localized: "Exit full screen (Esc)", locale: context.environment.locale) : title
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
      button.contentTintColor = NSColor(ThemeColor.mutedText.resolve(in: context.environment))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
      CGSize(width: 20, height: 20)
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
