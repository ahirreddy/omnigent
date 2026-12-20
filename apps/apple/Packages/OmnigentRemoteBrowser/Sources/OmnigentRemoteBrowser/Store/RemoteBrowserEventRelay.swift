import OmnigentCoreFFI

/// One listener callback, carried to the main actor in order.
nonisolated enum RemoteBrowserEvent: Sendable {
  case state(RemoteBrowserSnapshot)
  case video(VideoFrame)
  case still(StillImage)
  case closed(RemoteTabClosedReason?)
  case notice(RemoteBrowserNotice)
  case clipboard(RemoteEditOp, String)
}

/// The listener the core calls on its threads; it only enqueues.
nonisolated final class RemoteBrowserEventRelay: RemoteBrowserListener {
  private let continuation: AsyncStream<RemoteBrowserEvent>.Continuation
  private let frames: AsyncStream<PendingChromeFrame>.Continuation?

  init(
    continuation: AsyncStream<RemoteBrowserEvent>.Continuation,
    frames: AsyncStream<PendingChromeFrame>.Continuation?
  ) {
    self.continuation = continuation
    self.frames = frames
  }

  deinit {
    continuation.finish()
    frames?.finish()
  }

  func onChromeFrame(frame: ChromeBrowserFrame) { frames?.yield((.now, frame)) }
  func onState(snapshot: RemoteBrowserSnapshot) { continuation.yield(.state(snapshot)) }
  func onVideo(frame: VideoFrame) { continuation.yield(.video(frame)) }
  func onStill(still: StillImage) { continuation.yield(.still(still)) }
  func onClosed(reason: RemoteTabClosedReason?) { continuation.yield(.closed(reason)) }
  func onNotice(notice: RemoteBrowserNotice) { continuation.yield(.notice(notice)) }
  func onClipboard(op operation: RemoteEditOp, text: String) {
    continuation.yield(.clipboard(operation, text))
  }
}
