import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Where the Inbox's agent-posted items and automation failures lead.
extension ConnectedServerView {
  /// Opens New session with `prompt` as its draft, as an agent's action does; nothing is sent.
  func startSession(drafting prompt: String) {
    connection.creation()?.composerDrafts[""] = prompt
    selectionBinding.value = .newSession
  }

  /// Opens the Automations page on one automation.
  func openAutomation(_ automationID: String) {
    connection.pages?.requestedAutomationID = automationID
    selectionBinding.value = .automations
  }

  /// Opens an automation's page on its share sheet, as a session's managed-sharing notice does.
  func openAutomationSharing(_ automationID: String) {
    connection.pages?.requestedAutomationShare = true
    openAutomation(automationID)
  }
}
