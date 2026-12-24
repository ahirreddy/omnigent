import Foundation
public import Observation
public import OmnigentCoreFFI

/// The review of what a newly connected host carries over.
@MainActor
@Observable
public final class ImportReviewStore {
  /// Where the review stands.
  public enum Phase: Equatable {
    case connecting
    case checking
    case loaded(ImportReview)
    case failed(String)
  }

  /// Where the review stands.
  public private(set) var phase = Phase.connecting
  /// The host.
  public let hostID: String

  private let core: ClientCore
  private let retryDelay: Duration

  init(core: ClientCore, hostID: String, retryDelay: Duration = .seconds(2)) {
    self.core = core
    self.hostID = hostID
    self.retryDelay = retryDelay
  }

  /// Reads the review.
  public func load() async {
    while !Task.isCancelled {
      if case .loaded = phase { return }
      do {
        let review = try await core.importReview(hostId: hostID)
        if review.online {
          phase = .loaded(review)
          return
        }
        phase = .connecting
      } catch {
        let failure = coreError(error)
        guard case .HttpStatus(409, _) = failure else {
          phase = .failed(failure.message)
          return
        }
        phase = .checking
      }
      guard await sleepIfNotCancelled(for: retryDelay) else { return }
    }
  }
}

extension ConnectionStore {
  /// The import review of `hostID`, a new store each time it shows.
  public func importReview(hostID: String) -> ImportReviewStore? {
    core.map { ImportReviewStore(core: $0, hostID: hostID) }
  }
}
