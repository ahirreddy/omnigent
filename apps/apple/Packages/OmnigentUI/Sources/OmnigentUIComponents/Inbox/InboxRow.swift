import CoreGraphics
import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI

struct InboxRow {
  let item: InboxItem
  let now: Date?
  let actions: InboxActions
  let isSelected: Bool
  let select: () -> Void
  @NativeValue var isExpanded: Bool
  @NativeValue var reply: String
  var requestedReply: NativeValue<String?> = .constant(nil)
  var reviewingDecision = false

  func toggle() {
    select()
    isExpanded.toggle()
    if isExpanded, item.kind == .suggestion, item.isUnread { actions.markRead?(item) }
  }

  /// Standalone gallery rows and keyboard tests use the same native cells as the Inbox.
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InboxSingleRow(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

private final class InboxSingleRow: NativeSlot {
  private let observation = NativeObservation()

  func show(_ row: InboxRow, in context: NativeViewContext) {
    let state = InboxViewState(items: [row.item], now: row.now)
    let commandReturn = StoredPreference(
      ComposerPreferences.submitWithCommandReturnKey, default: false,
      store: context.settingsDefaults)
    observation.observe { [weak self] in
      let feed = InboxFeed(
        groups: [.init(title: "", items: state.items)],
        selection: row.isSelected ? row.item.id : nil,
        expanded: row.isExpanded ? [row.item.id] : [], now: row.now, actions: row.actions,
        paging: .init(state: state, actions: row.actions, filter: .all, hasItems: true),
        row: { _ in row }, commandReturnSends: commandReturn.value)
      self?.mount(feed, in: context)
    }
  }
}
