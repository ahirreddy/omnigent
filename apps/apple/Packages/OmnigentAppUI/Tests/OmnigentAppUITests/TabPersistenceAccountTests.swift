import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

extension TabPersistenceTests {
  @Test("A shared session ID never crosses accounts, including after relaunch")
  func differentViewers() throws {
    let folder = directory()
    defer { remove(folder) }
    let persistence = TabPersistence(directory: folder, debounce: .seconds(60))
    let first = SessionTabGroups()
    let second = SessionTabGroups()
    let alsoFirst = SessionTabGroups()
    bind(first, window: UUID(), to: persistence, viewerID: "Reader")
    bind(second, window: UUID(), to: persistence, viewerID: "reader")
    bind(alsoFirst, window: UUID(), to: persistence, viewerID: "Reader")
    let firstGroup = first.group("shared")
    let page = firstGroup.open(.browser(browserID: UUID()))
    let other = second.group("shared")
    let peer = alsoFirst.group("shared")
    #expect(other.tab(page.id) == nil && peer.tab(page.id) != nil)
    let shell = firstGroup.open(.terminal(sessionID: "shared", terminalID: "term"))
    #expect(other.tab(shell.id) == nil && peer.tab(shell.id) != nil)
    second.removeSessions(["shared"])
    persistence.flush()
    let relaunched = TabPersistence(directory: folder)
    #expect(
      relaunched.savedTabs(session: "shared", server: server, for: UUID(), viewerID: "reader")
        == nil)
    #expect(
      relaunched.savedTabs(session: "shared", server: server, for: UUID(), viewerID: "Reader")?.tabs
        .last?.id == shell.id)
  }

  @Test("Only the confirmed local single-user runtime adopts ownerless history, once")
  func ownerlessHistory() throws {
    let folder = directory()
    defer { remove(folder) }
    let legacy = TabPersistence(directory: folder)
    var groups = SessionTabGroups()
    let window = UUID()
    bind(groups, window: window, to: legacy)
    groups.show(.session("s"))
    let shell = groups.group("s").open(.terminal(sessionID: "s", terminalID: "t"))
    legacy.flush()
    let migrated = TabPersistence(directory: folder)
    migrated.adoptSingleUserHistory(server: server, viewerID: "local", confirmed: false)
    migrated.adoptSingleUserHistory(server: server, viewerID: "someone", confirmed: true)
    #expect(migrated.savedTabs(session: "s", server: server, for: window, viewerID: "local") == nil)
    #expect(
      migrated.savedTabs(session: "s", server: server, for: window, viewerID: "someone") == nil)
    migrated.adoptSingleUserHistory(server: server, viewerID: "local", confirmed: true)
    #expect(migrated.claim(window: window, server: server, viewerID: "local") == .session("s"))
    groups = SessionTabGroups()
    bind(groups, window: window, to: migrated, viewerID: "local")
    #expect(groups.group("s").closeShell(shell.id)?.terminalID == "t")
    migrated.flush()
    let relaunched = TabPersistence(directory: folder)
    relaunched.adoptSingleUserHistory(server: server, viewerID: "local", confirmed: true)
    #expect(
      relaunched.savedTabs(session: "s", server: server, for: window, viewerID: "local") == nil)
    #expect(
      relaunched.savedTabs(session: "s", server: server, for: window)?.tabs.last?.id == shell.id)
  }

  @Test("A reused window cannot revive tabs a peer closed down to the default chat")
  func suspendedWindowRebind() throws {
    let folder = directory()
    defer { remove(folder) }
    let viewer = "viewer"
    let window = UUID()
    let peerWindow = UUID()
    let writer = TabPersistence(directory: folder, debounce: .seconds(60))
    let left = SessionTabGroups()
    let right = SessionTabGroups()
    bind(left, window: window, to: writer, viewerID: viewer)
    bind(right, window: peerWindow, to: writer, viewerID: viewer)
    let original = left.group("s").open(.browser(browserID: UUID()))
    let peer = right.group("s")
    let stale = peer.snapshot
    left.suspendSessions(["s"])
    peer.replace(original.id, with: .newTab)
    peer.close(original.id)
    #expect(SessionTabGroups.isDefault(peer.snapshot))
    writer.unregister(window: peerWindow, server: server, keepRecord: true, viewerID: viewer)

    let rebound = SessionTabGroups()
    bind(rebound, window: peerWindow, to: writer, viewerID: viewer)
    rebound.group("s").restore(stale)
    writer.flush()

    let next = TabPersistence(directory: folder)
    #expect(next.reconcileUnavailable(["s": false], server: server, viewerID: viewer))
    #expect(next.savedTabs(session: "s", server: server, for: window, viewerID: viewer) == nil)
  }
}
