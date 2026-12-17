import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
    var reportStartFailure: (@MainActor (String) -> Void)?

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

  private let presentsBanners: Bool

  init(presentsBanners: Bool = false, owner: @escaping @MainActor () -> String? = { "" }) {
    self.presentsBanners = presentsBanners
    self.owner = owner
  }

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

  /// An acknowledged copy can open even while the host is creating a worktree.
  func created(_ request: Pending, sessionID: String, route: ForkResultRoute) {
    forget(request)
    notices.removeAll { $0.request === request }
    if let form = attachedForm(request) {
      let destination = form.completed(sessionID, route: route)
      if !presentsBanners { request.reportStartFailure = destination.report }
      return
    }
    releaseForm(request)
    publish(request, kind: .created, message: "Session created", destination: sessionID)
  }

  func finish(_ request: Pending, sessionID: String?) {
    if let sessionID {
      guard case .forked(_, let error?) = request.store.phase else { return }
      let warning = "The fork was created but did not start: \(error.message)"
      if let report = request.reportStartFailure, request.key.owner == owner() {
        report(warning)
      } else {
        // The source chat may be gone. The window can always reopen the existing copy.
        notices.removeAll { $0.request === request }
        publish(request, kind: .failed, message: warning, destination: sessionID)
      }
      return
    }
    forget(request)
    notices.removeAll { $0.request === request }
    guard attachedForm(request) == nil else { return }
    let message: String
    if case .uncertain(let error) = request.store.phase {
      message = error.message
    } else {
      message =
        "Couldn’t create the session: \(request.store.errorMessage ?? "The host did not confirm the request.")"
    }
    releaseForm(request)
    publish(request, kind: .failed, message: message, destination: nil)
  }

  private func attachedForm(_ request: Pending) -> ForkFlow? {
    guard let form = request.form, form.store === request.store, form.context != nil,
      request.key.owner == owner()
    else { return nil }
    return form
  }

  private func releaseForm(_ request: Pending) {
    if let form = request.form, form.store === request.store {
      form.cancel(acknowledgeUncertain: false)
    }
  }

  private func publish(
    _ request: Pending, kind: NoticeKind, message: String, destination: String?
  ) {
    let notice = Notice(
      kind: kind, request: request,
      banner: TransientBanner(message: message, actionTitle: destination == nil ? nil : "Open"),
      destination: destination)
    let position = notices.firstIndex { $0.kind == .creating } ?? notices.endIndex
    notices.insert(notice, at: position)
  }

  func dismiss(_ banner: TransientBanner) {
    guard
      let item = notices.first(where: {
        $0.banner.id == banner.id && $0.request.key.owner == owner()
      })
    else { return }
    notices.removeAll { $0.banner.id == item.banner.id }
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
extension ForkSheet: PageContent {}

extension ForkRequests {
  var currentBanner: NativeValue<TransientBanner?> {
    NativeValue(
      get: { [weak self] in
        guard let notice = self?.notice else { return nil }
        var banner = notice.banner
        banner.persists = notice.kind != .created
        switch notice.kind {
        case .creating: banner.symbol = "clock"
        case .failed: banner.symbol = "exclamationmark.circle"
        case .created: break
        }
        return banner
      },
      set: { [weak self] next in
        if next == nil, let notice = self?.notice { self?.dismiss(notice.banner) }
      })
  }
}
