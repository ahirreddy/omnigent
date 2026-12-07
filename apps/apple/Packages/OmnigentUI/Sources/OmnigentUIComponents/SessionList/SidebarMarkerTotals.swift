extension SessionRowInfo {
  nonisolated var disconnectedMarker: SidebarMarker { isSandboxOff ? .sandboxOff : .disconnected }
}

extension SidebarMarker {
  nonisolated static func hidden(_ row: SidebarRowContent) -> Self? {
    if let marker = activity(
      row.session.attention, backgroundOnly: row.info.backgroundOnly, unread: row.isUnread,
      requests: row.requests ?? 1)
    {
      return marker
    }
    if row.info.isDisconnected { return row.info.disconnectedMarker }
    return row.session.attention == .unread || row.isUnread ? .unread : nil
  }
}

/// The strongest hidden status, with decision counts combined across the group.
nonisolated struct SidebarMarkerTotals {
  private var requests = 0
  private var counts: [SidebarMarker: Int] = [:]

  mutating func add(_ marker: SidebarMarker?, count: Int) {
    guard let marker else { return }
    if case .needsYou(let pending) = marker {
      requests += max(1, pending) * count
    } else {
      counts[marker, default: 0] += count
    }
  }

  var strongest: SidebarMarker? {
    if requests > 0 { return .needsYou(requests: requests) }
    return [SidebarMarker.working, .background, .failed, .disconnected, .unread, .sandboxOff].first
    {
      counts[$0, default: 0] > 0
    }
  }
}
