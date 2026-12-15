#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A tab switch updates the menu's source. UIKit requests its choices when the menu opens.
  struct MobileTabOverviewMenu: NativeControlConfiguration {
    let state: TabsState
    let actions: TabActions
    let showAll: () -> Void

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button {
      let button = Button(type: .system)
      button.setImage(UIImage(systemName: "chevron.down"), for: .normal)
      button.setPreferredSymbolConfiguration(
        UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold), forImageIn: .normal)
      button.tintColor = .secondaryLabel
      button.accessibilityIdentifier = "tab-overview"
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] completion in
          completion(button?.sections() ?? [])
        }
      ])
      return button
    }

    func refresh(_ button: Button, context: Context) {
      button.show(self, locale: context.environment.locale)
    }

    final class Button: UIButton {
      private var source: MobileTabOverviewMenu?
      private var locale = Locale.current

      func show(_ next: MobileTabOverviewMenu, locale: Locale) {
        if source?.state.tabs.count != next.state.tabs.count || self.locale != locale {
          accessibilityLabel = String(
            localized: "Tab overview, \(next.state.tabs.count) tabs", locale: locale)
          toolTip = String(localized: "Search and switch tabs", locale: locale)
        }
        source = next
        self.locale = locale
      }

      func sections() -> [UIMenu] {
        guard let source else { return [] }
        let open = source.state.tabs.map { tab in
          let id = tab.id
          return UIAction(
            title: tab.displayTitle, image: UIImage(systemName: tab.kind.systemImage),
            state: id == source.state.selectedID ? .on : .off
          ) { [weak self] _ in self?.source?.actions.select(id) }
        }
        var commands = [
          UIAction(
            title: String(localized: "Show All Tabs", locale: locale),
            image: UIImage(systemName: "square.grid.2x2")
          ) { [weak self] _ in self?.source?.showAll() }
        ]
        if source.actions.reopenClosed != nil {
          commands.append(
            UIAction(
              title: String(localized: "Reopen Closed Tab", locale: locale),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in self?.source?.actions.reopenClosed?() })
        }
        var groups = [
          UIMenu(options: .displayInline, children: open),
          UIMenu(options: .displayInline, children: commands),
        ]
        if !source.state.recentlyClosed.isEmpty {
          let recent = source.state.recentlyClosed.prefix(8).map { tab in
            let id = tab.id
            let action = UIAction(
              title: tab.displayTitle, image: UIImage(systemName: tab.kind.systemImage),
              attributes: source.actions.reopenTab == nil ? .disabled : []
            ) { [weak self] _ in self?.source?.actions.reopenTab?(id) }
            action.accessibilityIdentifier = "reopen-tab-\(id)"
            return action
          }
          groups.append(
            UIMenu(
              title: String(localized: "Recently Closed", locale: locale),
              options: .displayInline, children: recent))
        }
        return groups
      }
    }
  }
#endif
