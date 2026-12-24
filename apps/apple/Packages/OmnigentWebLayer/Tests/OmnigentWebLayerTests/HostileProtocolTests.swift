import AppKit
import Foundation
import OWLProtocol
import Testing

@testable import OmnigentWebLayer

extension ProtocolFixture {
  /// Waits, letting other main-actor tasks run, for `condition`.
  func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
  }
}

/// Repeatable random generator for wire payload fuzzing.
struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

@Suite("Wire payloads from a hostile host")
struct HostileWireTests {
  private func header(tag: UInt16, type: UInt8, length: UInt32) -> [UInt8] {
    [
      UInt8(tag & 0xFF), UInt8(tag >> 8), type, 0, UInt8(length & 0xFF),
      UInt8((length >> 8) & 0xFF), UInt8((length >> 16) & 0xFF), UInt8(length >> 24),
    ]
  }

  @Test func randomBytesDecodeOrThrowWithoutTrapping() {
    var generator = SeededGenerator(state: 0x1234_5678_9ABC_DEF1)
    var decoded = 0
    for _ in 0..<2000 {
      let count = Int.random(in: 0...64, using: &generator)
      let bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
      guard let fields = try? WireDecoder(bytes) else { continue }
      decoded += 1
      _ = fields.u64(.width)
      _ = fields.i64(.errorCode)
      _ = fields.double(.scale)
      _ = fields.bool(.visible)
      _ = fields.string(.URL)
      _ = fields.data(.PNG)
    }
    #expect(decoded > 0)
  }

  @Test func oversizedLengthsWrongScalarWidthsInvalidUTF8AndRepeatedFields() throws {
    let huge = header(tag: OWLField.URL.rawValue, type: 5, length: .max)
    #expect(throws: WebLayerError.self) { try WireDecoder(huge) }
    #expect(throws: WebLayerError.self) { try WireDecoder(huge + [1, 2, 3]) }

    var badScalars: [UInt8] = []
    badScalars +=
      header(tag: OWLField.width.rawValue, type: OWLFieldType.uInt64.rawValue, length: 7)
      + [UInt8](repeating: 1, count: 7)
    badScalars += header(tag: OWLField.errorCode.rawValue, type: OWLFieldType.int64.rawValue, length: 0)
    badScalars +=
      header(tag: OWLField.visible.rawValue, type: OWLFieldType.bool.rawValue, length: 2) + [1, 1]
    badScalars +=
      header(tag: OWLField.title.rawValue, type: OWLFieldType.string.rawValue, length: 3)
      + [0xFF, 0xFE, 0xC0]
    let malformed = try WireDecoder(badScalars)
    #expect(malformed.u64(.width) == nil && malformed.i64(.errorCode) == nil)
    #expect(malformed.bool(.visible, missing: true) && malformed.string(.title) == nil)

    let repeated = try WireDecoder(WireEncoder().u64(.width, 1).u64(.width, 2).bytes)
    #expect(repeated.u64(.width) == 2)
    let extreme = try WireDecoder(
      WireEncoder().u64(.width, .max).i64(.errorCode, .min).double(.scale, .nan).bytes)
    #expect(extreme.u64(.width) == .max && extreme.i64(.errorCode) == .min)
    #expect(extreme.double(.scale)?.isNaN == true)
  }
}

@MainActor
@Suite("Hostile prompts, downloads, and popups")
struct HostilePromptAndDownloadTests {
  @Test func missingFieldsDuplicateIDsColorAndFileChooserValidation() throws {
    let fixture = ProtocolFixture()
    for kind: OWLMessageKind in [
      .jsDialog, .permissionRequest, .fileChooser, .downloadRequest, .authRequest,
      .certificateError, .contextMenu, .colorChooser,
    ] {
      try? fixture.receive(kind, WireEncoder())
    }
    #expect(fixture.recorder.requested.count == 7 && fixture.webView.lastError != nil)

    let dup = ProtocolFixture()
    try dup.receive(.jsDialog, WireEncoder().u64(.promptID, .max))
    try dup.receive(.colorChooser, WireEncoder().u64(.promptID, .max))
    #expect(dup.webView.pendingPrompts.count == 2)
    try dup.receive(.promptCancelled, WireEncoder().u64(.promptID, .max))
    #expect(dup.webView.pendingPrompts.isEmpty)

    for badColor in ["", "#12345", "#GGGGGG", "#１２３４５６"] {
      dup.recorder.requested.removeAll()
      dup.sent.removeAll()
      try dup.receive(.colorChooser, WireEncoder().u64(.promptID, 1))
      if case .color(let color)? = dup.recorder.requested.last {
        color.choose(badColor)
        #expect(dup.last(.colorReply)?.bool(.accepted) == false)
      }
    }

    let https = try #require(URL(string: "https://a.example/x"))
    try dup.receive(.fileChooser, WireEncoder().u64(.promptID, 2))
    if case .fileChooser(let chooser)? = dup.recorder.requested.last {
      chooser.choose([https])
      #expect(dup.last(.fileChooserReply)?.bool(.accepted) == false)
    }

    try dup.receive(
      .certificateError,
      WireEncoder().u64(.promptID, 3).double(.certValidStart, .nan).bool(.overridable, false))
    if case .certificateError(let cert)? = dup.recorder.requested.last {
      cert.proceed()
      #expect(dup.last(.certificateReply) == nil && cert.isFinished)
    }
  }

  @Test func hostileDownloadsAndPopups() throws {
    let fixture = ProtocolFixture()
    try fixture.receive(
      .downloadRequest, WireEncoder().u64(.promptID, 1).u64(.downloadID, 7).i64(.totalBytes, 100))
    guard case .download(let request)? = fixture.recorder.requested.last else {
      Issue.record("expected download")
      return
    }
    #expect(request.save(to: try #require(URL(string: "https://a.example/"))) == nil)

    try fixture.receive(
      .downloadRequest, WireEncoder().u64(.promptID, 2).u64(.downloadID, 8).i64(.totalBytes, 100))
    guard case .download(let validReq)? = fixture.recorder.requested.last else { return }
    let download = try #require(validReq.save(to: URL(fileURLWithPath: "/tmp/never-written")))
    try fixture.receive(
      .downloadUpdated,
      WireEncoder().u64(.downloadID, 8).i64(.receivedBytes, -50).i64(.totalBytes, 100))
    #expect((download.fractionCompleted ?? -1) >= 0)
    try fixture.receive(
      .downloadUpdated,
      WireEncoder().u64(.downloadID, 8).i64(.receivedBytes, .max).i64(.totalBytes, 1))
    #expect(download.fractionCompleted == 1)

    // Popup with no opener or duplicate ID is rejected cleanly.
    try fixture.receive(.popupCreated, target: 500, WireEncoder())
    #expect(fixture.last(.viewClose) != nil)
    fixture.sent.removeAll()
    try fixture.receive(
      .popupCreated, target: fixture.webView.id, WireEncoder().u64(.openerID, fixture.webView.id))
    #expect(fixture.recorder.opened.isEmpty)
  }
}

@MainActor
@Suite("Hostile view messages and DevTools results")
struct HostileViewAndScriptTests {
  @Test func malformedNavigationHistorySelectionIMERectsAndUnknownKinds() throws {
    let fixture = ProtocolFixture()
    try fixture.receive(.urlChanged, WireEncoder().string(.URL, "http://[bad"))
    #expect(fixture.webView.url == nil)
    try fixture.receive(.loadProgress, WireEncoder().double(.progress, .nan))
    #expect(fixture.webView.estimatedProgress.isNaN)

    let entries =
      #"[{"url":"https://a.example/"},{"url":"http://[bad"},{"url":"https://c.example/","title":"C"}]"#
    let clamped = try WebNavigationHistory.parse(
      json: #"{"index":9223372036854775807,"entries":\#(entries)}"#)
    #expect(clamped.entries.count == 2 && clamped.currentIndex == 1)
    #expect(throws: WebLayerError.self) {
      try WebNavigationHistory.parse(json: #"{"index":1e300,"entries":[]}"#)
    }

    try fixture.receive(.imeCompositionChanged, WireEncoder().string(.rects, "not json"))
    #expect(fixture.webView.compositionCharacterRects.isEmpty)
    try fixture.receive(
      .textSelectionChanged, WireEncoder().i64(.rangeStart, -1).i64(.rangeEnd, .max))
    #expect(fixture.webView.selectedRange.length >= 0)

    try fixture.receive(
      .presented,
      WireEncoder().u64(.hostTimestampNanos, .max).u64(.presentedNanos, 0)
        .u64(.droppedFrames, .max))
    #expect(fixture.webView.statistics.framesPresented == 1)

    fixture.session.handle(
      IncomingMessage(
        kindValue: .max, request: 0, target: fixture.webView.id, protocolMajor: 0,
        fields: try WireDecoder([]), port: nil))
    #expect(fixture.session.lastProtocolError != nil)

    try fixture.receive(.viewClosed, WireEncoder())
    try fixture.receive(.titleChanged, WireEncoder().string(.title, "late"))
    #expect(fixture.webView.status == .closed && fixture.webView.title.isEmpty)
  }

  @Test func hostileScriptValuesAndDeepNesting() throws {
    func eval(_ result: String) throws -> WebScriptValue {
      try WebScriptValue.fromEvaluateResult(json: #"{"result":\#(result)}"#)
    }
    #expect(try eval(#"{"unserializableValue":"Infinity"}"#) == .number(.infinity))
    #expect(try eval(#"{"unserializableValue":"-Infinity"}"#) == .number(-.infinity))
    #expect(throws: WebLayerError.unsupportedScriptResult("Window")) {
      try eval(#"{"type":"object","className":"Window"}"#)
    }
    #expect(throws: WebLayerError.scriptFailed("Uncaught")) {
      try WebScriptValue.fromEvaluateResult(json: #"{"exceptionDetails":{"text":"Uncaught"}}"#)
    }
    for invalid in ["", "1", "null", "[]", "{", "\u{0}"] {
      #expect(throws: WebLayerError.self) { try WebScriptValue.fromEvaluateResult(json: invalid) }
    }
    let nested = String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)
    #expect(throws: WebLayerError.self) { try eval(#"{"value":\#(nested)}"#) }
  }
}
