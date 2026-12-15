import Foundation
import Observation
import OmnigentPlatform
import OmnigentWorkspaceUI

/// Selection, paging and account-scoped disclosures live as long as this sidebar.
@Observable
final class SidebarMemory {
  let account: String?
  let store: UserDefaults
  var pins = SidebarGadgets.Snapshot()
  var bulk = SidebarBulkSelection()
  var inlineEdit = SidebarInlineEdit()
  var shownInProject: [String: Int] = [:]

  @ObservationIgnored lazy var autoLoads = SidebarAutoLoads()
  @ObservationIgnored lazy var behavior = SidebarBehavior()
  #if os(iOS)
    @ObservationIgnored lazy var mobileLayouts = SidebarSectionLayouts()
  #else
    @ObservationIgnored lazy var quickActions = StoredPreference(
      InterfacePreferences.sessionRowQuickActionsKey, default: true, store: store)
  #endif
  @ObservationIgnored lazy var expandedProjectIDs = disclosure(
    SidebarNavigationOrder.expandedProjectsKey)
  @ObservationIgnored lazy var collapsedSections = disclosure(
    SidebarNavigationOrder.collapsedSectionsKey)
  @ObservationIgnored lazy var harnessIcon = StoredPreference(
    InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default, store: store)
  @ObservationIgnored lazy var boardsEnabled = StoredPreference(
    InterfacePreferences.projectBoardKey, default: true, store: store)

  let dialogs = SessionDialogState()

  init(account: String?, store: UserDefaults = .standard) {
    self.account = account
    self.store = store
  }

  func value<Value>(_ path: ReferenceWritableKeyPath<SidebarMemory, Value>) -> NativeValue<Value> {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  private func disclosure(_ key: String) -> StoredPreference<String> {
    StoredPreference(
      SidebarNavigationOrder.scoped(key, account: account), default: "", store: store)
  }
}

/// Both the sidebar and project board present these requests from row and project menus.
@Observable
final class SessionDialogState {
  @ObservationIgnored var present: () -> Void = {}
  var renaming: SessionSummary? { didSet { if renaming != nil { present() } } }
  var renameText = ""
  var confirmingDelete: SessionSummary? { didSet { if confirmingDelete != nil { present() } } }
  var confirmingBulkDelete: [SessionSummary] = [] {
    didSet { if !confirmingBulkDelete.isEmpty { present() } }
  }
  var confirmingLeave: SessionSummary? { didSet { if confirmingLeave != nil { present() } } }
  var confirmingStop: SessionSummary? { didSet { if confirmingStop != nil { present() } } }
  var projectPrompt: ProjectPrompt? { didSet { if projectPrompt != nil { present() } } }
  var projectName = ""
  var confirmingProjectDelete: SessionProject? {
    didSet { if confirmingProjectDelete != nil { present() } }
  }

  func value<Value>(_ path: ReferenceWritableKeyPath<SessionDialogState, Value>) -> NativeValue<
    Value
  > {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  func show(
    in context: NativeViewContext, presenter: ProjectFormPresenter? = nil,
    rowInfo: [String: SessionRowInfo], sessions sessionsActions: SessionListActions,
    projects actions: SidebarActions, choices: [ProjectRunChoice] = [],
    deletedMany: @escaping () -> Void = {}
  ) {
    let sessions = SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.confirmingDelete),
      confirmingBulkDelete: value(\.confirmingBulkDelete),
      confirmingLeave: value(\.confirmingLeave),
      confirmingStop: value(\.confirmingStop), rowInfo: rowInfo,
      actions: sessionsActions, deletedMany: deletedMany)
    if sessions.present(in: context) { return }
    ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: value(\.confirmingProjectDelete), actions: actions,
      runChoices: choices
    ).present(in: context, presenter: presenter)
  }

}
