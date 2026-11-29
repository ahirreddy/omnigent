internal import AppKit
internal import Foundation
internal import OmnigentBrowser
internal import OmnigentWebLayer

/// The extensions proof: the bundled generic MV3 extension (`TestExtension`) loaded at host
/// start-up, its content script altering a page in every frame, its service worker answering,
/// its popup opening in the toolbar's popover, and a keyboard command dispatched to it.
extension Proofs {
  /// The bundled test extension's folder.
  static var testExtensionFolder: URL? {
    Bundle.main.url(forResource: "TestExtension", withExtension: nil)?.resolvingSymlinksInPath()
  }

  static let extensionPages: [String: String] = [
    "extension-page": """
    <title>extension page</title><body style='padding-top:50px'><h1>Extension proof</h1>
    <iframe id=same src='/page/extension-frame'></iframe><iframe id=cross></iframe>
    <script>
    document.getElementById('cross').src =
      'http://localhost:' + location.port + '/page/extension-frame';
    </script></body>
    """,
    "extension-frame": "<title>frame</title><body>frame</body>",
  ]

  func extensions() async throws {
    let server = try ProofServer(pages: Self.extensionPages)
    try await server.start()
    defer { server.stop() }
    try await model.session.waitUntilReady()
    let (store, candidate) = try installTestExtension()
    let harness = try BrowserTabHarness(
      kind: .chromium, provider: provider,
      directory: FileManager.default.temporaryDirectory.appending(
        path: "extensions-tabs-\(UUID().uuidString)", directoryHint: .isDirectory),
      title: "Extensions", extensions: store)
    defer { harness.tearDown() }
    let page = harness.add(
      harness.environment.makeTab(url: try url("\(server.base)/page/extension-page")))
    try await waitModel(page, title: "extension page")
    try await checkContentScriptAndWorker(try liveTab(page))
    try await shootBrowser(harness.window, "extensions-page")
    try await checkPopupAndCommand(page, id: candidate.id, harness: harness)
    try await checkEphemeralProfile("\(server.base)/page/extension-page")
  }

  /// Installs the bundled extension through the store, as Settings › Extensions does, after
  /// checking the review warns about every site.
  private func installTestExtension() throws -> (
    BrowserExtensionStore, BrowserExtensionCandidate
  ) {
    guard let folder = Self.testExtensionFolder else {
      throw ProofFailure("The app bundle has no TestExtension folder.")
    }
    let store = BrowserExtensionStore(
      directory: FileManager.default.temporaryDirectory.appending(
        path: "extensions-\(UUID().uuidString)", directoryHint: .isDirectory))
    let candidate = try store.inspect(folder: folder, source: .unpacked)
    Clock.log("candidate \(candidate.id): \(candidate.warnings.joined(separator: "; "))")
    guard candidate.warnings.first == "Read and change all your data on all websites" else {
      throw ProofFailure("The review does not warn about every site: \(candidate.warnings)")
    }
    try store.install(candidate)
    return (store, candidate)
  }

  /// The content script ran in the page and both frames, and the worker answered it.
  private func checkContentScriptAndWorker(_ tab: any BrowserTab) async throws {
    let worker = try await poll("the worker's answer", timeout: 15) {
      try await self.text(tab, script: "document.documentElement.dataset.testExtensionWorker")
    }
    let marker = try await text(tab, script: "document.documentElement.dataset.testExtension")
    let frames = try await text(
      tab, script: "document.documentElement.dataset.testExtensionFrames")
    let banner = try await text(
      tab, script: "document.getElementById('test-extension-banner')?.textContent")
    Clock.log("content script: \(marker); frames: \(frames); banner: \(banner)")
    Clock.log("worker: \(worker)")
    guard marker == "injected:top", frames.contains("http://localhost:"),
      frames.contains("http://127.0.0.1:"), banner == "Omnigent test extension ran here",
      worker.contains("\"installed\":true"),
      worker.contains("\"tabsSendMessage\":\"pong from top\""),
      worker.contains("\"executeScript\":\"extension page\"")
    else {
      throw ProofFailure("The content script or the worker did not do its part.")
    }
    let header = try await text(
      tab,
      script: "(() => { const x = new XMLHttpRequest(); x.open('GET', '/echo-headers', false); "
        + "x.send(); return x.responseText; })()")
    Clock.log("declarativeNetRequest: \(header)")
    guard header == "x-test-extension: on" else {
      throw ProofFailure("The extension's request rule did not apply: \(header)")
    }
  }

  /// The toolbar's commands are there, `_execute_action` opens the popup's popover, the probe
  /// command reaches the worker, and the options page reads both back from storage.
  private func checkPopupAndCommand(_ page: BrowserTabModel, id: String, harness: BrowserTabHarness)
    async throws
  {
    guard let item = page.toolbarExtensions.first(where: { $0.id == id }) else {
      throw ProofFailure("The toolbar has no button for the extension.")
    }
    let commands = page.extensionCommands.map {
      "\($0.command.name) \($0.command.shortcut?.display ?? "-")"
    }
    Clock.log("commands: \(commands)")
    guard commands.contains("_execute_action ⌃⇧U"), commands.contains("probe ⌃⇧Y"),
      let probe = page.extensionCommands.first(where: { $0.command.name == "probe" })
    else {
      throw ProofFailure("The extension's commands are missing: \(commands)")
    }
    page.requestExtensionPopup(item.id)
    try await waitUntil("the popup's popover", timeout: 10) {
      NSApp.windows.contains {
        $0.isVisible && String(describing: Swift.type(of: $0)).contains("Popover")
      }
    }
    try await settle(2)
    try await shootBrowser(harness.window, "extensions-popup", area: true)
    page.runExtensionCommand(probe.command, of: probe.item)

    page.openExtensionOptions(item)
    let options = try harness.requireSelected()
    guard options !== page else { throw ProofFailure("Options did not open in a new tab.") }
    try await waitModel(options, title: "Omnigent Test Options")
    let tab = try liveTab(options)
    var lastState = ""
    defer { Clock.log("storage: \(lastState); tab error: \(String(describing: page.lastError))") }
    _ = try await poll("the popup and the command in storage", timeout: 15) {
      lastState = try await self.text(tab, script: "document.getElementById('state').textContent")
      return lastState.contains("\"popupOpened\":true")
        && lastState.contains("\"command\":\"probe\"")
        ? lastState : nil
    }
  }

  /// Agents' private tabs get no extensions.
  private func checkEphemeralProfile(_ address: String) async throws {
    let agent = model.session.makeEphemeralProfile(label: "extensions-agent")
    defer { agent.close() }
    let view = agent.makeWebView(initialURL: try url(address))
    view.rendersOffscreen = true
    try await waitForLoad(view, title: "extension page")
    try await settle(1)
    let marker = try await view.evaluateJavaScript(
      "document.documentElement.dataset.testExtension ?? 'none'")
    Clock.log("ephemeral profile: \(marker)")
    guard marker == .string("none") else {
      throw ProofFailure("The extension ran in an ephemeral profile.")
    }
  }

  /// The string `script` evaluates to in `tab`; empty for anything else.
  func text(_ tab: any BrowserTab, script: String) async throws -> String {
    switch try await eval(tab, script) {
    case .string(let value): value
    default: ""
    }
  }

  /// Retries `evaluate` until it returns a non-empty value or `timeout` passes.
  func poll(
    _ what: String, timeout: Double, _ evaluate: () async throws -> String?
  ) async throws -> String {
    let deadline = ContinuousClock.now + .milliseconds(Int(timeout * 1000))
    while ContinuousClock.now < deadline {
      if let value = try await evaluate(), !value.isEmpty { return value }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw ProofFailure("Timed out: \(what)")
  }
}
