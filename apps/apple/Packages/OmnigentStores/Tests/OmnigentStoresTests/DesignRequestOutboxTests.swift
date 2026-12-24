import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
@Suite("Design request outbox")
struct DesignRequestOutboxTests {
  final class Sender {
    var running: Set<String> = []
    var failures: [any Error] = []
    var sent: [String] = []
    var signedIn: DesignOutboxOwner? = DesignRequestOutboxTests.ada
    var hangs = false
    func outbox(
      storage: DesignOutboxStorage? = nil, now: @escaping () -> Date = Date.init,
      slow: Duration = .seconds(60), stalled: Duration = .seconds(180)
    ) -> DesignRequestOutbox {
      var timing = DesignRequestOutbox.Timing(poll: .milliseconds(5), turnStart: .milliseconds(30))
      timing.slow = slow
      timing.stalled = stalled
      return DesignRequestOutbox(
        timing: timing, isRunning: { self.running.contains($0) }, owner: { self.signedIn },
        storage: storage, now: now,
        deliver: { req in
          while self.hangs { try await Task.sleep(for: .milliseconds(5)) }
          if !self.failures.isEmpty { throw self.failures.removeFirst() }
          self.sent.append(req.text)
        })
    }
  }
  static let ada = DesignOutboxOwner(server: "https://agents.example.com", account: "ada")
  static let grace = DesignOutboxOwner(server: "https://agents.example.com", account: "grace")
  private static let shot = DesignOutboxRequest.File(
    name: "design-element.png", mediaType: "image/png", data: Data([1, 2, 3]))
  @discardableResult
  private func queue(
    _ box: DesignRequestOutbox, _ text: String, session: String = "conv_a",
    tool: DesignOutboxRequest.Tool = .annotate,
    outcomes: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    let req = DesignOutboxRequest.Message(
      tool: tool, label: "Annotate \(text)", text: text, files: [Self.shot])
    return box.queue(req, to: session, outcome: outcomes)
  }

  @Test func queueOrderingFailuresAndAccountGuard() async throws {
    let sender = Sender()
    sender.running = ["conv_a"]
    let box = sender.outbox()
    var outcomes: [DesignOutboxOutcome] = []
    queue(box, "Bigger") { outcomes.append($0) }
    try await Task.sleep(for: .milliseconds(40))
    #expect(sender.sent.isEmpty && box.requests(in: "conv_a").first?.status == .waiting)
    sender.running = []
    try await eventually("sent") { outcomes == [.sent] }
    #expect(sender.sent == ["Bigger"] && box.requests.isEmpty)
    queue(box, "First")
    queue(box, "Second")
    queue(box, "Elsewhere", session: "conv_b")
    try await eventually("all sent") { sender.sent.count == 4 }
    let firstIdx = try #require(sender.sent.firstIndex(of: "First"))
    let secondIdx = try #require(sender.sent.firstIndex(of: "Second"))
    #expect(secondIdx > firstIdx)
    let hostOff = CoreError.Session(
      kind: .hostOffline, message: "offline", detail: nil, requiresSignIn: false,
      deliveryUncertain: false)
    sender.failures = [hostOff]
    var failOutcomes: [DesignOutboxOutcome] = []
    let failedID = queue(box, "RetryMe") { failOutcomes.append($0) }
    try await eventually("host offline") { !failOutcomes.isEmpty }
    let offlineCopy = DesignRequestOutbox.Copy.hostOffline
    #expect(failOutcomes == [.failed(offlineCopy)])
    #expect(box.requests.first?.status == .failed(offlineCopy, canRetry: true))
    box.retry(failedID)
    try await eventually("retried") { failOutcomes.count == 2 }
    #expect(failOutcomes.last == .sent && sender.sent.last == "RetryMe")
    sender.failures = [CoreError.InvalidState(message: "nope")]
    let droppedID = queue(box, "Other")
    try await eventually("failed") {
      box.requests.first?.status == .failed("Couldn't send: nope", canRetry: true)
    }
    box.remove(droppedID)
    #expect(box.requests.isEmpty)
    sender.running = ["conv_a"]
    var switched: [DesignOutboxOutcome] = []
    let switchedID = queue(box, "ForAda") { switched.append($0) }
    sender.signedIn = Self.grace
    sender.running = []
    try await eventually("mismatch") { !switched.isEmpty }
    #expect(
      switched == [.failed(DesignRequestOutbox.Copy.accountChanged)] && sender.sent.last != "ForAda"
    )
    sender.signedIn = Self.ada
    box.retry(switchedID)
    try await eventually("retried as ada") { sender.sent.last == "ForAda" }
  }

  @Test func slowStalledCoreUploadAndPersistence() async throws {
    let sender = Sender()
    sender.hangs = true
    let box = sender.outbox(slow: .milliseconds(20), stalled: .milliseconds(80))
    var outcomes: [DesignOutboxOutcome] = []
    let first = queue(box, "First", tool: .draw) { outcomes.append($0) }
    queue(box, "Second", tool: .draw)
    try await eventually("slow") { box.requests.first?.isSlow == true }
    #expect(box.requests.first?.status == .sending)
    try await eventually("stalled") { !outcomes.isEmpty }
    let stalledCopy = DesignRequestOutbox.Copy.stalled
    #expect(outcomes == [.failed(stalledCopy)] && box.requests.first?.isSlow == false)
    #expect(box.requests.first?.status == .failed(stalledCopy, canRetry: true))
    sender.hangs = false
    try await eventually("second sends") { sender.sent == ["Second"] && box.requests.count == 1 }
    box.remove(first)
    #expect(box.requests.isEmpty)
    let live = try await LiveComposer()
    live.acceptMessages()
    let filesPath = "\(sessionPath)/resources/files"
    live.server.route(
      filesPath, method: "POST", .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    live.composer.text = "my own draft"
    var coreOutcomes: [DesignOutboxOutcome] = []
    queue(DesignRequestOutbox(connection: live.store), "Make it red") { coreOutcomes.append($0) }
    try await eventually("core sent") { coreOutcomes == [.sent] }
    #expect(live.postedTexts == ["Make it red"] && live.composer.text == "my own draft")
    #expect(live.server.requests(to: filesPath, method: "POST").count == 1)

    let relaunchDir = makeTempDir("design-outbox")
    defer { try? FileManager.default.removeItem(at: relaunchDir) }
    let closed = Sender()
    closed.running = ["conv_a"]
    queue(closed.outbox(storage: .init(folder: relaunchDir)), "Rounder corners", tool: .draw)
    let afterSender = Sender()
    afterSender.running = ["conv_a"]
    let after = afterSender.outbox(storage: .init(folder: relaunchDir))
    after.restoreSaved()
    let restored = try #require(after.requests.first)
    #expect(restored.text == "Rounder corners" && restored.files == [Self.shot])
    #expect(restored.status == .failed(DesignRequestOutbox.Copy.restored, canRetry: true))
    afterSender.running = []
    try await Task.sleep(for: .milliseconds(40))
    #expect(afterSender.sent.isEmpty)
    after.retry(restored.id)
    try await eventually("retried") {
      afterSender.sent == ["Rounder corners"] && after.requests.isEmpty
    }
    let again = afterSender.outbox(storage: .init(folder: relaunchDir))
    again.restoreSaved()
    #expect(again.requests.isEmpty)
    let expiryDir = makeTempDir("design-outbox-expiry")
    defer { try? FileManager.default.removeItem(at: expiryDir) }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let expirySender = Sender()
    expirySender.running = ["conv_a"]
    let storage = DesignOutboxStorage(folder: expiryDir) { now }
    queue(expirySender.outbox(storage: storage, now: { now }), "Old", tool: .draw)
    now += 3_600
    expirySender.signedIn = Self.grace
    queue(expirySender.outbox(storage: storage, now: { now }), "Grace's", tool: .draw)
    let elsewhere = DesignOutboxOwner(server: "https://other.example.org", account: "ada")
    expirySender.signedIn = elsewhere
    queue(expirySender.outbox(storage: storage, now: { now }), "Elsewhere", tool: .draw)
    now += DesignOutboxStorage.lifetime
    let restoreAs: (DesignOutboxOwner) -> [String] = { owner in
      expirySender.signedIn = owner
      let restoredBox = expirySender.outbox(storage: DesignOutboxStorage(folder: expiryDir) { now })
      { now }
      restoredBox.restoreSaved()
      return restoredBox.requests.map(\.text)
    }
    #expect(
      restoreAs(Self.ada).isEmpty && restoreAs(elsewhere) == ["Elsewhere"]
        && restoreAs(Self.grace).isEmpty)
  }
}
