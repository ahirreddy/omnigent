#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacTabOverviewMenu: NSViewRepresentable {
    let state: TabsState
    let actions: TabActions
    let showAll: () -> Void

    func makeNSView(context: Context) -> Button { Button(frame: .zero, pullsDown: true) }

    func updateNSView(_ button: Button, context: Context) {
      button.configure(self, locale: context.environment.locale)
    }

    final class Button: NSPopUpButton, NSMenuDelegate {
      private var overview: MacTabOverviewMenu?
      private var needsItems = true
      private var locale = Locale.current

      override init(frame: NSRect, pullsDown flag: Bool) {
        super.init(frame: frame, pullsDown: flag)
        isBordered = false
        (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        addItem(withTitle: "")
        item(at: 0)?.image = NSImage(
          systemSymbolName: "chevron.down", accessibilityDescription: nil)
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        contentTintColor = .secondaryLabelColor
        synchronizeTitleAndSelectedItem()
        menu?.autoenablesItems = false
        menu?.delegate = self
        setAccessibilityIdentifier("tab-overview")
        cell?.setAccessibilityIdentifier("tab-overview")
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func configure(_ overview: MacTabOverviewMenu, locale: Locale) {
        let count = overview.state.tabs.count
        if self.overview?.state.tabs.count != count || self.locale != locale {
          let label = String(localized: "Tab overview, \(count) tabs", locale: locale)
          toolTip = String(localized: "Search and switch tabs", locale: locale)
          setAccessibilityLabel(label)
          cell?.setAccessibilityLabel(label)
        }
        self.locale = locale
        self.overview = overview
        needsItems = true
      }

      func menuNeedsUpdate(_ menu: NSMenu) {
        guard needsItems, let overview else { return }
        needsItems = false
        // A pull-down reserves its first item for the button face.
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        for tab in overview.state.tabs {
          let item = append(
            tab.displayTitle, tab.kind.systemImage, #selector(selectTab(_:)), to: menu)
          item.representedObject = tab.id
          item.state = tab.id == overview.state.selectedID ? .on : .off
        }
        if !overview.state.tabs.isEmpty { menu.addItem(.separator()) }
        _ = append(
          String(localized: "Show All Tabs", locale: locale), "square.grid.2x2",
          #selector(openOverview), to: menu)
        if overview.actions.reopenClosed != nil {
          _ = append(
            String(localized: "Reopen Closed Tab", locale: locale), "arrow.uturn.backward",
            #selector(reopenClosed), to: menu)
        }
        if !overview.state.recentlyClosed.isEmpty {
          menu.addItem(.separator())
          menu.addItem(.sectionHeader(title: String(localized: "Recently Closed", locale: locale)))
          for tab in overview.state.recentlyClosed.prefix(8) {
            let item = append(
              tab.displayTitle, tab.kind.systemImage, #selector(reopenTab(_:)), to: menu)
            item.representedObject = tab.id
            item.setAccessibilityIdentifier("reopen-tab-\(tab.id)")
            item.isEnabled = overview.actions.reopenTab != nil
          }
        }
      }

      private func append(_ title: String, _ symbol: String, _ action: Selector, to menu: NSMenu)
        -> NSMenuItem
      {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        menu.addItem(item)
        return item
      }

      @objc private func selectTab(_ item: NSMenuItem) {
        guard let overview, let id = item.representedObject as? String,
          overview.state.tabs.contains(where: { $0.id == id })
        else { return }
        overview.actions.select(id)
      }

      @objc private func reopenTab(_ item: NSMenuItem) {
        guard let overview, let id = item.representedObject as? String,
          overview.state.recentlyClosed.contains(where: { $0.id == id })
        else { return }
        overview.actions.reopenTab?(id)
      }

      @objc private func openOverview() { overview?.showAll() }
      @objc private func reopenClosed() { overview?.actions.reopenClosed?() }
    }
  }
#endif
