import OmnigentCoreFFI
import Testing

@testable import OmnigentRemoteBrowser

@MainActor
@Suite("Remote tab video settings", .serialized)
struct RemoteStreamSettingsTests {
  private func snapshot() -> RemoteBrowserSnapshot {
    var snapshot = HostedStore.snapshot()
    snapshot.settings = RemoteBrowserSettings(maxFps: 15, quality: .medium, scale: 1, codec: .auto)
    snapshot.codecs = ["h264", "jpeg"]
    return snapshot
  }

  @Test("Each control sends just its own field; the host confirms each new selection")
  func settings() async throws {
    let hosted = HostedStore()
    defer { hosted.finish() }
    var state = snapshot()
    await hosted.hostSends(state)
    let store = hosted.store
    let driver = hosted.connector.driver
    let changes: [RemoteStreamChange] = [
      .frameRate(60), .quality(.high), .scale(0.5), .codec(.jpeg),
    ]
    for change in changes {
      let before = store.liveStreamSettings
      store.changeStream(change)
      #expect(store.pendingStreamChange == change)
      #expect(store.liveStreamSettings == before)
      switch change {
      case .frameRate: state.settings?.maxFps = 60
      case .quality: state.settings?.quality = .high
      case .scale: state.settings?.scale = 0.5
      case .codec: state.settings?.codec = .jpeg
      }
      await hosted.hostSends(state)
      #expect(store.pendingStreamChange == nil)
      #expect(change.matches(store.liveStreamSettings))
    }
    #expect(driver.settings.map(\.maxFps) == [60, nil, nil, nil])
    #expect(driver.settings.map(\.quality) == [nil, .high, nil, nil])
    #expect(driver.settings.map(\.scale) == [nil, nil, 0.5, nil])
    #expect(driver.settings.map(\.codec) == [nil, nil, nil, .jpeg])
    store.changeStream(.scale(1))
    #expect(driver.settings.count == 4)
  }

  @Test("Observers may inspect delivery, while dropped control and reconnect discard edits")
  func permissions() async throws {
    let hosted = HostedStore()
    defer { hosted.finish() }
    let store = hosted.store
    let driver = hosted.connector.driver
    var state = snapshot()
    await hosted.hostSends(state)
    store.changeStream(.quality(.high))
    state.control?.holder = .other
    await hosted.hostSends(state)
    #expect(store.pendingStreamChange == nil)
    for connection: RemoteBrowserConnection in [.attached(mode: .control), .attached(mode: .view)] {
      state.connection = connection
      await hosted.hostSends(state)
      store.changeStream(.quality(.high))
    }
    store.inspectStream(true)
    store.inspectStream(true)
    store.inspectStream(false)
    #expect(driver.settings.count == 2)
    #expect(driver.settings.last?.stats == true)
    store.inspectStream(false)
    #expect(driver.settings.last?.stats == false)
    state.connection = .connecting
    await hosted.hostSends(state)
    #expect(store.liveStreamSettings == nil)
    state = snapshot()
    state.codecs = ["jpeg", "future"]
    state.settings?.maxFps = 55
    await hosted.hostSends(state)
    #expect(store.liveStreamSettings?.maxFps == 55)
    #expect(store.snapshot.offeredCodecs == [.auto, .jpeg])
    for change: RemoteStreamChange in [.codec(.h264), .frameRate(61), .scale(.nan)] {
      store.changeStream(change)
    }
    #expect(driver.settings.count == 3)
    store.changeStream(.codec(.jpeg))
    hosted.connector.listener?.onNotice(
      notice: RemoteBrowserNotice(message: "Codec unavailable", userFacing: true))
    await letTasksRun()
    #expect(store.notice == "Codec unavailable")
    #expect(store.pendingStreamChange == nil)
    #expect(store.liveStreamSettings?.codec == .auto)
  }
}
