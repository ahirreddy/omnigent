#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Private pull request images on macOS", .serialized)
  struct MacPullRequestImageTests {
    private let address =
      "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"

    private func photo(in screen: OffscreenWindow<NSView>) -> MacChatImageView? {
      screen.allViews.compactMap { $0 as? MacChatImageView }.first { $0.photo != nil }
    }

    @Test("The PR description retries once, fits the thumbnail, and saves the original bytes")
    func retryAndSave() async throws {
      let bytes = try #require(TranscriptFixture.samplePNG)
      var reads: [String] = []
      let expiresAtPanel = EditedValue(Int.max)
      let reader = PullRequestImageReader(
        server: "https://example.org", user: "viewer", session: "current",
        pullRequest: PullRequestFixture.url,
        isCurrent: { SystemSideEffects.record.panelCount < expiresAtPanel.value },
        read: { address in
          reads.append(address)
          if reads.count == 1 { throw MarkdownImageError.unavailable }
          return bytes
        })
      var state = PullRequestFixture.detail
      state.body = "Before\n\n![A chart](\(address))\n\nAfter"
      let page = PullRequestImagePage(reader: reader, cache: ScopedImageCache())
      defer { page.update(reader: nil) }
      let screen = transcriptScreen { context in
        PullRequestDescriptionSection(
          state: state, extras: PullRequestSpy().extras, draft: .constant(nil)
        ).makeView(in: page.context(context))
      }
      defer { screen.close() }
      #expect(try await screen.waitUntil { try screen.shows("Try Again") })
      let retry = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHidden && $0.title == "Try Again"
        })
      try screen.click(retry)
      #expect(await screen.waitUntil { photo(in: screen) != nil })
      let image = try #require(photo(in: screen))
      #expect(image.photo?.document?.data == bytes && reads == [address, address])
      #expect(image.preview.accessibilityLabel() == "A chart")
      screen.window.layoutIfNeeded()
      let card = try #require(screen.allViews.compactMap { $0 as? MacPullRequestImage.Card }.first)
      #expect(await screen.waitUntil { abs(card.bounds.height - 60) < 0.5 })
      #expect(image.preview.frame.size == CGSize(width: 96, height: 60))
      #expect(try screen.shows("After"))
      #expect(image.preview.accessibilityPerformPress())
      let panel = try #require(screen.window.attachedSheet as? MacChatImagePanel)
      #expect(panel.title == "A chart")
      panel.cancelOperation(nil)
      try await checkSaving(image, bytes: bytes, screen: screen, expiresAtPanel: expiresAtPanel)
    }

    private func checkSaving(
      _ image: MacChatImageView, bytes: Data, screen: OffscreenWindow<NSView>,
      expiresAtPanel: EditedValue<Int>
    ) async throws {
      let destination = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: destination) }
      SystemSideEffects.answer(panel: .OK, panelURL: destination)
      #expect(image.save.accessibilityPerformPress())
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: destination.path) })
      #expect(try Data(contentsOf: destination) == bytes)
      try FileManager.default.removeItem(at: destination)
      expiresAtPanel.value = SystemSideEffects.record.panelCount + 1
      #expect(image.save.accessibilityPerformPress())
      #expect(SystemSideEffects.record.panelCount == expiresAtPanel.value)
      #expect(!FileManager.default.fileExists(atPath: destination.path))
      _ = image.preview.accessibilityPerformPress()
      #expect(screen.window.attachedSheet == nil)
    }

    @Test(
      "A late read from the previous account or repository cannot populate the current PR comment",
      arguments: [true, false])
    func changedPage(accountChanged: Bool) async throws {
      var pending: CheckedContinuation<Void, Never>?
      defer { pending?.resume() }
      let bytes = try #require(TranscriptFixture.samplePNG)
      let old = PullRequestImageReader(
        server: "https://example.org", user: "owner", session: "current",
        pullRequest: "https://example.org/sample/first/pull/7"
      ) { _ in
        await withCheckedContinuation { pending = $0 }
        return bytes
      }
      var received: [String] = []
      let next = PullRequestImageReader(
        server: "https://example.org", user: accountChanged ? "guest" : "owner", session: "current",
        pullRequest: accountChanged
          ? "https://example.org/sample/first/pull/7" : "https://example.org/sample/second/pull/7",
        readsThroughHost: true
      ) { address in
        received.append(address)
        throw MarkdownImageError.unavailable
      }
      let cache = ScopedImageCache()
      let comment = PullRequestCommentRow(
        id: "comment", author: "Reader", date: nil,
        body: "Before\n\n![A chart](\(address))\n\nAfter", url: nil)
      let page = PullRequestImagePage(reader: old, cache: cache)
      let card = PullRequestCommentCard(
        comment: comment, providerName: "Provider", hue: nil, open: nil)
      let root = NativeSlot(content: card.makeView(in: page.context(.init())))
      let screen = OffscreenWindow(root, width: 500, height: 420)
      defer { screen.close() }
      #expect(await screen.waitUntil { pending != nil })
      page.update(reader: next)
      root.content = card.makeView(in: page.context(.init()))
      #expect(try await screen.waitUntil { try screen.shows("Try Again") })
      pending?.resume()
      pending = nil
      await screen.settleTasks(limit: .milliseconds(50))
      #expect(received == [address] && photo(in: screen) == nil)
      #expect(try screen.shows("A chart"))
    }
  }
#endif
