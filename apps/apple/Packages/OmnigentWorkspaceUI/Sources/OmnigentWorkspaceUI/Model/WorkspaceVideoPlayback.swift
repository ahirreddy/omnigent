import AVFoundation
import Foundation
import Observation
import UniformTypeIdentifiers
import os

@Observable final class WorkspaceVideoPlayback {
  enum Phase: Equatable { case idle, loading, ready, failed }
  private(set) var phase = Phase.idle
  private(set) var player: AVPlayer?
  private(set) var time = 0.0
  private(set) var duration: Double?
  @ObservationIgnored private var loader: WorkspaceVideoLoader?
  @ObservationIgnored private var status: NSKeyValueObservation?
  @ObservationIgnored private var clock: Any?
  @ObservationIgnored private var pendingSeek: Double?
  private static func cmTime(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
  func play(_ read: @escaping WorkspaceVideoLoader.Read) {
    startIfIdle {
      let (loader, asset) = (WorkspaceVideoLoader(read: read), AVURLAsset(url: WorkspaceVideoLoader.assetURL()))
      asset.resourceLoader.setDelegate(loader, queue: loader.queue)
      self.loader = loader
      return AVPlayerItem(asset: asset)
    }
  }
  func play(url: URL) { startIfIdle { AVPlayerItem(url: url) } }
  private func startIfIdle(_ makeItem: () -> AVPlayerItem) {
    guard phase == .idle else { return }
    phase = .loading
    let item = makeItem()
    let (player, identity) = (AVPlayer(playerItem: item), ObjectIdentifier(item))
    status = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
      let (ready, failed, length) = (item.status == .readyToPlay, item.status == .failed, item.duration.seconds)
      Task { @MainActor [weak self] in
        guard let self, let current = player.currentItem, ObjectIdentifier(current) == identity else { return }
        statusChanged(ready: ready, failed: failed, length: length)
      }
    }
    clock = player.addPeriodicTimeObserver(forInterval: Self.cmTime(0.25), queue: .main) { [weak self] time in
      let seconds = time.seconds
      MainActor.assumeIsolated { self?.time = seconds }
    }
    self.player = player
  }
  func seek(to seconds: Double, read: @escaping WorkspaceVideoLoader.Read) {
    time = seconds
    guard phase == .ready, let player else {
      pendingSeek = seconds
      play(read)
      return
    }
    player.seek(to: Self.cmTime(seconds))
  }
  func stop() {
    player?.pause()
    if let clock { player?.removeTimeObserver(clock) }
    status?.invalidate()
    loader?.cancelAll()
    (clock, status, loader, player, pendingSeek, duration, phase, time) = (nil, nil, nil, nil, nil, nil, .idle, 0)
  }
  private func statusChanged(ready: Bool, failed: Bool, length: Double) {
    if failed {
      guard phase != .idle else { return }
      phase = .failed
      player?.pause()
      return
    }
    guard phase == .loading, ready, let player else { return }
    phase = .ready
    if length.isFinite { duration = length }
    if let pendingSeek {
      player.seek(to: Self.cmTime(duration.map { min(pendingSeek, $0) } ?? pendingSeek))
      self.pendingSeek = nil
    }
    player.play()
  }
}
nonisolated final class WorkspaceVideoLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
  typealias Read = @MainActor @Sendable (UInt64, UInt64) async throws(WorkspaceFailure) -> WorkspaceVideoChunk
  enum Failure: Error, Equatable { case unsupportedType, unknownLength, misplacedBytes }
  struct Plan {
    let start: UInt64
    let end: UInt64?
    func length(from offset: UInt64) -> UInt64 { end.map { offset >= $0 ? 0 : min(WorkspaceVideoLoader.chunkLength, $0 - offset) } ?? WorkspaceVideoLoader.chunkLength }
  }
  static let scheme = "omnigent-workspace-video"
  static let chunkLength: UInt64 = 2 * 1024 * 1024
  let queue = DispatchQueue(label: "omnigent.workspace.video-loader")
  private let read: Read
  private let requests = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Task<Void, Never>]())
  init(read: @escaping Read) { self.read = read }
  static func assetURL() -> URL { URL(string: "\(scheme)://video/\(UUID().uuidString)") ?? URL(filePath: "/") }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
    let (request, key, read) = (LoadingRequest(loadingRequest), ObjectIdentifier(loadingRequest), read)
    requests.withLock {
      $0[key] = Task { [self] in
        await Self.serve(request, read: read)
        self.requests.withLock { _ = $0.removeValue(forKey: key) }
      }
    }
    return true
  }
  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
    requests.withLock { $0.removeValue(forKey: ObjectIdentifier(loadingRequest)) }?.cancel()
  }
  func cancelAll() {
    let tasks = requests.withLock {
      defer { $0.removeAll() }
      return Array($0.values)
    }
    for task in tasks { task.cancel() }
  }
  private static func serve(_ wrapped: LoadingRequest, read: Read) async {
    let request = wrapped.request
    do {
      let plan = Plan(request)
      var (offset, described) = (plan.start, request.contentInformationRequest == nil)
      while true {
        try Task.checkCancellation()
        let length = plan.length(from: offset)
        if length == 0 { break }
        let chunk = try await read(offset, length)
        if !described, let information = request.contentInformationRequest {
          try describe(information, from: chunk)
          described = true
        }
        guard let dataRequest = request.dataRequest else { break }
        let bytes = try slice(chunk, from: offset, length: length)
        if bytes.isEmpty { break }
        dataRequest.respond(with: bytes)
        offset += UInt64(bytes.count)
        if chunk.totalLength.map({ offset >= $0 }) == true || UInt64(bytes.count) < length { break }
      }
      request.finishLoading()
    } catch is CancellationError {} catch { request.finishLoading(with: error) }
  }
  static func describe(_ information: AVAssetResourceLoadingContentInformationRequest, from chunk: WorkspaceVideoChunk) throws(Failure) {
    let facts = try facts(of: chunk)
    (information.contentType, information.contentLength, information.isByteRangeAccessSupported) = (facts.type, facts.length, true)
  }
  static func facts(of chunk: WorkspaceVideoChunk) throws(Failure) -> (type: String, length: Int64) {
    guard let type = chunk.videoType, let uniform = UTType(mimeType: type) else { throw .unsupportedType }
    guard let total = chunk.totalLength, let length = Int64(exactly: total) else { throw .unknownLength }
    return (uniform.identifier, length)
  }
  static func slice(_ chunk: WorkspaceVideoChunk, from offset: UInt64, length: UInt64) throws(Failure) -> Data {
    guard chunk.offset <= offset, let skip = Int(exactly: offset - chunk.offset), skip <= chunk.data.count else { throw .misplacedBytes }
    let start = chunk.data.startIndex + skip
    return chunk.data.subdata(in: start..<(start + min(chunk.data.count - skip, Int(clamping: length))))
  }
}
nonisolated extension WorkspaceVideoLoader.Plan {
  init(_ request: AVAssetResourceLoadingRequest) {
    guard let data = request.dataRequest else {
      self.init(start: 0, end: 1)
      return
    }
    let start = UInt64(clamping: data.requestedOffset)
    self.init(start: start, end: data.requestsAllDataToEndOfResource ? nil : start + UInt64(clamping: data.requestedLength))
  }
}
nonisolated private final class LoadingRequest: @unchecked Sendable {
  let request: AVAssetResourceLoadingRequest
  init(_ request: AVAssetResourceLoadingRequest) { self.request = request }
}
