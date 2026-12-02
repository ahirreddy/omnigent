import Foundation

/// Matching keeps the strip's order and lets each token match a separate field.
nonisolated struct TabOverviewQuery {
  private let tokens: [[Character]]

  init(_ query: String) {
    tokens = query.split(whereSeparator: \.isWhitespace).map { QuickPickField.fold(String($0)) }
  }

  var isEmpty: Bool { tokens.isEmpty }

  func matches(_ fields: [QuickPickField]) -> Bool {
    tokens.allSatisfy { token in fields.contains { $0.match(token) != nil } }
  }

  static func fields(for tab: TabItemState) -> [QuickPickField] {
    [tab.displayTitle, tab.subtitle, tab.link?.absoluteString, tab.kind.label]
      .compactMap(\.self).map { QuickPickField($0, weight: 1, strategy: .fuzzy) }
  }
}

#if os(iOS)
  /// The open grid folds its search fields once, on the first nonempty query for a set of tabs.
  struct TabOverviewSearchIndex {
    private var tabs: [TabItemState] = []
    private var fields: [[QuickPickField]] = []

    mutating func replaceTabs(_ tabs: [TabItemState]) {
      self.tabs = tabs
      fields = []
    }

    mutating func matches(_ text: String) -> [TabItemState] {
      let query = TabOverviewQuery(text)
      guard !query.isEmpty else { return tabs }
      if fields.count != tabs.count { fields = tabs.map(TabOverviewQuery.fields) }
      return tabs.indices.compactMap { query.matches(fields[$0]) ? tabs[$0] : nil }
    }
  }
#endif
