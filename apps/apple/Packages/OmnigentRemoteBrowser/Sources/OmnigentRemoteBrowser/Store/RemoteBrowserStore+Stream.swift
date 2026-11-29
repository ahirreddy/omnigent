import OmnigentCoreFFI

enum RemoteStreamChange: Equatable {
  case frameRate(UInt32)
  case quality(StreamQuality)
  case scale(Double)
  case codec(StreamCodec)

  func matches(_ settings: RemoteBrowserSettings?) -> Bool {
    guard let settings else { return false }
    switch self {
    case .frameRate(let fps): return fps == settings.maxFps
    case .quality(let quality): return quality == settings.quality
    case .scale(let scale): return scale == settings.scale
    case .codec(let codec): return codec == settings.codec
    }
  }

  func update(for snapshot: RemoteBrowserSnapshot) -> RemoteBrowserSettingsUpdate? {
    var update = RemoteBrowserSettingsUpdate(
      maxFps: nil, quality: nil, scale: nil, codec: nil, stats: nil)
    switch self {
    case .frameRate(let fps):
      guard (1...60).contains(fps) else { return nil }
      update.maxFps = fps
    case .quality(let quality):
      update.quality = quality
    case .scale(let scale):
      guard (0.25...1).contains(scale), snapshot.settings?.codec != .jpeg else { return nil }
      update.scale = scale
    case .codec(let codec):
      guard snapshot.offeredCodecs.contains(codec) else { return nil }
      update.codec = codec
    }
    return update
  }
}

extension RemoteBrowserSnapshot {
  var offeredCodecs: [StreamCodec] {
    var choices: [StreamCodec] = [.auto]
    if codecs.contains("h264") { choices.append(.h264) }
    if codecs.contains("jpeg") { choices.append(.jpeg) }
    return choices
  }
}

extension RemoteBrowserStore {
  var liveStreamSettings: RemoteBrowserSettings? {
    guard case .attached = snapshot.connection, driver != nil else { return nil }
    return snapshot.settings
  }

  func changeStream(_ change: RemoteStreamChange) {
    guard canSendInput, pendingStreamChange == nil, let settings = liveStreamSettings,
      !change.matches(settings), let update = change.update(for: snapshot), let driver
    else { return }
    pendingStreamChange = change
    driver.updateSettings(update: update)
    streamChangeExpiry = Task { [weak self] in
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return
      }
      self?.clearStreamChange()
      self?.show("The host did not confirm the video setting. Try again.")
    }
  }

  func clearStreamChange() {
    streamChangeExpiry?.cancel()
    streamChangeExpiry = nil
    if pendingStreamChange != nil { pendingStreamChange = nil }
  }

  /// Each open inspector shares the current connection's statistics subscription.
  func inspectStream(_ visible: Bool) {
    let previous = streamInspectors
    streamInspectors = max(0, previous + (visible ? 1 : -1))
    if (previous == 0) != (streamInspectors == 0) { requestStreamStats(streamInspectors > 0) }
  }

  func requestStreamStats(_ enabled: Bool) {
    driver?.updateSettings(
      update: RemoteBrowserSettingsUpdate(
        maxFps: nil, quality: nil, scale: nil, codec: nil, stats: enabled))
  }
}
