import Foundation
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

extension NestPickerSheet: PageContent {}
extension ShareSheet: PageContent {}

/// One visible window owns the account's background reads, sidebar prompts and their lifetimes.
final class ConnectedSidebarEffects {
  private var polling: InboxFeedsPolling?
  private let drafts = NativeObservation()
  private let groups = NativeObservation()
  private let forms = NativeObservation()
  private let alerts = NativeObservation()
  private let presentation = PageAdapterSheet()
  private weak var connection: ConnectionStore?
  private weak var model: SidebarModel?
  private var groupAccount: String?
  private var savedAccount: String?

  func update(_ window: ConnectedServerView) {
    let source = window.sidebarModel
    if source !== model || connection !== window.connection {
      stop()
      model = source
      connection = window.connection
      polling = InboxFeedsPolling(connection: window.connection)
      NestedDraftRetirement(connection: window.connection).observe(drafts)
      savedAccount = window.savedViewAccount
    }
    if groupAccount != window.groupSortAccount {
      groupAccount = window.groupSortAccount
      window.groupSortPruning.observe(groups)
    }
    let context = window.context
    forms.observe { [weak self] in self?.showForm(from: window, in: context) }
    alerts.observe { window.presentSidebarAlerts(in: context) }
  }

  func stop() {
    groups.cancel()
    drafts.cancel()
    forms.cancel()
    alerts.cancel()
    polling = nil
    presentation.dismiss()
    groupAccount = nil
    savedAccount = nil
    model = nil
    connection = nil
  }

  private func showForm(from window: ConnectedServerView, in context: NativeViewContext) {
    let source = window.sidebarModel
    let account = window.savedViewAccount
    if savedAccount != account {
      source.namingViewFor = nil
      source.deletedView = nil
      savedAccount = account
    }
    if let account, account == source.namingViewFor {
      presentation.show(
        SidebarSavedViewPrompt(model: source, account: account), id: account,
        layout: ("Save Sidebar View", CGSize(width: 360, height: 154)), in: context
      ) {
        if source.namingViewFor == account { source.namingViewFor = nil }
      }
    } else if let flow = source.projectSettings {
      presentation.show(
        window.projectSettingsSheet(flow), id: flow.id,
        layout: ("Project Settings", CGSize(width: 540, height: 610)), in: context
      ) {
        if source.projectSettings === flow { source.projectSettings = nil }
      }
    } else if let flow = source.nestPicker {
      presentation.show(
        window.nestPickerSheet(flow), id: ObjectIdentifier(flow),
        layout: ("Move Session", CGSize(width: 450, height: 540)), in: context
      ) {
        flow.close()
        if source.nestPicker === flow { source.nestPicker = nil }
      }
    } else if let share = source.share {
      presentation.show(
        window.sidebarShareSheet(share), id: ObjectIdentifier(share),
        layout: ("Share this session", CGSize(width: 550, height: 570)), in: context
      ) {
        if source.share === share { source.share = nil }
      }
    } else {
      presentation.dismiss()
    }
  }
}
