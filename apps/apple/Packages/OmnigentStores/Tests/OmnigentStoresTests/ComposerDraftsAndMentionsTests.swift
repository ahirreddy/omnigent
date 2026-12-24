import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// The composer's local slash commands: `/help` shows the menu without sending, `/new` is left
/// to the caller, and the menu comes from the core's rules, cached with the configuration.
@MainActor
struct SlashCommandStoreTests {
  private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for \(what)")
        return
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private func composer() async throws -> (ComposerStore, () -> Void) {
    let store = try await PreviewData.connectedDemoStore()
    try await waitUntil("the sample list") { !store.sessionList.sessionsByID.isEmpty }
    let id = try #require(store.sessionList.sessionsByID.keys.min())
    let conversation = try #require(store.conversation(id))
    try await waitUntil("the session") { conversation.isHydrated }
    await conversation.composer.loadConfiguration()
    try #require(conversation.composer.configuration != nil)
    return (conversation.composer, { store.closeConversation(id) })
  }

  @Test(.timeLimit(.minutes(1))) func helpShowsTheMenuAndKeepsTheDraft() async throws {
    let (composer, close) = try await composer()
    defer { close() }
    let names = composer.slashCommands.map(\.name)
    #expect(names.contains("help"))
    #expect(names.contains("new"))
    composer.text = "/help"
    let outcome = await composer.send()
    #expect(outcome == .handled)
    #expect(composer.commandNotice?.contains("/new") == true)
    #expect(composer.text == "/help")
    #expect(composer.lastError == nil)
    composer.dismissCommandNotice()
    #expect(composer.commandNotice == nil)
  }

  @Test(.timeLimit(.minutes(1))) func mentionsSearchTheTypedQueryAndShowFailures() async throws {
    let (composer, close) = try await composer()
    defer { close() }
    composer.searchMentions = { query in
      if query == "bad" { throw CoreError.InvalidState(message: "offline") }
      return ["src/\(query).swift"]
    }
    composer.text = "see @ma"
    try await waitUntil("results") { composer.mentionCandidates == ["src/ma.swift"] }
    composer.text = "see @bad"
    try await waitUntil("the failure") { composer.mentionProblem != nil }
    #expect(composer.mentionCandidates.isEmpty)
    #expect(composer.mentionProblem?.contains("offline") == true)
    composer.text = "see "
    #expect(composer.mentionProblem == nil)
  }

  @Test(.timeLimit(.minutes(1))) func newIsLeftToTheCallerAndClearsTheDraft() async throws {
    let (composer, close) = try await composer()
    defer { close() }
    composer.text = "/new"
    #expect(await composer.send() == .newSession)
    #expect(composer.text.isEmpty)
    composer.text = "/new now"
    #expect(await composer.send() == .handled)
    #expect(composer.commandNotice == "/new does not accept arguments")
  }

  @Test(.timeLimit(.minutes(1))) func repliesQuoteAsBlocksAndQueueAsMarkdown() async throws {
    let (composer, close) = try await composer()
    defer { close() }
    composer.text = "About this:"
    composer.quote("line one\nline two")
    #expect(composer.quotes == [ReplyQuote(before: "About this:", text: "line one\nline two")])
    #expect(composer.text.isEmpty)
    composer.text = "Why?"
    #expect(composer.draftMessage == "About this:\n\n> line one\n> line two\n\nWhy?")
    composer.queueDraft()
    #expect(composer.queue.items.last?.text == "About this:\n\n> line one\n> line two\n\nWhy?")
    #expect(composer.quotes.isEmpty && composer.text.isEmpty)
    composer.quote("again")
    composer.removeQuote(at: 0)
    #expect(composer.quotes.isEmpty)
  }
}

@Suite("Mention queries")
struct MentionQueryTests {
  @Test("Only an @ at the start or after a space, with nothing typed past a space")
  func queries() {
    #expect(ComposerStore.mentionQuery(in: "@")?.isEmpty == true)
    #expect(ComposerStore.mentionQuery(in: "look at @src/Ma") == "src/Ma")
    #expect(ComposerStore.mentionQuery(in: "mail me@example") == nil)
    #expect(ComposerStore.mentionQuery(in: "@src/main.swift and") == nil)
    #expect(ComposerStore.mentionQuery(in: "no mention") == nil)
    #expect(ComposerStore.mentionQuery(in: "@old\u{2003}@新/🪴") == "新/🪴")
    #expect(ComposerStore.mentionQuery(in: "@old\r\nnext") == nil)
    #expect(ComposerStore.mentionQuery(in: "@src/@nested") == nil)
    #expect(ComposerStore.mentionQuery(in: "@src/@\u{301}") == "src/@\u{301}")
  }
}

// MARK: - DraftArchiveFileTests

/// The drafts file: an unreadable or unwritable file costs drafts, so the user must hear about it.
@MainActor
@Suite("The drafts file", .timeLimit(.minutes(1)))
struct DraftArchiveFileTests {
  private let folder = FileManager.default.temporaryDirectory
    .appending(path: "draft-archive-\(UUID().uuidString)")

  private var fileURL: URL { folder.appending(path: "composer-drafts.json") }

  private func cleanUp() throws {
    if FileManager.default.fileExists(atPath: folder.path) {
      try FileManager.default.removeItem(at: folder)
    }
  }

  @Test(
    "Edits during an autosave survive the next save or an immediate flush",
    arguments: [false, true])
  func editDuringWrite(flush: Bool) async throws {
    defer { #expect(throws: Never.self) { try cleanUp() } }
    let (started, signal) = AsyncStream<Bool>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let write: ComposerDraftArchive.Write = { drafts, url in
      if drafts["a"]?["s"]?.text == "first" {
        signal.yield(Thread.isMainThread)
        guard resume.wait(timeout: .now() + 5) == .success else { return "Writer timed out" }
        if flush { return "Superseded write failed" }
      }
      return ComposerDraftArchive.writeFile(drafts, to: url)
    }
    let archive = ComposerDraftArchive(fileURL: fileURL, saveDelay: .milliseconds(1), write: write)
    var errors: [String] = []
    archive.record(SavedDraft(text: "first"), account: "a", session: "s") { errors.append($0) }
    var starts = started.makeAsyncIterator()
    let wroteOnMain = await starts.next()
    #expect(wroteOnMain == false)
    archive.record(SavedDraft(text: "second"), account: "a", session: "s")
    let last = SavedDraft(
      text: "last", quotes: [.init(before: "reply", text: "quoted")], mentions: ["docs/"])
    archive.record(last, account: "a", session: "s")
    resume.signal()
    if flush {
      archive.flush()
      #expect(ComposerDraftArchive(fileURL: fileURL).draft(account: "a", session: "s") == last)
      let next = SavedDraft(text: "after flush")
      archive.record(next, account: "a", session: "another-session")
      try await eventually("the next autosave after flushing") {
        ComposerDraftArchive(fileURL: fileURL).draft(account: "a", session: "another-session")
          == next
      }
    }
    try await eventually("newest draft on disk") {
      ComposerDraftArchive(fileURL: fileURL).draft(account: "a", session: "s") == last
    }
    #expect(archive.lastError == nil && errors.isEmpty)
  }

  @Test("A file that can't be written reports the failure and keeps the draft in memory")
  func saveFailure() async throws {
    defer { #expect(throws: Never.self) { try cleanUp() } }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let blocker = folder.appending(path: "blocker")
    try Data().write(to: blocker)
    let archive = ComposerDraftArchive(
      fileURL: blocker.appending(path: "composer-drafts.json"), saveDelay: .milliseconds(1))
    var reported: [String] = []
    archive.record(SavedDraft(text: "hello"), account: "a", session: "s") { reported.append($0) }
    try await eventually("the failure") { archive.lastError != nil }
    #expect(reported.count == 1)
    #expect(reported.first?.contains("could not be saved") == true)
    #expect(archive.draft(account: "a", session: "s")?.text == "hello")
  }

  @Test("Text typed since is newer than the saved draft, so the file doesn't overwrite it")
  func newerTextWins() async throws {
    defer { #expect(throws: Never.self) { try cleanUp() } }
    let archive = ComposerDraftArchive(fileURL: fileURL, saveDelay: .seconds(60))
    let store = try await connectedStore(RouteServer())
    let account = try #require(store.connectedServer?.accountId)
    archive.record(SavedDraft(text: "saved"), account: account, session: "conv_a") { _ in }
    store.draftArchive = archive
    let conversation = try #require(store.conversation("conv_a"))
    #expect(conversation.composer.text == "saved")

    store.closeConversation("conv_a")
    let core = try #require(store.core)
    try core.updateComposer(sessionId: "conv_a", text: "typed since")
    let reopened = try #require(store.conversation("conv_a"))
    #expect(reopened.composer.text != "saved")
  }
}

/// The archive file keeps structured drafts and still reads the plain text earlier versions wrote.
@MainActor
struct SavedDraftArchiveTests {
  @Test func structuredDraftsRoundTripAndPlainTextStillReads() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "drafts.json")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"server|alice":{"conv_old":"plain text"}}"#.utf8).write(to: file)

    let archive = ComposerDraftArchive(fileURL: file)
    #expect(archive.lastError == nil)
    #expect(
      archive.draft(account: "server|alice", session: "conv_old") == SavedDraft(text: "plain text"))
    let draft = SavedDraft(
      text: "reply", quotes: [.init(before: "", text: "a quote")], mentions: ["docs/"])
    archive.record(draft, account: "server|alice", session: "conv_new")
    // A draft holding only a quote or a path is kept; an empty one is forgotten.
    let quoteOnly = SavedDraft(text: " ", quotes: [.init(before: "", text: "q")])
    archive.record(quoteOnly, account: "server|alice", session: "conv_quote")
    archive.record(SavedDraft(text: "  "), account: "server|alice", session: "conv_old")
    archive.flush()
    #expect(archive.lastError == nil)

    let reopened = ComposerDraftArchive(fileURL: file)
    #expect(reopened.draft(account: "server|alice", session: "conv_new") == draft)
    #expect(reopened.draft(account: "server|alice", session: "conv_quote") == quoteOnly)
    #expect(reopened.sessions(account: "server|alice") == ["conv_new", "conv_quote"])
    #expect(draft.message == "> a quote\n\nreply")
  }
}

// MARK: - MentionRowsTests

/// The `@` menu's rows: the browsed folder's entries (folders first, filtered by name), then
/// deeper matches, without repeats; and new-session paths relative to the chosen folder.
@MainActor
struct MentionRowsTests {
  private let listing = [
    MentionEntry(path: "src/zeta.swift", isDirectory: false),
    MentionEntry(path: "src/model", isDirectory: true),
    MentionEntry(path: "src/main.swift", isDirectory: false),
  ]

  @Test func foldersComeFirstAndEndInASlash() {
    let rows = ComposerStore.mentionRows(query: "src/", listing: listing)
    #expect(rows == ["src/model/", "src/main.swift", "src/zeta.swift"])
  }

  @Test func theFilterMatchesNamesThenDeeperPathsUnderTheFolder() {
    let matches = [
      MentionEntry(path: "src/main.swift", isDirectory: false),
      MentionEntry(path: "src/model/main_view.swift", isDirectory: false),
      MentionEntry(path: "docs/main.md", isDirectory: false),
    ]
    let rows = ComposerStore.mentionRows(query: "src/ma", listing: listing, matches: matches)
    #expect(rows == ["src/main.swift", "src/model/main_view.swift"])
  }
}
