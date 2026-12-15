import CoreGraphics
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

@MainActor
struct TabThumbnailsTests {
  @Test func keepsTheLatestPicturePerTab() throws {
    let thumbnails = TabThumbnails(capacity: 3)
    let first = try picture(width: 4)
    let second = try picture(width: 8)
    thumbnails.store(first, for: "a")
    thumbnails.store(second, for: "a")
    #expect(thumbnails.image(for: "a")?.width == 8)
    #expect(thumbnails.image(for: "b") == nil)
  }

  @Test func dropsTheLeastRecentlyCapturedPastCapacity() throws {
    let thumbnails = TabThumbnails(capacity: 2)
    thumbnails.store(try picture(width: 1), for: "a")
    thumbnails.store(try picture(width: 1), for: "b")
    // Capturing "a" again makes "b" the oldest.
    thumbnails.store(try picture(width: 1), for: "a")
    thumbnails.store(try picture(width: 1), for: "c")
    #expect(thumbnails.image(for: "a") != nil)
    #expect(thumbnails.image(for: "b") == nil)
    #expect(thumbnails.image(for: "c") != nil)
  }

  @Test func forgetsAClosedTab() throws {
    let thumbnails = TabThumbnails(capacity: 2)
    thumbnails.store(try picture(width: 1), for: "a")
    thumbnails.remove("a")
    thumbnails.store(try picture(width: 1), for: "b")
    thumbnails.store(try picture(width: 1), for: "c")
    #expect(thumbnails.image(for: "a") == nil)
    #expect(thumbnails.image(for: "b") != nil)
  }

  @Test func scaleKeepsTheLongestSideWithinBounds() {
    let thumbnails = TabThumbnails(longestSide: 1_000)
    // An iPhone screen: 874 pt tall draws at about 1.14x, not the screen's 3x.
    let phone = thumbnails.scale(for: CGSize(width: 402, height: 874), screenScale: 3)
    #expect(abs(phone * 874 - 1_000) < 0.5)
    // A small window never draws above the screen's scale.
    #expect(thumbnails.scale(for: CGSize(width: 200, height: 300), screenScale: 2) == 2)
    #expect(thumbnails.scale(for: .zero, screenScale: 2) == 1)
  }

  #if os(iOS)
    @Test func windowsDoNotShareTabPictures() throws {
      let first = TabPreviewCapture()
      let second = TabPreviewCapture()
      let signedOut = TabPreviewCapture(enabled: false)
      first.store(try picture(width: 3), for: "shared")
      second.store(try picture(width: 4), for: "shared")
      signedOut.store(try picture(width: 5), for: "shared")
      #expect(first.image(for: "shared")?.width == 3)
      #expect(second.image(for: "shared")?.width == 4)
      #expect(signedOut.image(for: "shared") == nil)
      first.clear()
      #expect(first.image(for: "shared") == nil)
      #expect(second.image(for: "shared")?.width == 4)
      second.forget("shared")
      #expect(second.image(for: "shared") == nil)
    }

    @Test func reusedNativeCardClearsRestrictedAndExpiredPictures() throws {
      let capture = TabPreviewCapture()
      let stored = try picture(width: 4)
      capture.store(stored, for: "one")
      var environment = NativeViewContext()
      environment.tabPreviewCapture = capture
      let card = MobileTabGridCell(frame: CGRect(x: 0, y: 0, width: 160, height: 280))
      var tab = TabItemState(id: "one", kind: .chat, title: "One")
      card.apply(tab, selected: true, environment: environment)
      #expect(card.picture.cached === stored)
      tab.viewMode = .terminal
      card.apply(tab, selected: true, environment: environment)
      #expect(card.picture.cached == nil)
      tab.viewMode = .chat
      tab.kind = .browser
      card.apply(tab, selected: false, environment: environment)
      #expect(card.picture.cached == nil)
      tab.kind = .chat
      card.apply(tab, selected: false, environment: environment)
      #expect(card.picture.cached === stored)
      capture.clear()
      card.apply(tab, selected: false, environment: environment)
      #expect(card.picture.cached == nil)
      card.prepareForReuse()
      #expect(card.tabID == nil && card.open == nil && card.close == nil)
    }

    @Test func externalSurfacesUsePlaceholders() {
      let external: Set<TabKind> = [
        .browser, .agentBrowser, .remoteBrowser, .terminal, .agentTerminal, .extensionPage, .grid,
      ]
      #expect(TabKind.allCases.filter { !$0.allowsOverviewPicture }.count == external.count)
      #expect(external.allSatisfy { !$0.allowsOverviewPicture })
      #expect(TabKind.chat.allowsOverviewPicture)
    }
  #endif

  private func picture(width: Int) throws -> CGImage {
    let bitmap = unsafe CGContext(
      data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    let context = try #require(bitmap)
    context.setFillColor(gray: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: 1))
    return try #require(context.makeImage())
  }
}
