import Foundation

@MainActor
protocol DraftMentionEditing: AnyObject {
  var mentions: [String] { get set }
}

/// Registers chip edits in the window's ordinary Undo history and forgets them when a draft ends.
@MainActor
final class DraftMentionHistory {
  private let managers = NSHashTable<UndoManager>.weakObjects()

  func remove(_ path: String, from draft: any DraftMentionEditing, using manager: UndoManager?) {
    guard let index = draft.mentions.firstIndex(of: path) else { return }
    change(present: false, using: manager) { [weak draft] present in
      guard let draft, draft.mentions.contains(path) != present else { return false }
      if present {
        draft.mentions.insert(path, at: min(index, draft.mentions.count))
      } else {
        draft.mentions.removeAll { $0 == path }
      }
      return true
    }
  }

  private func change(
    present: Bool, using manager: UndoManager?, edit: @escaping @MainActor (Bool) -> Bool
  ) {
    guard edit(present), let manager else { return }
    managers.add(manager)
    manager.registerUndo(withTarget: self) { [weak manager] history in
      history.change(present: !present, using: manager, edit: edit)
    }
    manager.setActionName("Remove Mention")
  }

  func reset() {
    for manager in managers.allObjects { manager.removeAllActions(withTarget: self) }
    managers.removeAllObjects()
  }
}

extension ComposerStore: DraftMentionEditing {}
extension LaunchCompletionsStore: DraftMentionEditing {}
