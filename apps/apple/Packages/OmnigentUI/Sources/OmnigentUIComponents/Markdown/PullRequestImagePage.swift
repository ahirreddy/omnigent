import SwiftUI

/// Holds the current PR's images while this detail page is mounted, including its other tabs.
struct PullRequestImagePage: ViewModifier {
  let reader: PullRequestImageReader?
  var cache: PullRequestImageCache = .shared
  @State private var page: PullRequestImageCache.Page?

  func body(content: Content) -> some View {
    content
      .environment(\.pullRequestImageReader, scopedReader)
      .onAppear { update() }
      .onChange(of: reader?.scope) { update() }
      .onDisappear { release() }
  }

  private var scopedReader: PullRequestImageReader? {
    guard var result = reader else { return nil }
    guard let page, page.scope == result.scope else {
      result.read = { _ in throw CancellationError() }
      return result
    }
    let original = result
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

  private func update() {
    guard page?.scope != reader?.scope else { return }
    release()
    if let reader { page = cache.retain(reader.scope) }
  }

  private func release() {
    if let page { cache.release(page) }
    page = nil
  }
}
