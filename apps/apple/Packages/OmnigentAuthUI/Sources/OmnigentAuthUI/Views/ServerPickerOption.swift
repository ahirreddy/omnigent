/// Display and accessibility text for the same server choice on both platforms.
struct ServerPickerOption: Equatable {
  let title: String
  let subtitle: String?
  let systemImage: String
  let isManaged: Bool
  let badge: String?
  let subtitleIsError: Bool

  init(managed server: ManagedServerEntry) {
    title = ServerText.escaped(server.displayName, limit: 80)
    subtitle = server.authority == server.displayName ? nil : server.authority
    systemImage = "building.2"
    isManaged = true
    badge = nil
    subtitleIsError = false
  }

  init(url: String, reachability: ServerReachability?, isLastUsed: Bool) {
    let status = RecentStatus(url: url, reachability: reachability, isLastUsed: isLastUsed)
    title = status.title
    subtitle = status.subtitle
    systemImage = status.systemImage
    isManaged = false
    badge = status.badge
    subtitleIsError = status.isError
  }

  var identifier: String { isManaged ? "auth.managed-server" : "auth.recent-server" }

  var accessibilityLabel: String {
    var label = title
    if let badge { label += ", \(badge)" }
    if let subtitle { label += ", \(subtitle)" }
    if isManaged { label += ", managed by your organization" }
    return label
  }
}
