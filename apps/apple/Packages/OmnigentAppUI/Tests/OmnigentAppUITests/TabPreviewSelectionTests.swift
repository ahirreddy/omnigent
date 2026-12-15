#if os(iOS)
  import UIKit
  import Testing

  @testable import OmnigentAppUI
  @testable import OmnigentUIComponents

  @MainActor
  struct TabPreviewSelectionTests {
    @Test func replacingInAnotherWindowDropsTheOldPicture() throws {
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "viewer")
      let tabs = groups.group("chat")
      let tab = tabs.open(.newTab)
      let picture = try #require(
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
          UIColor.blue.setFill()
          context.fill(context.format.bounds)
        }.cgImage)
      groups.previews.store(picture, for: tab.id)
      let before = tabs.snapshot
      var after = before
      let index = try #require(after.tabs.firstIndex { $0.id == tab.id })
      after.tabs[index].content = .terminal(sessionID: "chat", terminalID: "shell")
      let change = try #require(SharedTabChange(from: before, to: after))
      tabs.receive(change) { _ in }
      #expect(groups.previews.image(for: tab.id) == nil)
      groups.previews.store(picture, for: tab.id)
      tabs.restore(before)
      #expect(groups.previews.image(for: tab.id) == nil)
    }

    @Test func picturesFollowTheAccountAndTabLifetime() throws {
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "first")
      let first = groups.previews
      groups.show(.session("chat"))
      let tabs = try #require(groups.current)
      let tab = tabs.open(.newTab)
      let picture = try #require(
        UIGraphicsImageRenderer(size: CGSize(width: 3, height: 2)).image { context in
          UIColor.red.setFill()
          context.fill(context.format.bounds)
        }.cgImage)
      first.store(picture, for: tab.id)
      tabs.select(position: 0)
      #expect(first.image(for: tab.id) != nil)
      tabs.close(tab.id)
      #expect(first.image(for: tab.id) == nil)
      let open = tabs.open(.newTab)
      first.store(picture, for: open.id)
      _ = tabs.replace(open.id, with: .browser(browserID: UUID()))
      #expect(first.image(for: open.id) == nil)
      first.store(picture, for: "same")
      groups.savedTabAccount = ("server", "second")
      let second = groups.previews
      first.store(picture, for: "same")
      #expect(first.image(for: "same") == nil)
      #expect(second.image(for: "same") == nil)
      #expect(tabs.previews === second)
      second.store(picture, for: "same")
      groups.reset()
      #expect(second.image(for: "same") == nil)
      groups.savedTabAccount = nil
      let signedOut = groups.previews
      signedOut.store(picture, for: "same")
      #expect(signedOut.image(for: "same") == nil)
    }
  }
#endif
