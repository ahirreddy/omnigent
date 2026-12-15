import Foundation
import OmnigentPlatform

/// The detail controller owns this reader while any tab on the page can display its images.
final class PullRequestImagePage {
  private var reader: PullRequestImageReader?
  private let cache: ScopedImageCache
  private var page: ScopedImageCache.Page?

  init(reader: PullRequestImageReader?, cache: ScopedImageCache = .shared) {
    self.cache = cache
    update(reader: reader)
  }

  isolated deinit {
    if let page { cache.release(page) }
  }

  func update(reader: PullRequestImageReader?) {
    self.reader = reader
    guard page?.scope != reader?.scope else { return }
    if let page { cache.release(page) }
    page = reader.map { cache.retain($0.scope) }
  }

  func context(_ parent: NativeViewContext) -> NativeViewContext {
    parent.setting(\.pullRequestImageReader, scopedReader)
  }

  private var scopedReader: PullRequestImageReader? {
    guard var result = reader else { return nil }
    guard let page, page.scope == result.scope else {
      result.read = { _ in throw CancellationError() }
      return result
    }
    let original = result
    let cache = cache
    result.generation = page.generation
    result.forget = { cache.forget($0, on: page) }
    result.read = { address in
      guard original.isCurrent() else { throw CancellationError() }
      let data = try await cache.image(address, on: page) {
        guard original.isCurrent() else { throw CancellationError() }
        let data = try await original.read(address)
        guard original.isCurrent() else { throw CancellationError() }
        return data
      }
      guard original.isCurrent() else { throw CancellationError() }
      return data
    }
    return result
  }

}
