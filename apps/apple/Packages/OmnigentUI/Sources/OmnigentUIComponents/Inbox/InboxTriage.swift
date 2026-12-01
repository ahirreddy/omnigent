import Foundation

/// Presentation order and stable selection, independent of transport state.
nonisolated enum InboxTriage {
  struct Group {
    let title: String
    var items: [InboxItem]
  }

  static func items(
    _ items: [InboxItem], filter: InboxFilter, search: String, now: Date = .now,
    calendar: Calendar = .current
  ) -> [InboxItem] {
    filteredGroups(items, filter: filter, search: search, now: now, calendar: calendar).flatMap(
      \.items)
  }

  static func filteredGroups(
    _ items: [InboxItem], filter: InboxFilter, search: String, now: Date,
    calendar: Calendar = .current
  ) -> [Group] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if query.isEmpty && filter == .all { return groups(items, now: now, calendar: calendar) }
    let visible = items.filter { item in
      let matchesFilter: Bool
      switch filter {
      case .all: matchesFilter = true
      case .unread: matchesFilter = item.isUnread && !item.isUnresolved
      case .awaiting: matchesFilter = item.isUnresolved
      case .advisor: matchesFilter = item.suggestion?.isAdvisor == true
      }
      guard matchesFilter else { return false }
      guard !query.isEmpty else { return true }
      let text = [
        item.preview, item.sessionTitle, item.agentName, item.executionContext,
        item.decision?.title ?? "", item.comment?.author ?? "", item.comment?.path ?? "",
        item.comment?.body ?? "", item.suggestion?.title ?? "", item.suggestion?.body ?? "",
        item.automationFailure?.name ?? "", item.automationFailure?.reason ?? "",
      ]
      .joined(separator: " ")
      return text.localizedStandardContains(query)
    }
    return groups(visible, now: now, calendar: calendar)
  }

  /// The count pill's description, as the web: "2 approvals · 1 comment · 3 unread · 1 failed
  /// automation · 2 suggestions (1 unread)".
  static func summary(
    _ items: [InboxItem], unreadSuggestions: Int = 0, unreadSuggestionsCapped: Bool = false
  ) -> String {
    let requests = items.filter { $0.kind == .approval || $0.kind == .question }.count
    let comments = items.filter { $0.kind == .comment }.count
    let unread = items.filter { $0.kind == .unread }.count
    let failures = items.filter { $0.kind == .automationFailure }.count
    let suggestions = items.filter { $0.kind == .suggestion }.count
    var suggestionText: String?
    if suggestions > 0 {
      suggestionText = suggestions == 1 ? "1 suggestion" : "\(suggestions) suggestions"
      if unreadSuggestionsCapped {
        suggestionText? += " (\(unreadSuggestions)+ unread)"
      } else if unreadSuggestions > 0 {
        suggestionText? += " (\(unreadSuggestions) unread)"
      }
    }
    return [
      requests > 0 ? (requests == 1 ? "1 approval" : "\(requests) approvals") : nil,
      comments > 0 ? (comments == 1 ? "1 comment" : "\(comments) comments") : nil,
      unread > 0 ? "\(unread) unread" : nil,
      failures > 0
        ? (failures == 1 ? "1 failed automation" : "\(failures) failed automations") : nil,
      suggestionText,
    ]
    .compactMap { $0 }.joined(separator: " \u{00B7} ")
  }

  /// Newest first under the web's recency headers: "Just now" (five minutes), "Earlier today",
  /// "Yesterday", "This week" (six calendar days back) and "Older".
  static func groups(_ items: [InboxItem], now: Date = .now, calendar: Calendar = .current)
    -> [Group]
  {
    let today = calendar.startOfDay(for: now)
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
    let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
    func title(_ date: Date) -> String {
      if now.timeIntervalSince(date) < 5 * 60 { return "Just now" }
      if date >= today { return "Earlier today" }
      if date >= yesterday { return "Yesterday" }
      if date >= week { return "This week" }
      return "Older"
    }
    var groups: [Group] = []
    // A stable sort keeps same-time items in the adapter's order.
    let order = items.indices.sorted { first, second in
      let firstDate = items[first].date
      let secondDate = items[second].date
      return firstDate == secondDate ? first < second : firstDate > secondDate
    }
    for index in order {
      let item = items[index]
      let label = title(item.date)
      if groups.last?.title == label {
        groups[groups.count - 1].items.append(item)
      } else {
        groups.append(Group(title: label, items: [item]))
      }
    }
    return groups
  }

  static func selection(_ selected: String?, previous: [InboxItem], current: [InboxItem]) -> String?
  {
    if let retained = current.first(where: { $0.id == selected }) {
      let prior = previous.first { $0.id == selected }
      if prior?.isUnresolved != true || retained.isUnresolved { return retained.id }
    }
    let actionable = current.filter { $0.isUnresolved && !$0.isReadOnly }
    if let prior = previous.first(where: { $0.id == selected }), prior.decision == nil,
      let hydrated = actionable.first(where: { $0.sessionId == prior.sessionId })
    {
      return hydrated.id
    }
    if let selected, let index = previous.firstIndex(where: { $0.id == selected }) {
      let following = previous.dropFirst(index + 1).map(\.id)
      if let next = following.first(where: { id in actionable.contains { $0.id == id } }) {
        return next
      }
    }
    return actionable.first?.id ?? current.first?.id
  }

  static func move(_ selected: String?, by offset: Int, in items: [InboxItem]) -> String? {
    guard !items.isEmpty else { return nil }
    guard let index = items.firstIndex(where: { $0.id == selected }) else { return items.first?.id }
    return items[min(max(index + offset, 0), items.count - 1)].id
  }
}
