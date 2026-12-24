internal import Darwin
internal import Foundation
internal import OWLProtocol

/// Owns one user reference to a Mach send right and releases it unless taken.
final class MachSendRight {
  private(set) var name: mach_port_t

  init(name: mach_port_t) { self.name = name }

  func take() -> mach_port_t {
    let taken = name
    name = mach_port_t(MACH_PORT_NULL)
    return taken
  }

  isolated deinit {
    if name != mach_port_t(MACH_PORT_NULL) {
      _ = owl_port_release(name)
    }
  }
}

/// A message from the host, copied out of the Mach buffer.
struct IncomingMessage {
  let kindValue: UInt16
  let request: UInt64
  let target: UInt64
  let protocolMajor: UInt16
  let fields: WireDecoder
  let port: MachSendRight?

  /// The kind, or `nil` past the newest kind this client knows.
  var kind: OWLMessageKind? {
    kindValue <= OWLMessageKind.agentDragIntercepted.rawValue
      ? OWLMessageKind(rawValue: kindValue) : nil
  }
}

/// Client end of the OWL Mach channel, delivering events on the main queue.
@safe final class HostChannel {
  enum Event {
    case message(IncomingMessage)
    case peerDied
    case failure(WebLayerError)
  }

  private(set) var handle: OpaquePointer?
  private var started = false
  let serviceName: String
  var onEvent: ((Event) -> Void)?

  private init(handle: OpaquePointer, serviceName: String) {
    unsafe self.handle = handle
    self.serviceName = serviceName
  }

  static func listen(serviceName: String) throws(WebLayerError) -> HostChannel {
    var raw: OpaquePointer?
    let result = unsafe owl_channel_create_listener(serviceName, &raw)
    guard result == KERN_SUCCESS, let raw = unsafe raw else {
      throw .channelFailed(
        "bootstrap_check_in(\(serviceName)) failed: \(Self.describe(result)) (\(result)).")
    }
    return unsafe HostChannel(handle: raw, serviceName: serviceName)
  }

  static func describe(_ code: kern_return_t) -> String {
    unsafe String(cString: owl_error_string(code))
  }

  func start() {
    guard let handle = unsafe handle, !started else { return }
    started = true
    let sink = ChannelSink(channel: self)
    let context = unsafe Unmanaged.passRetained(sink).toOpaque()
    unsafe owl_channel_start(
      handle, DispatchQueue.main, context, channelMessageThunk, channelEventThunk)
  }

  func expect(pid: pid_t) {
    guard let handle = unsafe handle else { return }
    unsafe owl_channel_set_expected_pid(handle, pid)
  }

  func adoptPeer(_ right: MachSendRight) throws(WebLayerError) {
    guard let handle = unsafe handle else { throw .channelFailed("The channel is closed.") }
    let result = unsafe owl_channel_set_peer(handle, right.take())
    guard result == KERN_SUCCESS else {
      throw .channelFailed("Cannot adopt the host port: \(Self.describe(result)).")
    }
  }

  func send(
    _ kind: OWLMessageKind, request: UInt64 = 0, target: UInt64 = 0,
    _ fields: WireEncoder = WireEncoder()
  ) throws(WebLayerError) {
    guard let handle = unsafe handle else { throw .channelFailed("The channel is closed.") }
    let result = fields.bytes.withUnsafeBytes { buffer in
      unsafe owl_channel_send(
        handle, kind.rawValue, request, target, buffer.baseAddress, buffer.count,
        mach_port_t(MACH_PORT_NULL), mach_msg_type_name_t(MACH_MSG_TYPE_COPY_SEND), 100)
    }
    guard result == KERN_SUCCESS else {
      throw .channelFailed(
        "Sending message \(kind.rawValue) failed: \(Self.describe(result)) (\(result)).")
    }
  }

  var receiveBacklog: Int64 {
    guard let handle = unsafe handle else { return -1 }
    return unsafe owl_channel_receive_backlog(handle)
  }

  func invalidate() {
    guard let handle = unsafe handle else { return }
    unsafe self.handle = nil
    onEvent = nil
    unsafe owl_channel_destroy(handle)
  }

  fileprivate func deliver(_ event: Event) { onEvent?(event) }
}

private final class ChannelSink {
  weak var channel: HostChannel?
  init(channel: HostChannel) { self.channel = channel }
}

private nonisolated func channelMessageThunk(
  _ context: UnsafeMutableRawPointer?, _ message: UnsafeMutablePointer<owl_message>
) {
  guard let context = unsafe context else { return }
  let payload: [UInt8] =
    unsafe message.pointee.payload.map { pointer in
      unsafe Array(UnsafeBufferPointer(start: pointer, count: message.pointee.payload_length))
    } ?? []
  let port = unsafe owl_message_take_port(message)
  let kind = unsafe message.pointee.kind
  let request = unsafe message.pointee.request
  let target = unsafe message.pointee.target
  let major = unsafe message.pointee.protocol_major
  let address = UInt(bitPattern: context)
  MainActor.assumeIsolated {
    guard let context = unsafe UnsafeMutableRawPointer(bitPattern: address) else { return }
    let sink = unsafe Unmanaged<ChannelSink>.fromOpaque(context).takeUnretainedValue()
    let right = port == mach_port_t(MACH_PORT_NULL) ? nil : MachSendRight(name: port)
    guard let channel = sink.channel else { return }
    do throws(WebLayerError) {
      let fields = try WireDecoder(payload)
      channel.deliver(
        .message(
          IncomingMessage(
            kindValue: kind, request: request, target: target, protocolMajor: major,
            fields: fields, port: right)))
    } catch {
      channel.deliver(.failure(error))
    }
  }
}

private nonisolated func channelEventThunk(
  _ context: UnsafeMutableRawPointer?, _ event: owl_channel_event, _ detail: Int64
) {
  guard let context = unsafe context else { return }
  let address = UInt(bitPattern: context)
  MainActor.assumeIsolated {
    guard let context = unsafe UnsafeMutableRawPointer(bitPattern: address) else { return }
    let unmanaged = unsafe Unmanaged<ChannelSink>.fromOpaque(context)
    if event == OWL_CHANNEL_EVENT_CANCELLED {
      unsafe unmanaged.release()
      return
    }
    guard let channel = unsafe unmanaged.takeUnretainedValue().channel else { return }
    switch event {
    case OWL_CHANNEL_EVENT_PEER_DIED:
      channel.deliver(.peerDied)
    case OWL_CHANNEL_EVENT_RECEIVE_FAILED:
      channel.deliver(
        .failure(
          .channelFailed("Receiving failed: \(HostChannel.describe(kern_return_t(detail))).")))
    case OWL_CHANNEL_EVENT_SENDER_REJECTED:
      channel.deliver(.failure(.channelFailed("Rejected a message from process \(detail).")))
    case OWL_CHANNEL_EVENT_MALFORMED:
      channel.deliver(.failure(.channelFailed("Dropped a malformed message of \(detail) bytes.")))
    case OWL_CHANNEL_EVENT_TOO_LARGE:
      channel.deliver(
        .failure(
          .channelFailed("Dropped a message of \(detail) bytes, more than the channel takes.")))
    default:
      channel.deliver(.failure(.channelFailed("Unknown channel event \(event.rawValue).")))
    }
  }
}

/// Builds a little-endian tagged OWL payload (`owl_protocol.h`).
nonisolated struct WireEncoder: Sendable {
  private(set) var bytes: [UInt8] = []

  func u64(_ tag: OWLField, _ value: UInt64) -> Self {
    appending(tag, .uInt64, value.littleEndianBytes)
  }

  func i64(_ tag: OWLField, _ value: Int64) -> Self {
    appending(tag, .int64, UInt64(bitPattern: value).littleEndianBytes)
  }

  func double(_ tag: OWLField, _ value: Double) -> Self {
    appending(tag, .double, value.bitPattern.littleEndianBytes)
  }

  func bool(_ tag: OWLField, _ value: Bool) -> Self {
    appending(tag, .bool, [value ? 1 : 0])
  }

  func string(_ tag: OWLField, _ value: String) -> Self {
    appending(tag, .string, Array(value.utf8))
  }

  func bytes(_ tag: OWLField, _ value: [UInt8]) -> Self {
    appending(tag, .bytes, value)
  }

  private func appending(_ tag: OWLField, _ type: OWLFieldType, _ value: [UInt8]) -> Self {
    var copy = self
    copy.bytes += tag.rawValue.littleEndianBytes
    copy.bytes.append(type.rawValue)
    copy.bytes.append(0)
    copy.bytes += UInt32(value.count).littleEndianBytes
    copy.bytes += value
    return copy
  }
}

/// Reads a tagged OWL payload while skipping unknown tags for forward compatibility.
nonisolated struct WireDecoder: Sendable {
  private struct Field: Sendable {
    let type: UInt8
    let range: Range<Int>
  }

  private let bytes: [UInt8]
  private let fields: [UInt16: Field]

  init(_ bytes: [UInt8]) throws(WebLayerError) {
    var fields: [UInt16: Field] = [:]
    var offset = 0
    while offset < bytes.count {
      guard bytes.count - offset >= 8 else {
        throw .channelFailed("Truncated field header at offset \(offset).")
      }
      let tag = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
      let type = bytes[offset + 2]
      let length = Int(Self.readU32(bytes, at: offset + 4))
      offset += 8
      guard bytes.count - offset >= length else {
        throw .channelFailed("Field \(tag) claims \(length) bytes past the payload.")
      }
      fields[tag] = Field(type: type, range: offset..<(offset + length))
      offset += length
    }
    self.bytes = bytes
    self.fields = fields
  }

  func u64(_ tag: OWLField) -> UInt64? { scalar(tag, .uInt64).map(Self.readU64) }
  func i64(_ tag: OWLField) -> Int64? { scalar(tag, .int64).map { Int64(bitPattern: Self.readU64($0)) } }
  func double(_ tag: OWLField) -> Double? { scalar(tag, .double).map { Double(bitPattern: Self.readU64($0)) } }
  func url(_ tag: OWLField) -> URL? { string(tag).flatMap(URL.init(string:)) }

  func bool(_ tag: OWLField, missing: Bool = false) -> Bool {
    guard let field = fields[tag.rawValue], field.type == OWLFieldType.bool.rawValue,
      field.range.count == 1
    else { return missing }
    return bytes[field.range.lowerBound] != 0
  }

  func string(_ tag: OWLField) -> String? {
    guard let field = fields[tag.rawValue], field.type == OWLFieldType.string.rawValue else {
      return nil
    }
    return String(bytes: bytes[field.range], encoding: .utf8)
  }

  func data(_ tag: OWLField) -> Data? {
    guard let field = fields[tag.rawValue], field.type == OWLFieldType.bytes.rawValue else {
      return nil
    }
    return Data(bytes[field.range])
  }

  func require<T>(_ value: T?, _ tag: OWLField, in kind: OWLMessageKind) throws(WebLayerError)
    -> T
  {
    guard let value else {
      throw .channelFailed("Message \(kind.rawValue) lacks required field \(tag.rawValue).")
    }
    return value
  }

  private func scalar(_ tag: OWLField, _ type: OWLFieldType) -> ArraySlice<UInt8>? {
    guard let field = fields[tag.rawValue], field.type == type.rawValue, field.range.count == 8
    else { return nil }
    return bytes[field.range]
  }

  private static func readU64(_ slice: ArraySlice<UInt8>) -> UInt64 {
    slice.enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
  }

  private static func readU32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
  }
}

extension FixedWidthInteger {
  fileprivate nonisolated var littleEndianBytes: [UInt8] {
    (0..<(Self.bitWidth / 8)).map { UInt8(truncatingIfNeeded: self >> ($0 * 8)) }
  }
}

nonisolated extension Duration {
  var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
  var milliseconds: Int64 {
    components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
  }
}

nonisolated func randomHex(bytes count: Int) -> String {
  var generator = SystemRandomNumberGenerator()
  return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator).hexByte }.joined()
}
