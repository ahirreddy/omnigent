import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

extension WindowTabsActionsTests {
  @Test func pullRequestListAndDetailTabsStayWithTheirSessionAndRestore() async throws {
    let window = try await window()
    let url = "https://example.org/owner/repo/pull/4"
    let open = try #require(window.tabs.routes(for: "conv_a").openPullRequest)
    open(nil)
    let group = window.session.tabs.group("conv_a")
    let list = try #require(group.selected)
    #expect(list.content == .pullRequest(sessionID: "conv_a", url: nil))
    open(url)
    let detail = try #require(group.selected)
    #expect(detail.id != list.id)
    #expect(detail.content == .pullRequest(sessionID: "conv_a", url: url))
    let saved = try JSONEncoder().encode(detail)
    #expect(try JSONDecoder().decode(AppTab.self, from: saved) == detail)
    let openCommit = try #require(window.tabs.routes(for: "conv_a").openPullRequestCommit)
    openCommit(url, "123456789")
    let commit = try #require(group.selected)
    #expect(commit.content == .pullRequest(sessionID: "conv_a", url: url, commit: "123456789"))
    #expect(try JSONDecoder().decode(AppTab.self, from: JSONEncoder().encode(commit)) == commit)
    let legacy = Data(
      #"{"pullRequest":{"sessionID":"conv_a","url":"https://example.org/owner/repo/pull/4"}}"#.utf8)
    #expect(try JSONDecoder().decode(AppTabContent.self, from: legacy) == detail.content)
    openCommit(url, "123456789")
    #expect(group.selectedID == commit.id)
    open(nil)
    #expect(group.selectedID == list.id)
    open(url)
    #expect(group.selectedID == detail.id)
    #expect(group.tabs.filter { $0.content.kind == .pullRequest }.count == 3)
    #expect(window.session.tabs.group("conv_b").tabs.allSatisfy { $0.content.kind != .pullRequest })
  }
}
