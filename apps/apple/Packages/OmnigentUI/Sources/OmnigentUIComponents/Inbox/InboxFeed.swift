import SwiftUI

enum InboxNavigationKey { case next, previous, search, primary, open }

struct InboxFeed {
  let groups: [InboxTriage.Group]
  let selection: String?
  let expanded: Set<String>
  let now: Date?
  let actions: InboxActions
  let offersPaging: Bool
  let row: (InboxItem) -> InboxRow
  let paging: AnyView
  var focusRequest = 0
  #if os(iOS)
    @AppStorage(ComposerPreferences.submitWithCommandReturnKey) var commandReturnSends = false
  #endif
  var navigate: ((InboxNavigationKey) -> Void)?
}
