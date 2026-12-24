import AVFoundation
import Foundation
import Observation
import UniformTypeIdentifiers
import os

/// One video's playback, as the web's `VideoPlayer` runs it: nothing is read until Play, the
/// player then streams the file (``WorkspaceVideoLoader``) and starts once it can, and closing
/// releases it.
@Observable
final class WorkspaceVideoPlayback {
  /// Where playback stands.
  enum Phase: Equatable {
    /// Not asked to play.
    case idle
    /// Reading the file until it can play.
    case loading
    /// Playing or paused.
    case ready
    /// It could not play.
    case failed
  }

  /// Where playback stands.
  private(set) var phase = Phase.idle
  /// The player once asked to play.
  private(set) var player: AVPlayer?
  /// The playhead, in seconds.
  private(set) var time = 0.0
  /// The length, once known.
  private(set) var duration: Double?

  @ObservationIgnored private var loader: WorkspaceVideoLoader?
  @ObservationIgnored private var status: NSKeyValueObservation?
  @ObservationIgnored private var clock: Any?
  @ObservationIgnored private var pendingSeek: Double?

  /// Starts reading and playing `path`.
  /// - Parameter read: Reads a byte range of the video.
  func play(_ read: @escaping WorkspaceVideoLoader.Read) {
    guard phase == .idle else { return }
    phase = .loading
    let loader = WorkspaceVideoLoader(read: read)
    let asset = AVURLAsset(url: WorkspaceVideoLoader.assetURL())
    asset.resourceLoader.setDelegate(loader, queue: loader.queue)
    self.loader = loader
    start(AVPlayerItem(asset: asset))
  }

  /// Direct links use AVFoundation's URL loading, only after an explicit play request.
  func play(url: URL) {
    guard phase == .idle else { return }
    phase = .loading
    start(AVPlayerItem(url: url))
  }

  private func start(_ item: AVPlayerItem) {
    let player = AVPlayer(playerItem: item)
    let identity = ObjectIdentifier(item)
    // AVFoundation reports the status from its own threads.
    status = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
      let ready = item.status == .readyToPlay
      let failed = item.status == .failed
      let length = item.duration.seconds
      Task { @MainActor [weak self] in
        guard let self, let current = self.player?.currentItem,
          ObjectIdentifier(current) == identity
        else { return }
        self.statusChanged(ready: ready, failed: failed, length: length)
      }
    }
    clock = player.addPeriodicTimeObserver(
      forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
    ) { [weak self] time in
      let seconds = time.seconds
      MainActor.assumeIsolated { self?.time = seconds }
    }
    self.player = player
  }

  /// Moves the playhead to `seconds`, starting playback first when it has not started.
  /// - Parameters:
  ///   - seconds: Where to go.
  ///   - read: Reads a byte range of the video, should playback start.
  func seek(to seconds: Double, read: @escaping WorkspaceVideoLoader.Read) {
    time = seconds
    guard phase == .ready, let player else {
      pendingSeek = seconds
      play(read)
      return
    }
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
  }

  /// Releases the player, back to before Play (the web's Retry, and closing the file).
  func stop() {
    player?.pause()
    if let clock { player?.removeTimeObserver(clock) }
    status?.invalidate()
    loader?.cancelAll()
    clock = nil
    status = nil
    loader = nil
    player = nil
    pendingSeek = nil
    phase = .idle
    time = 0
    duration = nil
  }

  private func statusChanged(ready: Bool, failed: Bool, length: Double) {
    if failed {
      // As the web's `onError`: a failure at any point, also mid-playback.
      guard phase != .idle else { return }
      phase = .failed
      player?.pause()
      return
    }
    guard phase == .loading, ready, let player else { return }
    phase = .ready
    if length.isFinite { duration = length }
    if let pendingSeek {
      let target = duration.map { min(pendingSeek, $0) } ?? pendingSeek
      player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
      self.pendingSeek = nil
    }
    player.play()
  }
}

// MARK: - Ranged Resource Loader

/// Streams a workspace video to AVFoundation through ranged reads, as the web's player streams
/// the file's download URL: each byte range AVFoundation asks for is read in chunks through the
/// data source, so a long recording plays and seeks without downloading all of it.
nonisolated final class WorkspaceVideoLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {
  /// Reads `length` bytes from `offset`.
  typealias Read =
    @MainActor @Sendable (UInt64, UInt64) async throws(WorkspaceFailure) -> WorkspaceVideoChunk

  /// The scheme of the asset URL, so AVFoundation asks this loader for every byte.
  static let scheme = "omnigent-workspace-video"
  /// The most one read asks for.
  static let chunkLength: UInt64 = 2 * 1024 * 1024

  /// Where AVFoundation calls the loader.
  let queue = DispatchQueue(label: "omnigent.workspace.video-loader")
  private let read: Read
  private let requests = OSAllocatedUnfairLock(
    initialState: [ObjectIdentifier: Task<Void, Never>]())

  /// Why a video could not be streamed.
  enum Failure: Error, Equatable {
    /// The server's type is not one the player accepts.
    case unsupportedType
    /// The server did not say how long the file is.
    case unknownLength
    /// The server answered with other bytes than those asked for.
    case misplacedBytes
  }

  /// A loader.
  /// - Parameter read: Reads a byte range of the video.
  init(read: @escaping Read) {
    self.read = read
  }

  /// A URL only this loader can answer.
  static func assetURL() -> URL {
    URL(string: "\(scheme)://video/\(UUID().uuidString)") ?? URL(filePath: "/")
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
  ) -> Bool {
    let request = LoadingRequest(loadingRequest)
    let key = ObjectIdentifier(loadingRequest)
    let read = read
    requests.withLock { requests in
      requests[key] = Task { [self] in
        await Self.serve(request, read: read)
        self.requests.withLock { _ = $0.removeValue(forKey: key) }
      }
    }
    return true
  }

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest
  ) {
    let task = requests.withLock { $0.removeValue(forKey: ObjectIdentifier(loadingRequest)) }
    task?.cancel()
  }

  /// Stops every read in flight.
  func cancelAll() {
    let tasks = requests.withLock { requests in
      defer { requests.removeAll() }
      return Array(requests.values)
    }
    for task in tasks { task.cancel() }
  }

  /// Answers one request: the content facts when asked, then its bytes, chunk by chunk.
  private static func serve(_ wrapped: LoadingRequest, read: Read) async {
    let request = wrapped.request
    do {
      let plan = Plan(request)
      var offset = plan.start
      var described = request.contentInformationRequest == nil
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
        if let total = chunk.totalLength, offset >= total { break }
        if UInt64(bytes.count) < length { break }
      }
      request.finishLoading()
    } catch is CancellationError {
      // AVFoundation cancelled the request and expects no answer.
    } catch {
      request.finishLoading(with: error)
    }
  }

  /// Fills in the type and length AVFoundation needs to play and seek.
  static func describe(
    _ information: AVAssetResourceLoadingContentInformationRequest, from chunk: WorkspaceVideoChunk
  ) throws(Failure) {
    let facts = try facts(of: chunk)
    information.contentType = facts.type
    information.contentLength = facts.length
    information.isByteRangeAccessSupported = true
  }

  /// The uniform type and length of the video `chunk` is part of.
  static func facts(of chunk: WorkspaceVideoChunk) throws(Failure) -> (type: String, length: Int64)
  {
    guard let type = chunk.videoType, let uniform = UTType(mimeType: type) else {
      throw .unsupportedType
    }
    guard let total = chunk.totalLength, let length = Int64(exactly: total) else {
      throw .unknownLength
    }
    return (uniform.identifier, length)
  }

  /// The bytes of `chunk` from `offset`, at most `length`; a server that ignored the range sent
  /// the whole file, so its start is skipped.
  static func slice(_ chunk: WorkspaceVideoChunk, from offset: UInt64, length: UInt64)
    throws(Failure) -> Data
  {
    guard chunk.offset <= offset, let skip = Int(exactly: offset - chunk.offset),
      skip <= chunk.data.count
    else { throw .misplacedBytes }
    let start = chunk.data.startIndex + skip
    let take = min(chunk.data.count - skip, Int(clamping: length))
    return chunk.data.subdata(in: start..<(start + take))
  }

  /// Which bytes a request wants: from `start`, to `end` or to the file's end.
  struct Plan {
    let start: UInt64
    let end: UInt64?

    init(start: UInt64, end: UInt64?) {
      self.start = start
      self.end = end
    }

    init(_ request: AVAssetResourceLoadingRequest) {
      guard let data = request.dataRequest else {
        // Only the content facts: the first byte is enough to learn them.
        self.init(start: 0, end: 1)
        return
      }
      let start = UInt64(clamping: data.requestedOffset)
      let end =
        data.requestsAllDataToEndOfResource
        ? nil : start + UInt64(clamping: data.requestedLength)
      self.init(start: start, end: end)
    }

    /// How much the next read asks for at `offset`.
    func length(from offset: UInt64) -> UInt64 {
      guard let end else { return WorkspaceVideoLoader.chunkLength }
      return offset >= end ? 0 : min(WorkspaceVideoLoader.chunkLength, end - offset)
    }
  }
}

/// A loading request handed to the task that answers it; AVFoundation's requests may be
/// answered from any thread.
nonisolated private final class LoadingRequest: @unchecked Sendable {
  let request: AVAssetResourceLoadingRequest

  init(_ request: AVAssetResourceLoadingRequest) {
    self.request = request
  }
}
