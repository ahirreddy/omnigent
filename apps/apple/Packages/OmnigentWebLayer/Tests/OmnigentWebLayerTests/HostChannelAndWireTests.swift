import AppKit
import Darwin
import Foundation
import OWLProtocol
import OmnigentInput
import Testing

@testable import OmnigentWebLayer

nonisolated(unsafe) private var untakenPortMessages = 0
nonisolated(unsafe) private var deliveredPayloads: [[UInt8]] = []
nonisolated(unsafe) private var deliveredEvents: [owl_channel_event] = []

private nonisolated func countMessage(
  _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<owl_message>
) {
  unsafe untakenPortMessages += 1
}

private nonisolated func ignoreEvent(_: UnsafeMutableRawPointer?, _: owl_channel_event, _: Int64) {}

private nonisolated func recordPayload(
  _: UnsafeMutableRawPointer?, _ message: UnsafeMutablePointer<owl_message>
) {
  let length = unsafe message.pointee.payload_length
  let payload =
    unsafe message.pointee.payload.map {
      unsafe Array(UnsafeBufferPointer(start: $0, count: length))
    } ?? []
  unsafe deliveredPayloads.append(payload)
}

private nonisolated func recordEvent(
  _: UnsafeMutableRawPointer?, _ event: owl_channel_event, _: Int64
) {
  if event != OWL_CHANNEL_EVENT_CANCELLED { unsafe deliveredEvents.append(event) }
}

@MainActor
private final class ListeningChannel {
  let channel: HostChannel
  var events: [HostChannel.Event] = []
  private let service: String

  init() throws {
    service = "ai.omnigent.tests.channel.\(UUID().uuidString)"
    channel = try HostChannel.listen(serviceName: service)
    channel.onEvent = { [weak self] event in self?.events.append(event) }
    channel.start()
  }

  func sendFromPeer(
    kind: UInt16, payload: [UInt8], port: mach_port_t = mach_port_t(MACH_PORT_NULL),
    disposition: Int32 = MACH_MSG_TYPE_COPY_SEND
  ) throws {
    var raw: OpaquePointer?
    try #require(unsafe owl_channel_connect(service, &raw) == KERN_SUCCESS)
    let peer = unsafe try #require(raw)
    defer { unsafe owl_channel_destroy(peer) }
    let sent = payload.withUnsafeBytes { buffer in
      unsafe owl_channel_send(
        peer, kind, 0, 0, buffer.baseAddress, buffer.count, port,
        mach_msg_type_name_t(disposition), 1000)
    }
    try #require(sent == KERN_SUCCESS)
  }

  var port: mach_port_t {
    get throws { unsafe owl_channel_receive_port(try #require(channel.handle)) }
  }

  func sendGarbage(size: Int = MemoryLayout<mach_msg_header_t>.size, complex: Bool = false) throws {
    let port = try port
    try #require(
      mach_port_insert_right(
        unsafe mach_task_self_, port, port, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND))
        == KERN_SUCCESS)
    var header = mach_msg_header_t()
    header.msgh_bits =
      mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND) | (complex ? MACH_MSGH_BITS_COMPLEX : 0)
    header.msgh_size = mach_msg_size_t(size)
    header.msgh_remote_port = port
    header.msgh_id = 1234
    var bytes = [UInt8](repeating: 0, count: size)
    let sent = bytes.withUnsafeMutableBytes { raw in
      unsafe raw.storeBytes(of: header, as: mach_msg_header_t.self)
      return unsafe mach_msg(
        raw.baseAddress?.assumingMemoryBound(to: mach_msg_header_t.self), MACH_SEND_MSG,
        header.msgh_size, 0, mach_port_t(MACH_PORT_NULL), 0, mach_port_t(MACH_PORT_NULL))
    }
    try #require(sent == KERN_SUCCESS)
  }

  var messages: Int { events.count { if case .message = $0 { true } else { false } } }
  var failures: [String] {
    events.compactMap {
      if case .failure(let error) = $0 { error.localizedDescription } else { nil }
    }
  }

  func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<400 {
      if condition() { return true }
      do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
    }
    return condition()
  }
}

@MainActor
@Suite("Host Mach channel", .serialized)
struct HostChannelMachTests {
  @Test("Valid messages and ports arrive; malformed, oversized, and wrong-PID messages are rejected")
  func deliveryValidationAndSecurity() async throws {
    let listening = try ListeningChannel()
    let (right, receive) = try FakeHost.sendRightWithReceive()
    defer { withExtendedLifetime(right) {} }
    try listening.sendFromPeer(
      kind: OWLMessageKind.hello.rawValue,
      payload: WireEncoder().string(.token, "secret").bytes, port: receive,
      disposition: MACH_MSG_TYPE_MAKE_SEND)
    #expect(await listening.eventually { listening.messages == 1 })
    if case .message(let msg)? = listening.events.first {
      #expect(msg.kind == .hello && msg.fields.string(.token) == "secret" && msg.port != nil)
    }

    // Malformed envelope, oversized message, and send-once right are rejected, channel stays alive.
    try listening.sendGarbage()
    try listening.sendGarbage(size: 32 * 1024)
    try listening.sendFromPeer(
      kind: OWLMessageKind.pong.rawValue, payload: [], port: receive,
      disposition: MACH_MSG_TYPE_MAKE_SEND_ONCE)
    #expect(await listening.eventually { listening.failures.count >= 3 })
    #expect(listening.messages == 1)

    // Wrong expected PID rejects sender.
    listening.channel.expect(pid: 1)
    try listening.sendFromPeer(kind: OWLMessageKind.pong.rawValue, payload: [])
    #expect(await listening.eventually { listening.failures.contains { $0.contains("Rejected") } })
    #expect(listening.messages == 1)
  }

  @Test("Peer death, full queue, second peer, service conflict, and fault injection")
  func lifecycleAndFaults() async throws {
    let service = "ai.omnigent.tests.taken.\(UUID().uuidString)"
    let first = try HostChannel.listen(serviceName: service)
    defer { withExtendedLifetime(first) {} }
    #expect(throws: WebLayerError.self) { try HostChannel.listen(serviceName: service) }

    let listening = try ListeningChannel()
    let (right, receive) = try FakeHost.sendRightWithReceive()
    try listening.channel.adoptPeer(right)
    #expect(throws: WebLayerError.self) { try listening.channel.adoptPeer(try FakeHost.sendRight()) }
    try listening.channel.send(.ping)
    #expect(
      mach_port_mod_refs(
        unsafe mach_task_self_, receive, mach_port_right_t(MACH_PORT_RIGHT_RECEIVE), -1)
        == KERN_SUCCESS)
    #expect(
      await listening.eventually {
        listening.events.contains { if case .peerDied = $0 { true } else { false } }
      })
    #expect(throws: WebLayerError.self) { try listening.channel.send(.ping) }

    let full = try ListeningChannel()
    try full.channel.adoptPeer(try FakeHost.fullPort())
    #expect(throws: WebLayerError.self) { try full.channel.send(.ping) }

    for fault in [OWL_CHANNEL_FAULT_QUEUE_LIMIT, OWL_CHANNEL_FAULT_ALLOC] {
      var raw: OpaquePointer?
      owl_channel_inject_fault(fault)
      #expect(
        unsafe owl_channel_create_listener("ai.omnigent.tests.f.\(UUID())", &raw)
          == KERN_RESOURCE_SHORTAGE)
      #expect(unsafe raw == nil)
    }
    for fault in [OWL_CHANNEL_FAULT_ALLOCATE_PORT, OWL_CHANNEL_FAULT_ARM_DEAD_NAME] {
      var raw: OpaquePointer?
      owl_channel_inject_fault(fault)
      #expect(unsafe owl_channel_connect(service, &raw) == KERN_RESOURCE_SHORTAGE)
      #expect(unsafe raw == nil)
    }
  }

  @Test("Audit trailer validates bounds and untaken received ports are released")
  func auditTrailerAndPortRelease() async throws {
    let headerSize = MemoryLayout<mach_msg_header_t>.size
    let trailerSize = MemoryLayout<mach_msg_audit_trailer_t>.size
    var header = mach_msg_header_t()
    header.msgh_size = mach_msg_size_t(headerSize)
    var trailer = mach_msg_audit_trailer_t()
    trailer.msgh_trailer_size = mach_msg_trailer_size_t(trailerSize)
    trailer.msgh_audit.val.5 = 4242
    var bytes = [UInt8](repeating: 0, count: headerSize + trailerSize)
    func sender(capacity: Int) -> pid_t {
      bytes.withUnsafeMutableBytes { raw in
        unsafe raw.storeBytes(of: header, as: mach_msg_header_t.self)
        unsafe raw.storeBytes(
          of: trailer, toByteOffset: headerSize, as: mach_msg_audit_trailer_t.self)
        guard let start = raw.baseAddress else { return 0 }
        return unsafe owl_audit_sender(start, capacity)
      }
    }
    #expect(sender(capacity: bytes.count) == 4242 && sender(capacity: bytes.count - 1) == -1)

    let service = "ai.omnigent.tests.port.\(UUID().uuidString)"
    var raw: OpaquePointer?
    try #require(unsafe owl_channel_create_listener(service, &raw) == KERN_SUCCESS)
    let channel = unsafe try #require(raw)
    defer { unsafe owl_channel_destroy(channel) }
    unsafe untakenPortMessages = 0
    unsafe owl_channel_start(channel, .main, nil, countMessage, ignoreEvent)

    var connected: OpaquePointer?
    try #require(unsafe owl_channel_connect(service, &connected) == KERN_SUCCESS)
    let peer = unsafe try #require(connected)
    defer { unsafe owl_channel_destroy(peer) }
    let (right, port) = try FakeHost.sendRightWithReceive()
    defer { withExtendedLifetime(right) {} }
    let task = unsafe mach_task_self_
    var before: mach_port_urefs_t = 0
    unsafe mach_port_get_refs(task, port, mach_port_right_t(MACH_PORT_RIGHT_SEND), &before)
    #expect(
      unsafe owl_channel_send(
        peer, OWLMessageKind.pong.rawValue, 0, 0, nil, 0, port,
        mach_msg_type_name_t(MACH_MSG_TYPE_COPY_SEND), 1000) == KERN_SUCCESS)
    for _ in 0..<400 where unsafe untakenPortMessages == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    var after: mach_port_urefs_t = 0
    unsafe mach_port_get_refs(task, port, mach_port_right_t(MACH_PORT_RIGHT_SEND), &after)
    #expect(unsafe untakenPortMessages == 1 && after == before)
  }

  @Test("Inline and out-of-line payloads across the Mach trailer boundary arrive intact")
  func payloadsAcrossInlineAndOOLBoundaries() async throws {
    let inlineMax = Int(OWL_INLINE_PAYLOAD_MAX)
    let sizes = [4044, 4048, inlineMax, inlineMax + 1, 1 << 20]
    let payloads = sizes.map { size in
      (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ size) }
    }
    let service = "ai.omnigent.tests.sizes.\(UUID().uuidString)"
    var raw: OpaquePointer?
    try #require(unsafe owl_channel_create_listener(service, &raw) == KERN_SUCCESS)
    let channel = unsafe try #require(raw)
    defer { unsafe owl_channel_destroy(channel) }
    unsafe deliveredPayloads = []
    unsafe deliveredEvents = []
    unsafe owl_channel_start(channel, .main, nil, recordPayload, recordEvent)

    var connected: OpaquePointer?
    try #require(unsafe owl_channel_connect(service, &connected) == KERN_SUCCESS)
    let peer = unsafe try #require(connected)
    defer { unsafe owl_channel_destroy(peer) }
    for payload in payloads {
      let sent = payload.withUnsafeBytes { buffer in
        unsafe owl_channel_send(
          peer, OWLMessageKind.evaluate.rawValue, 0, 0, buffer.baseAddress, buffer.count,
          mach_port_t(MACH_PORT_NULL), mach_msg_type_name_t(MACH_MSG_TYPE_COPY_SEND), 1000)
      }
      #expect(sent == KERN_SUCCESS)
    }
    for _ in 0..<400 where unsafe deliveredPayloads.count + deliveredEvents.count < sizes.count {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(unsafe deliveredEvents.isEmpty && deliveredPayloads == payloads)
  }
}

@Suite("Wire format, DevTools results, and key translation")
struct WireAndDecodingTests {
  @Test func wireEncodingRoundTripsSkipsUnknownTagsAndRejectsTruncation() throws {
    let encoded = WireEncoder()
      .u64(.width, 42).i64(.errorCode, -3).double(.scale, 2.5).bool(.visible, true)
      .string(.URL, "https://example.com/é").bytes(.PNG, [0, 1, 2, 255])
    let decoded = try WireDecoder(encoded.bytes)
    #expect(decoded.u64(.width) == 42 && decoded.i64(.errorCode) == -3)
    #expect(decoded.double(.scale) == 2.5 && decoded.bool(.visible))
    #expect(decoded.string(.URL) == "https://example.com/é")
    #expect(decoded.data(.PNG) == Data([0, 1, 2, 255]))
    #expect(WireEncoder().string(.URL, "ab").bytes == [21, 0, 5, 0, 2, 0, 0, 0, 97, 98])

    var withUnknown = WireEncoder().u64(.width, 7).bytes
    withUnknown += [0xFF, 0x7F, 1, 0, 8, 0, 0, 0] + [UInt8](repeating: 9, count: 8)
    withUnknown += WireEncoder().u64(.height, 8).bytes
    let skipped = try WireDecoder(withUnknown)
    #expect(skipped.u64(.width) == 7 && skipped.u64(.height) == 8)

    #expect(throws: WebLayerError.self) { try WireDecoder(Array(encoded.bytes.dropLast())) }
    #expect(throws: WebLayerError.self) {
      try decoded.require(decoded.u64(.URL), .URL, in: .viewResize)
    }
  }

  @Test func devToolsEvaluateResultsAndInputTranslation() throws {
    #expect(
      try WebScriptValue.fromEvaluateResult(
        json: #"{"result":{"type":"object","value":{"a":[true,null,"x"]}}}"#)
        == .object(["a": .array([.bool(true), .null, .string("x")])]))
    #expect(throws: WebLayerError.scriptFailed("Error: boom")) {
      try WebScriptValue.fromEvaluateResult(
        json: #"{"result":{"type":"object"},"exceptionDetails":{"exception":{"description":"Error: boom"}}}"#)
    }
    #expect(DevToolsJSON.failureMessage(#"{"message":"no target"}"#) == "no target")

    #expect(AgentKey.enter.keyInputs(modifiers: []).map(\.kind) == [.rawKeyDown, .char, .keyUp])
    let event = try #require(
      InputTranslator.unhandledKeyEvent(
        UnhandledKey(
          keyCode: 32, modifiers: [.command, .shift], character: 85, unmodifiedCharacter: 117),
        template: nil, windowNumber: 0))
    #expect(event.type == .keyDown && event.keyCode == 32 && event.charactersIgnoringModifiers == "u")
  }
}
