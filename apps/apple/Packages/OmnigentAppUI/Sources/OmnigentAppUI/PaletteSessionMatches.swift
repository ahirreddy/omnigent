import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// The current search and recents can name sessions outside the sidebar, including archived ones.
@MainActor
final class PaletteSessionMatches {
  typealias Record = OmnigentCoreFFI.SessionSummary
  private var account: String?
  private var search: [String: Record] = [:]
  private var recents: [String: Record] = [:]

  func replace(_ records: [Record], recent: Bool, connection: ConnectionStore) {
    let current = connection.connectedServer?.accountId
    if current != account {
      search = [:]
      recents = [:]
      account = current
    }
    let matches = records.filter { connection.sessionList.session($0.id) == nil }
    let indexed = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if recent { recents = indexed } else { search = indexed }
  }

  func record(_ id: String, connection: ConnectionStore, includingActivity: Bool = true) -> Record?
  {
    let list = connection.sessionList
    let live = includingActivity ? list.session(id) : list.sessionWithoutActivity(id)
    if let live {
      search.removeValue(forKey: id)
      recents.removeValue(forKey: id)
      return live
    }
    guard account == connection.connectedServer?.accountId else { return nil }
    return search[id] ?? recents[id]
  }

  func row(_ id: String, connection: ConnectionStore) -> SidebarRowContent? {
    guard let core = record(id, connection: connection) else { return nil }
    let list = connection.sessionList
    let server = connection.connectedServer
    let singleUser = server?.mode == .localSingleUser
    // A header without an owner proves ownership only with the server's owner permission (4).
    let ownerLevel = core.permissionLevel != nil && core.canArchive
    let unknown = !singleUser && core.owner == nil && !ownerLevel
    let owned = singleUser || (core.owner.map { $0 == list.viewerID } ?? ownerLevel)
    var info = SidebarAdapter.rowInfo(
      core, isOwned: owned, environments: list.hostEnvironments,
      lookup: list.sessionWithoutActivity)
    info.ownerIsUnknown = unknown
    let unread = list.session(id) == nil ? core.reportedUnseen : list.isUnread(id)
    return SidebarRowContent(
      session: SidebarAdapter.summary(core, attention: list.attention(of: id), list: list),
      info: info, isUnread: unread)
  }
}
