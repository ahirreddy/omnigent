import Observation
public import OmnigentPlatform

/// Writes a window's style to its owner's storage.
@MainActor @Observable
final class TranscriptWindowStyleStore {
  /// The storage binding, refreshed by the host on each update.
  @ObservationIgnored var storage: NativeValue<String>?
  private var localStyle = ""

  var style: String { storage?.value ?? localStyle }

  func setStyle(_ rawValue: String) {
    if let storage { storage.value = rawValue } else { localStyle = rawValue }
  }
}

extension NativeViewContext {
  /// This window's transcript controls, for in-window menus (the session title menu).
  public var transcriptWindow: TranscriptWindowControls? {
    get { self[TranscriptWindowOption.self] }
    set { self[TranscriptWindowOption.self] = newValue }
  }

  private enum TranscriptWindowOption: NativeContextKey {
    static let defaultValue: TranscriptWindowControls? = nil
  }
  /// Persisted by the owning window as part of restoration.
  public var windowTranscriptStyle: NativeValue<String>? {
    get { self[WindowTranscriptStyleOption.self] }
    set { self[WindowTranscriptStyleOption.self] = newValue }
  }

  private enum WindowTranscriptStyleOption: NativeContextKey {
    static let defaultValue: NativeValue<String>? = nil
  }
}

extension NativeViewContext {
  /// Publishes the style and controls for one window without changing the device default.
  public mutating func transcriptAppearance(from preferences: TranscriptPreferences) {
    let store = transcriptWindow?.window ?? TranscriptWindowStyleStore()
    store.storage = windowTranscriptStyle
    let style = TranscriptStyle(rawValue: store.style)
    let next = preferences.appearance(style: style, hasHinge: hasDeviceHinge)
    transcriptAppearance = next
    let controls = TranscriptWindowControls(
      style: next.style, preferences: preferences, window: store, hasHinge: hasDeviceHinge)
    if controls != transcriptWindow { transcriptWindow = controls }
  }
}
