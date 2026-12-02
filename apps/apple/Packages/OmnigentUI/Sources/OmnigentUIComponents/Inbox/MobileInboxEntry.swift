#if os(iOS)
  import UIKit

  nonisolated enum MobileInboxSection: Hashable, Sendable {
    case date(String)
    case paging
  }
  nonisolated enum MobileInboxEntry: Hashable, Sendable {
    case summary(String)
    case detail(String)
    case reply(String)
    case paging

    static func detail(for item: InboxItem) -> Self {
      if item.kind == .unread, item.decision == nil, item.comment == nil,
        item.suggestion == nil, item.automationFailure == nil
      {
        return .reply(item.id)
      }
      return .detail(item.id)
    }
  }

  extension MobileInboxEntry {
    var reuseIdentifier: String {
      switch self {
      case .summary: "summary"
      case .reply: "reply"
      case .detail, .paging: "hosted"
      }
    }
    var itemID: String? {
      switch self {
      case .summary(let id), .detail(let id), .reply(let id): id
      case .paging: nil
      }
    }
  }

  extension InboxFeed {
    var snapshot: NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry> {
      var snapshot = NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry>()
      for group in groups {
        let section = MobileInboxSection.date(group.title)
        snapshot.appendSections([section])
        let rows = group.items.flatMap { item -> [MobileInboxEntry] in
          expanded.contains(item.id)
            ? [.summary(item.id), .detail(for: item)] : [.summary(item.id)]
        }
        snapshot.appendItems(rows, toSection: section)
      }
      if offersPaging {
        snapshot.appendSections([.paging])
        snapshot.appendItems([.paging], toSection: .paging)
      }
      return snapshot
    }
  }
#endif
