import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Submitted forks belong to the window and account even when their sheets disappear.
@Observable
final class ForkRequests {
  struct Key: Hashable {
    let owner: String
    let source: String
    let cutoff: String?
    let recovery: Bool

    init(_ context: ForkContext, owner: String) {
      self.owner = owner
      source = context.source.id
      cutoff = context.upToResponseID
      recovery = context.kind == .anotherDirectory
    }
  }

  final class Pending {
    let key: Key
    let store: ForkStore
    weak var form: ForkFlow?

    init(key: Key, store: ForkStore, form: ForkFlow) {
      self.key = key
      self.store = store
      self.form = form
    }
  }

  enum NoticeKind { case creating, created, failed }

  struct Notice {
    let kind: NoticeKind
    let request: Pending
    let banner: TransientBanner
    let destination: String?

    var isUncertain: Bool {
      if case .uncertain = request.store.phase { return true }
      return false
    }
  }

  let owner: @MainActor () -> String?
  private var pending: [Key: Pending] = [:]
  private var notices: [Notice] = []

  init(owner: @escaping @MainActor () -> String? = { "" }) { self.owner = owner }

  var notice: Notice? { notices.first { $0.request.key.owner == owner() } }

  func start(_ context: ForkContext, owner: String, store: ForkStore, flow: ForkFlow) -> Pending {
    let key = Key(context, owner: owner)
    let request = Pending(key: key, store: store, form: flow)
    pending[key] = request
    return request
  }

  func attach(_ context: ForkContext, owner: String, to form: ForkFlow) -> ForkStore? {
    let key = Key(context, owner: owner)
    guard let request = pending[key] else {
      // Reopening a clone with a lost receipt keeps its existing retry acknowledgement.
      guard let index = notices.firstIndex(where: { $0.request.key == key && $0.isUncertain })
      else { return nil }
      return notices.remove(at: index).request.store
    }
    if let other = request.form, other !== form { other.cancel() }
    request.form = form
    notices.removeAll { $0.request === request }
    return request.store
  }

  func detach(_ store: ForkStore, from form: ForkFlow) {
    guard let request = pending.values.first(where: { $0.store === store && $0.form === form })
    else { return }
    request.form = nil
    notices.append(
      Notice(
        kind: .creating, request: request,
        banner: TransientBanner(message: "Creating session…"), destination: nil))
  }

  func finish(_ request: Pending, sessionID: String?, route: ForkResultRoute) {
    forget(request)
    notices.removeAll { $0.request === request }
    let warning: String?
    if case .forked(_, let error?) = request.store.phase {
      warning = "The fork was created but did not start: \(error.message)"
    } else {
      warning = nil
    }
    if let form = request.form, form.store === request.store, form.context != nil,
      request.key.owner == owner()
    {
      if let sessionID { form.completed(sessionID, warning: warning, route: route) }
      return
    }
    let message: String
    if let warning {
      message = warning
    } else if sessionID != nil {
      message = "Session created"
    } else if case .uncertain(let error) = request.store.phase {
      message = error.message
    } else {
      message =
        "Couldn’t create the session: \(request.store.errorMessage ?? "The host did not confirm the request.")"
    }
    if let form = request.form, form.store === request.store {
      form.cancel(acknowledgeUncertain: false)
    }
    let notice = Notice(
      kind: sessionID != nil && warning == nil ? .created : .failed, request: request,
      banner: TransientBanner(message: message, actionTitle: sessionID == nil ? nil : "Open"),
      destination: sessionID)
    // A long-running fork must not hide another fork's outcome.
    let position = notices.firstIndex { $0.kind == .creating } ?? notices.endIndex
    notices.insert(notice, at: position)
  }

  func dismiss(_ banner: TransientBanner) {
    guard
      let item = notices.first(where: {
        $0.banner.id == banner.id && $0.request.key.owner == owner()
      })
    else { return }
    if item.kind == .creating { forget(item.request) }
    notices.removeAll { $0.banner.id == banner.id }
  }

  func open(_ banner: TransientBanner, using show: (String) -> Void) {
    guard let item = notice, item.banner.id == banner.id, let id = item.destination else { return }
    dismiss(banner)
    show(id)
  }

  private func forget(_ request: Pending) {
    if pending[request.key] === request { pending[request.key] = nil }
  }
}

/// Reads only while drawing the notice, leaving the window's other views untouched.
struct ForkPresentation: ViewModifier {
  let window: ConnectedServerView

  var requests: ForkRequests { window.session.forkRequests }

  func body(content: Content) -> some View {
    let notice = requests.notice
    let banner = Binding(
      get: { notice?.banner },
      set: {
        if $0 == nil, let notice { requests.dismiss(notice.banner) }
      })
    let icon: String =
      switch notice?.kind {
      case .creating: "clock"
      case .failed: "exclamationmark.circle"
      case .created, nil: "checkmark.circle"
      }
    return content.transientBanner(
      banner, duration: notice?.kind == .created ? .seconds(10) : nil,
      symbol: icon, dismissible: true
    ) { requests.open($0, using: { window.session.tabs.showChat($0) }) }
    .sheet(isPresented: window.sidebarForkPresented) {
      if let fork = window.sidebarModel.fork.viewState {
        ForkSheet(state: fork, actions: window.sidebarForkActions)
      }
    }
  }
}
