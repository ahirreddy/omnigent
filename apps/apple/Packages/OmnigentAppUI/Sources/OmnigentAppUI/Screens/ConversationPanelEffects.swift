import Foundation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The shell owns these reads on Mac, the conversation on iOS.
final class ConversationPanelEffects {
  private let reader = WorkspacePanelReader()
  private let defaults = WorkspacePanelDefaults()
  private let files = ChangedFilesFollower()
  private let workspaces = NativeObservation()
  private let turns = NativeObservation()
  private let browser = ConversationRead<ObjectIdentifier>()
  private var wasRunning = false
  private weak var store: ConversationStore?

  func update(_ chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    if store !== chat?.conversation { stop() }
    guard let chat else { return }
    store = chat.conversation
    let choice =
      kept?.panelChoice
      ?? NativeValue<WorkspacePanelDefault?>(
        get: { chat.local.panelRoute.choice }, set: { chat.local.panelRoute.choice = $0 })
    reader.update(chat: chat, kept: kept)
    workspaces.bind {
      chat.showsWorkspaceFiles
    } update: { [weak self] showsFiles in
      guard let self else { return }
      let workspace = showsFiles ? chat.workspace : nil
      defaults.update(
        workspace: kept == nil ? workspace : chat.workspace, choice: choice,
        defaults: chat.context.settingsDefaults)
      files.update(revision: chat.changedFilesRevision, workspace: workspace)
    }
    browser.update(chat.panel.map(ObjectIdentifier.init)) { _ in
      if let kept, kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
      await chat.panel?.loadBrowserTarget()
    }
    turns.bind {
      chat.conversation.isRunning
    } update: { [weak self] running in
      guard let self else { return }
      if wasRunning, !running {
        if chat.showsWorkspaceFiles { Task { await chat.panel?.refreshPullRequestsIfShown() } }
        Task { await chat.panel?.loadBrowserTarget() }
      }
      wasRunning = running
    }
  }

  func stop() {
    reader.stop()
    files.stop()
    defaults.stop()
    workspaces.cancel()
    browser.stop()
    turns.cancel()
    wasRunning = false
    store = nil
  }
}
