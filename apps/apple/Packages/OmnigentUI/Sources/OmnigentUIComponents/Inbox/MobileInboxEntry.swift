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
    case approval(String)
    case paging

    @MainActor static func detail(for item: InboxItem, reviewed: [String: String]) -> Self {
      if let decision = item.decision, reviewed[item.id] != decision.id,
        item.inlineApproval != nil
      {
        return .approval(item.id)
      }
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
      case .approval: "approval"
      case .detail, .paging: "hosted"
      }
    }
    var itemID: String? {
      switch self {
      case .summary(let id), .detail(let id), .reply(let id), .approval(let id): id
      case .paging: nil
      }
    }
  }

  extension InboxItem {
    @MainActor var inlineApproval: DecisionSummary? {
      guard let card = decision, case .approval = card.kind, !card.isMirrored, !card.needsBrowser,
        isUnresolved
      else { return nil }
      switch phase {
      case .pending, .failed:
        let summary = DecisionSummary(card)
        return summary.answersInline ? summary : nil
      case .resolving, .answered: return nil
      }
    }
  }

  extension InboxFeed {
    func snapshot(reviewed: [String: String]) -> NSDiffableDataSourceSnapshot<
      MobileInboxSection, MobileInboxEntry
    > {
      var snapshot = NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry>()
      for group in groups {
        let section = MobileInboxSection.date(group.title)
        snapshot.appendSections([section])
        let rows = group.items.flatMap { item -> [MobileInboxEntry] in
          expanded.contains(item.id)
            ? [.summary(item.id), .detail(for: item, reviewed: reviewed)] : [.summary(item.id)]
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
