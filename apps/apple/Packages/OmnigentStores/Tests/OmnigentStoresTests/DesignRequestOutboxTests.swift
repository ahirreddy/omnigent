import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// The Browser design tools' outbox: one request at a time per session, after its turn, and
/// failures kept with why until retried or removed.
@MainActor
@Suite("Design request outbox")
struct DesignRequestOutboxTests {
  /// Records what the outbox sends; a scripted error fails the next send.
  final class Sender {
    var running: Set<String> = []
    var failures: [any Error] = []
    var sent: [String] = []
    /// The account signed in now.
    var signedIn: DesignOutboxOwner? = DesignRequestOutboxTests.ada
    /// A send that never answers, until cleared.
    var hangs = false

    func outbox(
      storage: DesignOutboxStorage? = nil, now: @escaping () -> Date = Date.init,
      slow: Duration = .seconds(60), stalled: Duration = .seconds(180)
    ) -> DesignRequestOutbox {
      var timing = DesignRequestOutbox.Timing(
        poll: .milliseconds(5), turnStart: .milliseconds(30))
      timing.slow = slow
      timing.stalled = stalled
      return DesignRequestOutbox(
        timing: timing, isRunning: { self.running.contains($0) }, owner: { self.signedIn },
        storage: storage, now: now,
        deliver: { request in
          while self.hangs { try await Task.sleep(for: .milliseconds(5)) }
          if !self.failures.isEmpty { throw self.failures.removeFirst() }
          self.sent.append(request.text)
        })
    }
  }

  static let ada = DesignOutboxOwner(server: "https://agents.example.com", account: "ada")
  static let grace = DesignOutboxOwner(server: "https://agents.example.com", account: "grace")

  private static let screenshot = DesignOutboxRequest.File(
    name: "design-element.png", mediaType: "image/png", data: Data([1, 2, 3]))

  private func queue(
    _ outbox: DesignRequestOutbox, _ text: String, session: String = "conv_a",
    outcomes: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    outbox.queue(
      DesignOutboxRequest.Message(
        tool: .annotate, label: "Annotate \(text)", text: text, files: [Self.screenshot]),
      to: session, outcome: outcomes)
  }

  @Test("a request waits while its session's turn runs, then goes and leaves the list")
  func waitsForTheTurn() async throws {
    let sender = Sender()
    sender.running = ["conv_a"]
    let outbox = sender.outbox()
    var outcomes: [DesignOutboxOutcome] = []
    _ = queue(outbox, "Bigger") { outcomes.append($0) }
    try await Task.sleep(for: .milliseconds(40))
    #expect(sender.sent.isEmpty && outbox.requests(in: "conv_a").first?.status == .waiting)
    sender.running = []
    try await eventually("the request to go") { outcomes == [.sent] }
    #expect(sender.sent == ["Bigger"] && outbox.requests.isEmpty)
  }

  @Test("a session's requests go one at a time, each after the last one's turn")
  func oneAtATime() async throws {
    let sender = Sender()
    let outbox = sender.outbox()
    _ = queue(outbox, "First")
    _ = queue(outbox, "Second")
    _ = queue(outbox, "Elsewhere", session: "conv_b")
    try await eventually("every request to go") { sender.sent.count == 3 }
    let first = try #require(sender.sent.firstIndex(of: "First"))
    #expect(try #require(sender.sent.firstIndex(of: "Second")) > first)
  }

  @Test("a refused request stays with why; Retry sends it, Remove drops it")
  func failures() async throws {
    let sender = Sender()
    sender.failures = [
      CoreError.Session(
        kind: .hostOffline, message: "offline", detail: nil, requiresSignIn: false,
        deliveryUncertain: false)
    ]
    let outbox = sender.outbox()
    var outcomes: [DesignOutboxOutcome] = []
    let id = queue(outbox, "Bigger") { outcomes.append($0) }
    try await eventually("the failure") { !outcomes.isEmpty }
    #expect(outcomes == [.failed(DesignRequestOutbox.Copy.hostOffline)])
    #expect(
      outbox.requests.first?.status
        == .failed(DesignRequestOutbox.Copy.hostOffline, canRetry: true))
    outbox.retry(id)
    try await eventually("the retry to go") { outcomes.count == 2 }
    #expect(outcomes.last == .sent && sender.sent == ["Bigger"])
    sender.failures = [CoreError.InvalidState(message: "nope")]
    let other = queue(outbox, "Other")
    try await eventually("the second failure") {
      outbox.requests.first?.status == .failed("Couldn't send: nope", canRetry: true)
    }
    outbox.remove(other)
    #expect(outbox.requests.isEmpty)
  }

  @Test("the outbox sends through the core: the screenshot uploads, then the message posts")
  func sendsThroughTheCore() async throws {
    let live = try await LiveComposer()
    live.acceptMessages()
    live.server.route(
      "/v1/sessions/conv_a/resources/files", method: "POST",
      .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    live.composer.text = "my own draft"
    let outbox = DesignRequestOutbox(connection: live.store)
    var outcomes: [DesignOutboxOutcome] = []
    _ = queue(outbox, "Make it red") { outcomes.append($0) }
    try await eventually("the request to be sent") { outcomes == [.sent] }
    #expect(live.postedTexts == ["Make it red"])
    #expect(
      live.server.requests(to: "/v1/sessions/conv_a/resources/files", method: "POST").count == 1)
    #expect(live.composer.text == "my own draft")
  }
}

// MARK: - DesignOutboxSavedTests

/// The outbox as the web's keeps it: on disk per account across relaunches, a day at most, never
/// sent as another account, and with the web's slow note and stall limit.
@MainActor
@Suite("Design request outbox: saved, accounts and slow sends")
struct DesignOutboxSavedTests {
  private typealias Sender = DesignRequestOutboxTests.Sender

  private static let screenshot = DesignOutboxRequest.File(
    name: "design-drawing.png", mediaType: "image/png", data: Data([7, 8, 9]))

  private func folder() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "design-outbox-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  @discardableResult
  private func queue(
    _ outbox: DesignRequestOutbox, _ text: String, session: String = "conv_a",
    outcomes: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    outbox.queue(
      DesignOutboxRequest.Message(
        tool: .draw, label: "Draw \(text)", text: text, files: [Self.screenshot]),
      to: session, outcome: outcomes)
  }

  @Test("an unsent request comes back after a relaunch, needing a Retry, with its screenshot")
  func restoredAfterRelaunch() async throws {
    let folder = folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The app before it closed: its session stays busy, so the request never goes.
    let closed = Sender()
    closed.running = ["conv_a"]
    queue(closed.outbox(storage: DesignOutboxStorage(folder: folder)), "Rounder corners")

    // A relaunch: new storage over the same folder, and a new window's outbox.
    let sender = Sender()
    sender.running = ["conv_a"]
    let after = sender.outbox(storage: DesignOutboxStorage(folder: folder))
    after.restoreSaved()
    let restored = try #require(after.requests.first)
    #expect(restored.text == "Rounder corners" && restored.files == [Self.screenshot])
    #expect(restored.status == .failed(DesignRequestOutbox.Copy.restored, canRetry: true))
    sender.running = []
    try await Task.sleep(for: .milliseconds(40))
    #expect(sender.sent.isEmpty, "a restored request never sends on its own")
    after.retry(restored.id)
    try await eventually("the retry to go") {
      sender.sent == ["Rounder corners"] && after.requests.isEmpty
    }
    let again = sender.outbox(storage: DesignOutboxStorage(folder: folder))
    again.restoreSaved()
    #expect(again.requests.isEmpty, "a sent request is forgotten on disk")
  }

  @Test("a window takes back only its account's requests; a day's are gone, as are another's")
  func perAccountAndExpiry() throws {
    let folder = folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let sender = Sender()
    sender.running = ["conv_a"]
    let storage = DesignOutboxStorage(folder: folder) { now }
    let ada = sender.outbox(storage: storage, now: { now })
    queue(ada, "Old")
    now += 3_600
    sender.signedIn = DesignRequestOutboxTests.grace
    let grace = sender.outbox(storage: storage, now: { now })
    queue(grace, "Grace's")
    let elsewhere = DesignOutboxOwner(server: "https://other.example.org", account: "ada")
    sender.signedIn = elsewhere
    queue(sender.outbox(storage: storage, now: { now }), "Elsewhere")

    // Relaunched a day later as Ada: hers expired, Grace's on this server go, the other stays.
    now += DesignOutboxStorage.lifetime
    sender.signedIn = DesignRequestOutboxTests.ada
    let relaunched = sender.outbox(
      storage: DesignOutboxStorage(folder: folder) { now }, now: { now })
    relaunched.restoreSaved()
    #expect(relaunched.requests.isEmpty)
    sender.signedIn = elsewhere
    let other = sender.outbox(storage: DesignOutboxStorage(folder: folder) { now }, now: { now })
    other.restoreSaved()
    #expect(other.requests.map(\.text) == ["Elsewhere"])
    sender.signedIn = DesignRequestOutboxTests.grace
    let gone = sender.outbox(storage: DesignOutboxStorage(folder: folder) { now }, now: { now })
    gone.restoreSaved()
    #expect(gone.requests.isEmpty, "Grace's was deleted when Ada's window restored")
  }

  @Test("a request isn't sent as another account; signing back in, Retry sends it")
  func accountChanged() async throws {
    let sender = Sender()
    sender.running = ["conv_a"]
    let outbox = sender.outbox()
    var outcomes: [DesignOutboxOutcome] = []
    let id = queue(outbox, "Bigger") { outcomes.append($0) }
    sender.signedIn = DesignRequestOutboxTests.grace
    sender.running = []
    try await eventually("the refusal") { !outcomes.isEmpty }
    #expect(outcomes == [.failed(DesignRequestOutbox.Copy.accountChanged)])
    #expect(sender.sent.isEmpty)
    sender.signedIn = DesignRequestOutboxTests.ada
    outbox.retry(id)
    try await eventually("the retry to go") { sender.sent == ["Bigger"] }
  }

  @Test("a slow send says so; one that never answers stops holding the session's next")
  func slowAndStalled() async throws {
    let sender = Sender()
    sender.hangs = true
    let outbox = sender.outbox(slow: .milliseconds(20), stalled: .milliseconds(80))
    var outcomes: [DesignOutboxOutcome] = []
    let first = queue(outbox, "First") { outcomes.append($0) }
    queue(outbox, "Second")
    try await eventually("the slow note") { outbox.requests.first?.isSlow == true }
    #expect(outbox.requests.first?.status == .sending)
    try await eventually("the give-up") { !outcomes.isEmpty }
    #expect(outcomes == [.failed(DesignRequestOutbox.Copy.stalled)])
    #expect(
      outbox.requests.first?.status
        == .failed(DesignRequestOutbox.Copy.stalled, canRetry: true))
    #expect(outbox.requests.first?.isSlow == false)
    sender.hangs = false
    try await eventually("the next one to go") {
      sender.sent == ["Second"] && outbox.requests.count == 1
    }
    outbox.remove(first)
    #expect(outbox.requests.isEmpty)
  }
}
