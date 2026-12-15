import OmnigentCoreFFI

extension RemoteBrowserTabController {
  /// A local fixture with recorded video. Navigating to a URL containing "small" plays 640×400.
  public static func fixture(
    id: String = "btab_fixture", url: String = "https://example.com/"
  ) -> RemoteBrowserTabController {
    FixtureRemoteBrowser.shared.addTab(id: id, url: url)
    let store = RemoteBrowserStore(sessionID: "fixture", tabID: id)
    store.attach(using: FixtureRemoteBrowser.shared, mode: .control, hostID: nil)
    return RemoteBrowserTabController(store: store)
  }
}
