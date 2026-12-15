import Foundation

enum InboxNavigationKey { case next, previous, search, primary, open }

struct InboxFeed {
  let groups: [InboxTriage.Group]
  let selection: String?
  let expanded: Set<String>
  let now: Date?
  let actions: InboxActions
  let paging: InboxFeedPaging
  let row: (InboxItem) -> InboxRow
  var focusRequest = 0
  let commandReturnSends: Bool
  var navigate: ((InboxNavigationKey) -> Void)?
}
