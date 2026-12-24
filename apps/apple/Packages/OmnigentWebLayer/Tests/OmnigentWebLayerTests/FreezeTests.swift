import AppKit
import Darwin
import Foundation
import OWLProtocol
import Testing

@testable import OmnigentWebLayer

@MainActor
final class FreezeClock {
  var nanos: UInt64 = 1_000_000_000_000

  func advance(seconds: Double) {
    nanos += UInt64(seconds * 1e9)
  }
}

@MainActor
@Suite("Freeze diagnostics on the client")
struct FreezeClientTests {
  private func fixture() -> (ProtocolFixture, FreezeClock) {
    let fixture = ProtocolFixture()
    let clock = FreezeClock()
    fixture.session.uptimeNanos = { clock.nanos }
    return (fixture, clock)
  }

  private func presented(_ fixture: ProtocolFixture) throws {
    try fixture.receive(.presented, WireEncoder().u64(.sequence, 1))
  }

  @Test("Detector tracks unanswered input stalls, unseen frames, and recovery")
  func detectorAndUnseenFrames() {
    var detector = FreezeDetector()
    let second: UInt64 = 1_000_000_000
    detector.noteInput(.move, sent: true, now: 10 * second)
    #expect(detector.tick(now: 20 * second) == .quiet)
    detector.noteInput(.click, sent: true, now: 20 * second)
    detector.noteInput(.key, sent: true, now: 21 * second)
    #expect(detector.tick(now: 22 * second) == .stalled(milliseconds: 2000, line: 1))
    #expect(detector.tick(now: 30 * second) == .quiet)
    detector.noteInput(.wheel, sent: true, now: 31 * second)
    #expect(detector.tick(now: 50 * second) == .stalled(milliseconds: 30_000, line: 3))
    detector.noteFrame(now: 51 * second)
    #expect(detector.tick(now: 52 * second) == .recovered(milliseconds: 32_000))

    var unseen = FreezeDetector()
    for tick in 2...5 {
      unseen.noteFrame(now: UInt64(tick) * second)
      let expected: FreezeDetector.Verdict =
        tick == 4 ? .stalled(milliseconds: 2000, line: 1) : .quiet
      #expect(unseen.tickUnseen(now: UInt64(tick) * second, showable: false) == expected)
    }
    unseen.noteFrame(now: 31 * second)
    #expect(unseen.tickUnseen(now: 31 * second, showable: true) == .recovered(milliseconds: 29_000))
  }

  @Test("Stall lines redact URLs, handle late ticks, and log host/offscreen transitions")
  func stallLinesLateTicksAndHostReports() throws {
    let (fixture, clock) = fixture()
    let view = fixture.webView
    view.url = URL(string: "https://example.com/secret/path?token=abc")
    view.setVisible(true)
    fixture.session.freezeLines.removeAll()
    try presented(fixture)
    view.renderer.forwardMouseEvent(try Offscreen.mouseEvent(.leftMouseDown), location: .zero)
    clock.advance(seconds: 2.1)
    fixture.session.freezeTick()
    let line = try #require(fixture.session.freezeLines.last)
    #expect(line.hasPrefix("kind=client-stall view=\(view.id) stalled_ms=2100 line=1 "))
    #expect(line.contains("site=example.com") && !line.contains("secret") && !line.contains("token"))

    clock.advance(seconds: 0.4)
    try presented(fixture)
    fixture.session.freezeTick()
    #expect(
      fixture.session.freezeLines.last
        == "kind=client-recovered view=\(view.id) stalled_ms=2500 frames=2")

    // Late timer tick logs timer-late before judging stalls.
    view.renderer.forwardMouseEvent(try Offscreen.mouseEvent(.leftMouseDown), location: .zero)
    clock.advance(seconds: 4)
    fixture.session.freezeTick()
    #expect(fixture.session.freezeLines.last?.hasPrefix("kind=client-timer-late ") == true)

    // Host health reports and truncation of hostile payloads.
    try fixture.receive(
      .healthReport,
      WireEncoder().u64(.healthKind, OWLHealthKind.viewStall.rawValue)
        .u64(.elapsedMilliseconds, 2100).string(.text, "kind=view-stall"))
    #expect(view.lastHostReport?.kindName == "view-stall")
    try fixture.receive(
      .healthReport,
      WireEncoder().u64(.healthKind, 99).string(.text, String(repeating: "x", count: 5000)))
    #expect(fixture.session.freezeLines.last?.count == "from=host ".count + 1000)
    try fixture.receive(.healthReport, WireEncoder().u64(.healthKind, 1))
    #expect(fixture.session.lastProtocolError != nil)
  }

  @Test("Host CPU share, ping backlog, and channel send failures appear in freeze state")
  func hostCPUAndChannelDiagnostics() throws {
    let (fixture, clock) = fixture()
    let session = fixture.session
    let process = try HostProcess(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
    defer { process.kill() }
    session.process = process
    var cpuNanos: UInt64? = 5_000_000_000
    session.hostCPUNanos = { _ in cpuNanos }
    fixture.webView.renderer.forwardMouseEvent(
      try Offscreen.mouseEvent(.leftMouseDown), location: .zero)
    clock.advance(seconds: 1)
    session.freezeTick()
    cpuNanos = 5_500_000_000
    clock.advance(seconds: 1)
    session.freezeTick()
    #expect(session.freezeStateText(now: clock.nanos).contains("cpu_pct:50 "))

    let channel = try HostChannel.listen(
      serviceName: "ai.omnigent.owl.test.\(getpid()).\(UUID().uuidString.prefix(8))")
    try channel.adoptPeer(try FakeHost.sendRight())
    session.channel = channel
    defer { session.tearDownConnection() }
    session.outstandingPing = (id: 7, sent: ContinuousClock.now.advanced(by: .milliseconds(-1500)))
    #expect(session.freezeStateText(now: clock.nanos).contains(" recv_queue=0 "))
    session.outgoingTap = nil
    channel.invalidate()
    #expect(throws: WebLayerError.channelFailed("The channel is closed.")) {
      try session.post(.ping, target: 0)
    }
    #expect(session.freezeStateText(now: clock.nanos).contains(" recv_queue=-1 send_failures=1 "))
  }

  @Test("Late-delivered input is detected from 300ms and still forwarded")
  func lateInputDetection() throws {
    let second: UInt64 = 1_000_000_000
    var detector = FreezeDetector()
    let now = 100 * second
    #expect(detector.noteDelivery(happened: now - 299_000_000, now: now) == nil)
    #expect(
      detector.noteDelivery(happened: now - 300_000_000, now: now)
        == FreezeDetector.LateInput(milliseconds: 300, count: 1, worstMilliseconds: 300))

    let (fixture, clock) = fixture()
    let seconds = Double(clock.nanos) / 1e9
    let lateClick = try #require(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: seconds - 1.5,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    fixture.webView.renderer.forwardMouseEvent(lateClick, location: .zero)
    #expect(
      fixture.session.freezeLines.last?.contains("kind=client-input-late ") == true
        && fixture.sent.count == 1)
  }
}

@Suite("Freeze rules and health formatting")
struct FreezeRulesTests {
  private let second: UInt64 = 1_000_000_000

  private func advance(
    _ episode: inout owl_stall_episode, at seconds: Double, since: UInt64, first: Double = 2,
    activity: UInt64 = 0, needsActivity: Bool = false
  ) -> owl_stall_step {
    let step = owl_stall_advance(
      episode, UInt64(seconds * 1e9), since, first, activity, needsActivity)
    episode = step.episode
    return step
  }

  @Test("Stall schedule, episodes, quiet gap, and activity-gated repeats")
  func scheduleAndEpisodes() {
    let due = [0, 1.9, 2, 10, 30, 60, 120].map { owl_stall_lines_due($0, 2) }
    #expect(due == [0, 0, 1, 2, 3, 4, 5])
    #expect(owl_stall_lines_due(.nan, 2) == 0)

    var episode = owl_stall_episode()
    let since = 100 * second
    #expect(advance(&episode, at: 102, since: since, activity: 1, needsActivity: true).line == 1)
    #expect(advance(&episode, at: 110, since: since, activity: 1, needsActivity: true).action == .none)
    #expect(advance(&episode, at: 130, since: since, activity: 2, needsActivity: true).line == 3)
    #expect(advance(&episode, at: 131, since: 0, needsActivity: true).action == .ended)
    // Quiet gap keeps two stall starts at least five seconds apart.
    var gap = owl_stall_episode()
    #expect(advance(&gap, at: 102, since: since).action == .report)
    #expect(advance(&gap, at: 102.5, since: 0).action == .ended)
    #expect(advance(&gap, at: 106, since: 103 * second).action == .none)
    #expect(advance(&gap, at: 107.1, since: 103 * second).action == .report)
  }

  @Test("View stall classification, stopped-frames probing, and input classes")
  func viewStallsAndInputClasses() {
    var activity = owl_view_activity()
    activity.visible = true
    activity.unanswered_input_nanos = 60 * second
    #expect(owl_view_stall_since(activity).reason == .input)
    activity.visible = false
    #expect(owl_view_stall_since(activity).reason == .inputWhileHidden)

    activity = owl_view_activity()
    activity.visible = true
    activity.steady_since_nanos = 10 * second
    activity.last_frame_nanos = 14 * second
    #expect(owl_view_stall_since(activity).reason == .none)
    #expect(owl_view_wants_frames_probe(activity, 16 * second))
    activity.frames_stopped_after_nanos = 14 * second
    #expect(owl_view_stall_since(activity).reason == .framesStopped)
    activity.last_input_nanos = 13 * second + second / 2
    #expect(owl_view_stall_since(activity).reason == .none)

    let mouse = OWLMessageKind.inputMouse.rawValue
    let key = OWLMessageKind.inputKey.rawValue
    #expect(owl_input_class(mouse, OWLMouseKind.down.rawValue, 0, 0) == .click)
    #expect(owl_input_class(mouse, OWLMouseKind.move.rawValue, 0, 0) == .move)
    #expect(owl_input_class(key, 0, OWLKeyKind.rawKeyDown.rawValue, 56) == .keyOther)
    #expect(owl_input_expects_frame(.click) && !owl_input_expects_frame(.move))
  }

  @Test("Health formatting terminates within capacity and sanitizes host site names")
  func healthLineFormatAndSanitization() {
    var health = owl_view_health()
    health.now_nanos = 10_000_000_000
    health.has_browser = true
    health.visible = true
    health.paints = 120
    withUnsafeMutableBytes(of: &health.site) { bytes in
      let site = unsafe bytes.bindMemory(to: CChar.self)
      unsafe owl_site_copy(site.baseAddress, site.count, "example.com/secret?token=abc")
    }
    var buffer = [CChar](repeating: 0x7f, count: 640)
    let length = unsafe owl_view_health_format(&health, &buffer, buffer.count)
    #expect(length < buffer.count && buffer[length] == 0)
    let text = String(bytes: buffer.prefix(length).map { UInt8(bitPattern: $0) }, encoding: .utf8)
    #expect(text?.contains("site=example.com ") == true && text?.contains("secret") == false)

    var small = [CChar](repeating: 0x7f, count: 32)
    let truncated = unsafe owl_view_health_format(&health, &small, small.count)
    #expect(truncated == 31 && small[31] == 0)
  }

  @Test("Renderer termination statuses map to readable messages and preserve host details")
  func rendererTermination() throws {
    let cases: [(Int64, Int64, String?, String)] = [
      (0, 256, "256", "It exited unexpectedly (exit code 1)."),
      (1, 9, "9", "It was killed (signal 9: a forced kill)."),
      (2, 11, "11", "It crashed (signal 11: an invalid memory access)."),
      (3, 0, "0", "It ran out of memory."),
      (4, 2, "The helper is missing.", "It could not be launched (error 2). The helper is missing."),
      (9, 7, "7", "It ended with unrecognised status 9 (code 7)."),
    ]
    for (status, code, hostMessage, expected) in cases {
      let fixture = ProtocolFixture()
      var fields = WireEncoder().i64(.status, status).i64(.errorCode, code)
      if let hostMessage { fields = fields.string(.message, hostMessage) }
      try fixture.receive(.rendererGone, fields)
      #expect(fixture.webView.lastError == .rendererTerminated(expected))
    }
  }
}
