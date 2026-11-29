import Foundation

/// Images shared by the open PR pages. The last page releases its scope, including pending reads.
@MainActor
final class PullRequestImageCache {
  static let shared = PullRequestImageCache()

  struct Page: Hashable {
    let scope: [String]
    let generation = UUID()
  }

  private struct Key: Hashable {
    let page: Page
    let address: String
  }

  private struct Pending {
    let read: @MainActor () async throws -> Data
    var waiters: [CheckedContinuation<Data, any Error>]
  }

  private let maxImages: Int
  private let maxBytes: Int
  private var holders: [[String]: (page: Page, count: Int)] = [:]
  private var kept: [(key: Key, data: Data)] = []
  private var keptBytes = 0
  private var queue: [Key] = []
  private var pending: [Key: Pending] = [:]
  private var running: [Key: Task<Void, Never>] = [:]

  init(maxImages: Int = 50, maxBytes: Int = 64 * 1_024 * 1_024) {
    self.maxImages = maxImages
    self.maxBytes = maxBytes
  }

  func retain(_ scope: [String]) -> Page {
    let holder = holders[scope]
    let page = holder?.page ?? Page(scope: scope)
    holders[scope] = (page, (holder?.count ?? 0) + 1)
    return page
  }

  func release(_ page: Page) {
    guard let holder = holders[page.scope], holder.page == page else { return }
    if holder.count > 1 {
      holders[page.scope] = (page, holder.count - 1)
      return
    }
    holders.removeValue(forKey: page.scope)
    kept.removeAll {
      guard $0.key.page == page else { return false }
      keptBytes -= $0.data.count
      return true
    }
    queue.removeAll { $0.page == page }
    for key in pending.keys.filter({ $0.page == page }) {
      running[key]?.cancel()
      for waiter in pending.removeValue(forKey: key)?.waiters ?? [] {
        waiter.resume(throwing: CancellationError())
      }
    }
  }

  func forget(_ address: String, on page: Page) {
    let key = Key(page: page, address: address)
    if let index = kept.firstIndex(where: { $0.key == key }) {
      keptBytes -= kept.remove(at: index).data.count
    }
  }

  func image(_ address: String, on page: Page, read: @escaping @MainActor () async throws -> Data)
    async throws -> Data
  {
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    let key = Key(page: page, address: address)
    if let index = kept.firstIndex(where: { $0.key == key }) {
      let hit = kept.remove(at: index)
      kept.append(hit)
      return hit.data
    }
    let data: Data = try await withCheckedThrowingContinuation { waiter in
      if pending[key] != nil {
        pending[key]?.waiters.append(waiter)
      } else {
        pending[key] = Pending(read: read, waiters: [waiter])
        queue.append(key)
        startReads()
      }
    }
    try Task.checkCancellation()
    guard holders[page.scope]?.page == page else { throw CancellationError() }
    return data
  }

  private func startReads() {
    while running.count < 2, !queue.isEmpty {
      let key = queue.removeFirst()
      guard let read = pending[key]?.read else { continue }
      running[key] = Task {
        do {
          let bytes = try await read()
          finish(key, result: .success(bytes))
        } catch {
          finish(key, result: .failure(error))
        }
      }
    }
  }

  private func finish(_ key: Key, result: Result<Data, any Error>) {
    running.removeValue(forKey: key)
    if let request = pending.removeValue(forKey: key) {
      if case .success(let bytes) = result, bytes.count <= maxBytes, maxImages > 0 {
        kept.append((key, bytes))
        keptBytes += bytes.count
        while kept.count > maxImages || keptBytes > maxBytes {
          keptBytes -= kept.removeFirst().data.count
        }
      }
      for waiter in request.waiters { waiter.resume(with: result) }
    }
    startReads()
  }
}
