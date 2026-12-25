import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@Suite("Design request outbox")
struct DesignRequestOutboxTests {
  private typealias Copy = DesignRequestOutbox.Copy
  final class Sender {
    var running: Set<String> = []
    var fails: [any Error] = []
    var sent: [String] = []
    var signedIn: DesignOutboxOwner? = DesignRequestOutboxTests.ada
    var hangs = false
    func outbox(
      storage: DesignOutboxStorage? = nil, now: @escaping () -> Date = Date.init,
      slow: Duration = .seconds(60), stalled: Duration = .seconds(180)
    ) -> DesignRequestOutbox {
      var timing = DesignRequestOutbox.Timing(poll: .milliseconds(5), turnStart: .milliseconds(30))
      (timing.slow, timing.stalled) = (slow, stalled)
      return .init(
        timing: timing, isRunning: { self.running.contains($0) }, owner: { self.signedIn },
        storage: storage, now: now,
        deliver: { req in
          while self.hangs { try await Task.sleep(for: .milliseconds(5)) }
          if !self.fails.isEmpty { throw self.fails.removeFirst() }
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
    _ box: DesignRequestOutbox, _ text: String, sid: String = "conv_a",
    tool: DesignOutboxRequest.Tool = .annotate,
    out: @escaping (DesignOutboxOutcome) -> Void = { _ in }
  ) -> UUID {
    box.queue(
      .init(tool: tool, label: "Annotate \(text)", text: text, files: [Self.shot]), to: sid,
      outcome: out)
  }
  @Test func queueOrderingFailuresAndAccountGuard() async throws {
    let snd = Sender()
    snd.running = ["conv_a"]
    let box = snd.outbox()
    var outs: [DesignOutboxOutcome] = []
    queue(box, "Bigger") { outs.append($0) }
    try await Task.sleep(for: .milliseconds(40))
    #expect(snd.sent.isEmpty && box.requests(in: "conv_a").first?.status == .waiting)
    snd.running = []
    try await waitFor { outs == [.sent] }
    #expect(snd.sent == ["Bigger"] && box.requests.isEmpty)
    for (txt, sid) in [("First", "conv_a"), ("Second", "conv_a"), ("Elsewhere", "conv_b")] {
      queue(box, txt, sid: sid)
    }
    try await waitFor { snd.sent.count == 4 }
    let (idx1, idx2) = (
      try #require(snd.sent.firstIndex(of: "First")),
      try #require(snd.sent.firstIndex(of: "Second"))
    )
    #expect(idx2 > idx1)
    func checkFail(
      _ txt: String, _ copy: String, retry: Bool = true, afterQueue: () -> Void = {},
      beforeRetry: () -> Void = {}
    ) async throws {
      var res: [DesignOutboxOutcome] = []
      let id = queue(box, txt) { res.append($0) }
      afterQueue()
      try await waitFor { !res.isEmpty }
      #expect(
        res == [.failed(copy)] && box.requests.first?.status == .failed(copy, canRetry: true)
          && snd.sent.last != txt)
      if retry {
        beforeRetry()
        box.retry(id)
        try await waitFor { res.count == 2 }
        #expect(res.last == .sent && snd.sent.last == txt)
      } else {
        box.remove(id)
        #expect(box.requests.isEmpty)
      }
    }
    snd.fails = [
      CoreError.Session(
        kind: .hostOffline, message: "offline", detail: nil, requiresSignIn: false,
        deliveryUncertain: false)
    ]
    try await checkFail("RetryMe", Copy.hostOffline)
    snd.fails = [CoreError.InvalidState(message: "nope")]
    try await checkFail("Other", "Couldn't send: nope", retry: false)
    snd.running = ["conv_a"]
    try await checkFail(
      "ForAda", Copy.accountChanged, afterQueue: { (snd.signedIn, snd.running) = (Self.grace, []) },
      beforeRetry: { snd.signedIn = Self.ada })
  }
  @Test func slowStalledCoreUploadAndPersistence() async throws {
    let snd = Sender()
    snd.hangs = true
    let box = snd.outbox(slow: .milliseconds(20), stalled: .milliseconds(80))
    var outs: [DesignOutboxOutcome] = []
    let first = queue(box, "First", tool: .draw) { outs.append($0) }
    queue(box, "Second", tool: .draw)
    try await waitFor { box.requests.first?.isSlow == true }
    #expect(box.requests.first?.status == .sending)
    try await waitFor { !outs.isEmpty }
    #expect(outs == [.failed(Copy.stalled)] && box.requests.first?.isSlow == false)
    #expect(box.requests.first?.status == .failed(Copy.stalled, canRetry: true))
    snd.hangs = false
    try await waitFor { snd.sent == ["Second"] && box.requests.count == 1 }
    box.remove(first)
    #expect(box.requests.isEmpty)
    let live = try await Live()
    live.accept()
    live.allowUpload()
    live.comp.text = "my own draft"
    var coreOut: [DesignOutboxOutcome] = []
    queue(DesignRequestOutbox(connection: live.store), "Make it red") { coreOut.append($0) }
    try await waitFor { coreOut == [.sent] }
    #expect(live.sent == ["Make it red"] && live.comp.text == "my own draft")
    #expect(live.srv.hits("\(convA)/resources/files", "POST") == 1)
    let root = makeTempDir("design-outbox")
    defer { rmDir(root) }
    let (relDir, expDir, closed, afterSnd) = (
      root.appending(path: "rel"), root.appending(path: "exp"), Sender(), Sender()
    )
    (closed.running, afterSnd.running) = (["conv_a"], ["conv_a"])
    queue(closed.outbox(storage: .init(folder: relDir)), "Rounder corners", tool: .draw)
    let after = afterSnd.outbox(storage: .init(folder: relDir))
    after.restoreSaved()
    let rest = try #require(after.requests.first)
    #expect(
      rest.text == "Rounder corners" && rest.files == [Self.shot]
        && rest.status == .failed(Copy.restored, canRetry: true))
    afterSnd.running = []
    try await Task.sleep(for: .milliseconds(40))
    #expect(afterSnd.sent.isEmpty)
    after.retry(rest.id)
    try await waitFor { afterSnd.sent == ["Rounder corners"] && after.requests.isEmpty }
    let again = afterSnd.outbox(storage: .init(folder: relDir))
    again.restoreSaved()
    #expect(again.requests.isEmpty)
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let expSnd = Sender()
    expSnd.running = ["conv_a"]
    let (stor, other) = (
      DesignOutboxStorage(folder: expDir) { now },
      DesignOutboxOwner(server: "https://other.example.org", account: "ada")
    )
    for (owner, shift, label) in [
      (Self.ada, 0.0, "Old"), (Self.grace, 3_600.0, "Grace's"), (other, 0.0, "Elsewhere"),
    ] {
      (now, expSnd.signedIn) = (now + shift, owner)
      queue(expSnd.outbox(storage: stor, now: { now }), label, tool: .draw)
    }
    now += DesignOutboxStorage.lifetime
    let restoreAs: (DesignOutboxOwner) -> [String] = { owner in
      expSnd.signedIn = owner
      let rBox = expSnd.outbox(storage: .init(folder: expDir) { now }, now: { now })
      rBox.restoreSaved()
      return rBox.requests.map(\.text)
    }
    #expect(
      restoreAs(Self.ada).isEmpty && restoreAs(other) == ["Elsewhere"]
        && restoreAs(Self.grace).isEmpty)
  }
}
