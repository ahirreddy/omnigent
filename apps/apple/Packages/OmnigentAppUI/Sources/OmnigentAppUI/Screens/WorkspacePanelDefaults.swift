import Foundation
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentWorkspaceUI

/// A user choice sets the next chat’s default. Opening a file also reveals its panel.
final class WorkspacePanelDefaults {
  private let choices = NativeObservation()
  private let documents = NativeObservation()
  private weak var owner: WorkspaceBrowserModel?

  func update(
    workspace: WorkspaceBrowserModel?, choice: NativeValue<WorkspacePanelDefault?>,
    defaults: UserDefaults = .standard
  ) {
    var initial = true
    choices.bind {
      choice.value
    } update: { selected in
      defer { initial = false }
      guard !initial, let selected, WorkspacePanelDefault.stored(in: defaults) != selected else {
        return
      }
      defaults.set(selected.rawValue, forKey: InterfacePreferences.workspacePanelKey)
    }
    guard workspace !== owner else { return }
    owner = workspace
    var attaching = true
    documents.bind {
      workspace?.document?.tabID
    } update: { opened in
      defer { attaching = false }
      // Returning to a session with a retained document is not a new open request.
      if attaching, choice.value == .collapsed { return }
      if opened != nil, choice.value != .open { choice.value = .open }
    }
  }

  func stop() {
    owner = nil
    choices.cancel()
    documents.cancel()
  }
}
