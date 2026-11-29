import Foundation
import SwiftUI
import Testing

@testable import OmnigentUIComponents

extension WorkspaceFileLinksTests {
  @Test("Copy Path resolves display locations without fetching or opening unverified files")
  func copyPath() {
    let probe = Probe()
    let links = WorkspaceFileLinks(
      root: { probe.workingFolder }, home: { "/home/example" }, canBrowseHost: { false },
      listFolder: { _ in
        Issue.record("copy requested a listing")
        return .init(files: [])
      },
      open: { _ in Issue.record("copy opened a file") })
    #expect(links.copyPath(for: "docs/missing.md:12:3") == "docs/missing.md")
    probe.workingFolder = "/work/repo"
    #expect(links.copyPath(for: "docs/missing.md#L12") == "/work/repo/docs/missing.md")
    #expect(links.copyPath(for: "~/notes.md:1") == "/home/example/notes.md")
    #expect(links.copyPath(for: "/outside/file:20") == "/outside/file")
    #expect(links.copyPath(for: "../elsewhere.txt:4") == "../elsewhere.txt")
    #expect(links.link(for: .init(text: "docs/missing.md:12:3", explicit: true)) == nil)
  }

  @Test("owner citations check the actual host parent; demotion prevents cached links from opening")
  func hostCitations() async throws {
    let probe = Probe()
    let links = WorkspaceFileLinks(
      root: { probe.workingFolder }, home: { "/home/example" },
      canBrowseHost: { probe.ownsSession },
      listFolder: { folder in
        probe.listed.append(folder)
        return WorkspaceFolderListing(files: ["notes.md"], folders: ["docs"])
      }, open: { probe.opened.append($0) })
    let cited = [
      CitedPath(text: "~/other/notes.md:7", explicit: false),
      CitedPath(text: "/docs", explicit: true),
    ]
    await links.check(cited)
    #expect(probe.listed.isEmpty)
    probe.workingFolder = "pending"
    await links.check(cited)
    #expect(probe.listed.isEmpty)
    probe.workingFolder = "/work/repo"
    await links.check(cited)
    #expect(probe.listed == ["/", "/home/example/other"])
    let target = try #require(links.target(for: cited[0].text, explicit: false))
    #expect(target == WorkspaceFileTarget(path: "/home/example/other/notes.md", line: 7))
    #expect(
      links.target(for: "/docs", explicit: true)
        == WorkspaceFileTarget(path: "/docs", isFolder: true))
    links.open(target)
    probe.ownsSession = false
    links.open(target)
    #expect(links.link(for: cited[0]) == nil && probe.opened == [target])
    await links.check(cited)
    #expect(probe.listed.count == 2)
  }

  @Test("a home citation obtains host metadata lazily before checking its real parent")
  func homeLocation() async throws {
    let probe = Probe()
    var requests = 0
    let links = WorkspaceFileLinks(
      root: { "/work/repo" }, home: { probe.workingFolder },
      loadLocations: {
        requests += 1
        probe.workingFolder = "/home/example"
      },
      canBrowseHost: { true },
      listFolder: { folder in
        probe.listed.append(folder)
        return .init(files: ["notes.md"])
      },
      open: { _ in })
    await links.check([CitedPath(text: "docs/notes.md", explicit: true)])
    #expect(requests == 0)
    let cited = CitedPath(text: "~/private/notes.md", explicit: true)
    await links.check([cited])
    await links.check([cited])
    #expect(requests == 1 && probe.listed == ["docs", "/home/example/private"])
    #expect(links.target(for: cited.text, explicit: true)?.path == "/home/example/private/notes.md")
  }

  @Test(
    "missing explicit links explain on activation while partial, failed and pending lookups stay quiet"
  )
  func unavailableLinks() async throws {
    var reports = [String]()
    let links = WorkspaceFileLinks(
      root: { "/work/repo" }, home: { nil }, canBrowseHost: { true },
      report: { reports.append($0) },
      listFolder: { folder in
        if folder == "/offline" { throw URLError(.notConnectedToInternet) }
        return WorkspaceFolderListing(files: [], isComplete: folder != "/partial")
      }, open: { _ in Issue.record("an unavailable path was opened") })
    let missing = CitedPath(text: "/outside/lost.txt", explicit: true)
    let partial = CitedPath(text: "/partial/unknown.txt", explicit: true)
    let offline = CitedPath(text: "/offline/unknown.txt", explicit: true)
    let invalid = CitedPath(text: "/work/repo/../elsewhere.txt", explicit: true)
    #expect(links.link(for: missing) == nil)
    await links.check([missing, partial, offline, invalid])
    #expect(links.link(for: partial) == nil && links.link(for: offline) == nil && reports.isEmpty)
    let open = links.openURLAction(
      fallback: .init { _ in
        Issue.record("workspace link escaped")
        return .handled
      })
    open(try #require(links.link(for: missing)))
    open(try #require(links.link(for: invalid)))
    #expect(
      reports.count == 2 && reports[0].contains("/outside/lost.txt")
        && reports[1].contains("does not resolve"))
    #expect(links.link(for: CitedPath(text: missing.text, explicit: false)) == nil)
  }
}
