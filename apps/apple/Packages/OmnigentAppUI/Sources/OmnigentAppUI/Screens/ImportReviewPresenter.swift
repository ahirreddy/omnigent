import CoreGraphics
import Foundation
public import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Servers whose desktop onboarding just connected this Mac as a host, so their window reviews
/// what the host carries over (the web's `requestImportReview` after onboarding).
@MainActor
@Observable
public final class ImportReviewRequests {
  /// The app's requests.
  public static let shared = ImportReviewRequests()
  private var servers: Set<String> = []

  /// Asks `serverURL`'s window for the review.
  public func request(_ serverURL: String) { servers.insert(Self.key(serverURL)) }

  /// Whether `serverURL`'s window owes a review.
  public func isRequested(_ serverURL: String) -> Bool { servers.contains(Self.key(serverURL)) }

  /// The review was shown.
  public func done(_ serverURL: String) { servers.remove(Self.key(serverURL)) }

  private static func key(_ url: String) -> String {
    var key = url.lowercased()
    while key.hasSuffix("/") { key.removeLast() }
    return key
  }
}

/// The review's per-device memory, as the web's `omnigent:imports-reviewed:<host>`: Confirm and
/// closing both count, and a host reviewed here is never reviewed again.
enum ImportReviewMemory {
  static func key(_ hostID: String) -> String { "omnigent:imports-reviewed:\(hostID)" }

  static func isReviewed(_ hostID: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: key(hostID)) != nil
  }

  static func markReviewed(_ hostID: String, defaults: UserDefaults = .standard) {
    defaults.set(Date.now.ISO8601Format(), forKey: key(hostID))
  }
}

extension ImportReviewStore.Phase {
  /// The review's view state.
  var view: ImportReviewPhase {
    switch self {
    case .connecting: .connecting
    case .checking: .checking
    case .failed(let message): .failed(message)
    case .loaded(let review):
      .loaded(
        hostName: review.hostName,
        harnesses: review.harnesses.map {
          ImportReviewHarnessState(
            id: $0.harness, label: $0.label, credential: $0.credential,
            mcpServers: $0.mcpServers, skills: $0.skills, plugins: $0.plugins,
            notices: $0.notices)
        })
    }
  }
}

/// Shows the import review over a server's window when onboarding asked for it, the server has
/// `import_review` on, and this Mac's host wasn't reviewed here before.
final class ImportReviewPresenter {
  let connection: ConnectionStore
  private let requests = NativeObservation()
  private let phase = NativeObservation()
  private var sheet: NativeSheet?
  private var load: Task<Void, Never>?
  private var store: ImportReviewStore?

  init(connection: ConnectionStore) { self.connection = connection }

  func update(in context: NativeViewContext) {
    requests.bind { [connection] () -> String? in
      guard let server = connection.connectedServer?.baseUrl,
        connection.pages?.offered?.importReview == true,
        ImportReviewRequests.shared.isRequested(server)
      else { return nil }
      return server
    } update: { [weak self] server in
      guard let self, let server, self.sheet == nil else { return }
      self.present(for: server, in: context)
    }
  }

  private func present(for server: String, in context: NativeViewContext) {
    guard let host = connection.sessionList.thisMachineHostID(),
      !ImportReviewMemory.isReviewed(host)
    else {
      ImportReviewRequests.shared.done(server)
      return
    }
    guard let review = connection.importReview(hostID: host) else { return }
    store = review
    sheet = context.presentSheet(
      "Your setup is ready", size: CGSize(width: 520, height: 520),
      showsDone: false,
      onDismiss: { [weak self, weak review] in
        guard let self, let review, self.store === review else { return }
        self.sheet = nil
        self.stopReview()
        ImportReviewMemory.markReviewed(host)
        ImportReviewRequests.shared.done(server)
      },
      content: { [phase] values in
        let slot = NativeSlot(frame: .zero)
        phase.bind {
          review.phase.view
        } update: { [weak slot] latest in
          guard let slot else { return }
          let form = ImportReviewView(
            phase: latest,
            seeMore: context.openSettingsAt.map { open in
              {
                values.dismiss()
                open(.server(url: server, pane: .harnesses))
              }
            }, confirm: values.dismiss)
          if let view = slot.content {
            form.update(view, in: values)
          } else {
            slot.content = form.makeView(in: values)
          }
        }
        return slot
      })
    if sheet != nil { load = Task { await review.load() } } else { stopReview() }
  }

  private func stopReview() {
    phase.cancel()
    load?.cancel()
    load = nil
    store = nil
  }

  func stop() {
    requests.cancel()
    stopReview()
    sheet?.dismiss()
    sheet = nil
  }

  isolated deinit { load?.cancel() }
}
