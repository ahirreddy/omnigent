#if os(macOS)
  import Foundation

  enum MacTabOverviewRow: Hashable {
    enum ID: Hashable, Sendable {
      case tab(String)
      case newTab, heading
      case closed(String)
      case reopen
    }

    case tab(TabItemState)
    case newTab, heading
    case closed(TabItemState)
    case reopen

    var id: ID {
      switch self {
      case .tab(let tab): .tab(tab.id)
      case .newTab: .newTab
      case .heading: .heading
      case .closed(let tab): .closed(tab.id)
      case .reopen: .reopen
      }
    }

    var title: String {
      switch self {
      case .tab(let tab), .closed(let tab): tab.displayTitle
      case .heading: String(localized: "Recently Closed")
      case .newTab: String(localized: "New Tab")
      case .reopen: String(localized: "Reopen Closed Tab")
      }
    }

    var identifier: String {
      switch self {
      case .tab(let tab): "tab-overview-row-\(tab.id)"
      case .newTab: "tab-overview-new"
      case .heading: "tab-overview-recently-closed"
      case .closed(let tab): "reopen-tab-\(tab.id)"
      case .reopen: "tab-overview-reopen"
      }
    }

    static func rows(matches: [TabItemState], closed: [TabItemState], canReopen: Bool) -> [Self] {
      var rows = matches.map(Self.tab)
      rows.append(.newTab)
      if canReopen, !closed.isEmpty {
        rows.append(.heading)
        // Restored histories can repeat an ID. Reopen resolves its newest occurrence.
        var seen: Set<String> = []
        for tab in closed where seen.insert(tab.id).inserted {
          rows.append(.closed(tab))
          if seen.count == 10 { break }
        }
        rows.append(.reopen)
      }
      return rows
    }

    @MainActor
    func activate(with actions: TabActions, dismiss: () -> Void) {
      switch self {
      case .tab(let tab): actions.select(tab.id)
      case .newTab: actions.newTab()
      case .closed(let tab):
        guard let reopen = actions.reopenTab else { return }
        reopen(tab.id)
      case .reopen:
        guard let reopen = actions.reopenClosed else { return }
        reopen()
      case .heading: return
      }
      dismiss()
    }
  }
#endif
