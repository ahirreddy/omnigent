internal import AppKit
internal import Foundation
internal import Observation
internal import OmnigentBrowser
internal import OmnigentWebLayer

/// Sample host for the Omnigent Web Layer.
///
/// Arguments:
/// - `--url <url>`: first page (default https://example.com).
/// - `--render-mode remoteLayer|ioSurface`: rendering path (default remoteLayer).
/// - `--proof <name>[,<name>...]`: runs proof scenarios, logs results and quits. See `Proofs`.
/// - `--output <dir>`: where proofs write screenshots (default /private/tmp/claude-502).
/// - `--engine chromium|system`: the engine for the browser-UI proofs (default chromium).
/// - `--browser-dir <dir>`, `--server-port <port>`: state directory and server port for the
///   browsing proofs; the restore proof passes them to the relaunched app.
/// - `--soak-minutes <n>`, `--soak-plan <steps>`, `--soak-gap-ms <n>`: the soak proof's length,
///   its steps, and how late a frame may be. See `Proofs.soak`.
@main
final class WebLayerExampleApp: NSObject, NSApplicationDelegate {
  private var window: NSWindow?
  private lazy var model = ExampleModel()

  static func main() {
    let app = NSApplication.shared
    let delegate = WebLayerExampleApp()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let application = NSMenu()
    application.addItem(
      withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = application
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    let probe = NSMenu(title: "Probe")
    let item = probe.addItem(
      withTitle: "Unhandled Key Probe", action: #selector(probeKey), keyEquivalent: "u")
    item.keyEquivalentModifierMask = [.command, .shift]
    item.target = self
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = probe
    NSApp.mainMenu = menu
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 1000, height: 720),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    self.window = window
    window.title = "Omnigent Web Layer Example"
    window.isReleasedWhenClosed = false
    window.contentMinSize = CGSize(width: 1000, height: 720)
    window.contentView = ExampleRoot(model: model)
    window.center()
    window.makeKeyAndOrderFront(nil)
    model.uiDidAppear()
    Task { await model.runProofsIfRequested() }
  }

  @objc private func probeKey() { model.unhandledKeyProbeFired() }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@Observable
final class ExampleModel {
  let session: Session
  let profile: Profile
  let webView: WebView
  let options: ExampleOptions
  private(set) var log: [String] = []
  private(set) var unhandledProbeCount = 0
  private var loggedFirstPaint = false

  init() {
    let options = ExampleOptions(arguments: ProcessInfo.processInfo.arguments)
    self.options = options
    var configuration = SessionConfiguration.standard()
    configuration.renderMode = options.renderMode
    if options.proofs.contains("extensions") {
      // The extensions proof loads the bundled test extension and dispatches its commands
      // over the DevTools pipe.
      configuration.extensionDirectories = Proofs.testExtensionFolder.map { [$0] } ?? []
      configuration.agentDevTools = true
    }
    session = Session(configuration: configuration)
    profile = session.profile(identifier: "example", persistence: .persistent)
    webView = profile.makeWebView(initialURL: options.url)
    Clock.log("app model created; starting host (\(options.renderMode.rawValue))")
    session.start()
    Clock.log("session.start() returned; state \(session.state)")
    webView.onEvent = { event in Clock.log("view event: \(event)") }
  }

  func uiDidAppear() {
    guard !loggedFirstPaint else { return }
    loggedFirstPaint = true
    Clock.log("first UI paint; host state \(session.state)")
  }

  func unhandledKeyProbeFired() {
    unhandledProbeCount += 1
    Clock.log("Probe menu item fired via unhandled key (count \(unhandledProbeCount))")
  }

  func runProofsIfRequested() async {
    guard !options.proofs.isEmpty else { return }
    let proofs = Proofs(model: self)
    let failures = await proofs.run(options.proofs)
    Clock.log(failures == 0 ? "PROOFS PASSED" : "PROOFS FAILED: \(failures)")
    if options.keepOpen { return }
    if failures > 0 {
      session.shutdown()
      exit(1)
    }
    NSApp.terminate(nil)
  }
}

struct ExampleOptions {
  var url = URL(string: "https://example.com")
  var renderMode = RenderMode.remoteLayer
  var proofs: [String] = []
  var output = URL(fileURLWithPath: "/private/tmp/claude-502", isDirectory: true)
  var keepOpen = false
  var engine = BrowserEngineKind.chromium
  /// The browsing proofs' state directory (profiles, history, saved tabs).
  var browserDirectory: URL?
  /// A fixed proof-server port, so a relaunch can load the pages it saved.
  var serverPort: UInt16?
  var soakMinutes = 3.0
  var soakPlan: String?
  var soakGapMilliseconds = 1000.0

  init(arguments: [String]) {
    var iterator = arguments.dropFirst().makeIterator()
    while let argument = iterator.next() {
      switch argument {
      case "--url": url = iterator.next().flatMap(URL.init(string:))
      case "--render-mode": renderMode = iterator.next().flatMap(RenderMode.init) ?? .remoteLayer
      case "--proof": proofs = (iterator.next() ?? "").split(separator: ",").map(String.init)
      case "--output": output = URL(fileURLWithPath: iterator.next() ?? ".", isDirectory: true)
      case "--keep-open": keepOpen = true
      case "--engine": engine = iterator.next().flatMap(BrowserEngineKind.init) ?? .chromium
      case "--browser-dir":
        browserDirectory = iterator.next().map { URL(fileURLWithPath: $0, isDirectory: true) }
      case "--server-port": serverPort = iterator.next().flatMap { UInt16($0) }
      default: takeSoakOption(argument) { iterator.next() }
      }
    }
  }

  /// The soak proof's options; anything else is left alone.
  private mutating func takeSoakOption(_ argument: String, value: () -> String?) {
    switch argument {
    case "--soak-minutes": soakMinutes = value().flatMap(Double.init) ?? soakMinutes
    case "--soak-plan": soakPlan = value()
    case "--soak-gap-ms":
      soakGapMilliseconds = value().flatMap(Double.init) ?? soakGapMilliseconds
    default: break
    }
  }
}

/// Timestamps relative to process start, printed to stdout.
enum Clock {
  static let start = ContinuousClock.now

  static var elapsedMilliseconds: Double {
    let elapsed = ContinuousClock.now - start
    return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds)
      / 1e15
  }

  static func log(_ message: String) {
    let stamp = elapsedMilliseconds.formatted(
      .number.precision(.fractionLength(1)).grouping(.never))
    let line = "OWL t=\(stamp)ms \(message)\n"
    FileHandle.standardOutput.write(Data(line.utf8))
  }
}

final class ExampleRoot: NSView {
  let model: ExampleModel
  private let address = NSTextField()
  private let status = NSTextField(labelWithString: "")
  private let page: WebLayerView
  private let back = NSButton()
  private let forward = NSButton()
  private let reload = NSButton()
  private var lastURL: URL?
  override var isFlipped: Bool { true }

  init(model: ExampleModel) {
    self.model = model
    page = WebLayerView(webView: model.webView)
    super.init(frame: .zero)
    configure(back, "chevron.backward", "Back", #selector(goBack))
    configure(forward, "chevron.forward", "Forward", #selector(goForward))
    configure(reload, "arrow.clockwise", "Reload", #selector(refresh))
    address.bezelStyle = .roundedBezel
    address.placeholderString = "Address"
    address.target = self
    address.action = #selector(navigate)
    status.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    status.lineBreakMode = .byTruncatingTail
    for control in [page, address, status] { addSubview(control) }
    observe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func configure(_ button: NSButton, _ symbol: String, _ title: String, _ action: Selector)
  {
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    button.imagePosition = .imageOnly
    button.bezelStyle = .rounded
    button.target = self
    button.action = action
    addSubview(button)
  }

  private func observe() {
    withObservationTracking {
      back.isEnabled = model.webView.canGoBack
      forward.isEnabled = model.webView.canGoForward
      status.stringValue = statusText
      if lastURL != model.webView.url {
        lastURL = model.webView.url
        address.stringValue = lastURL?.absoluteString ?? ""
      }
      needsLayout = true
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
  }

  @objc private func goBack() { model.webView.goBack() }
  @objc private func goForward() { model.webView.goForward() }
  @objc private func refresh() { model.webView.reload() }
  @objc private func navigate() {
    if let url = URL(string: address.stringValue) { model.webView.load(url) }
  }

  override func layout() {
    super.layout()
    for (index, button) in [back, forward, reload].enumerated() {
      button.frame = CGRect(x: 8 + CGFloat(index) * 38, y: 8, width: 32, height: 26)
    }
    let right = min(360, ceil(status.intrinsicContentSize.width))
    status.frame = CGRect(x: bounds.width - right - 8, y: 14, width: right, height: 16)
    address.frame = CGRect(x: 124, y: 9, width: max(0, status.frame.minX - 132), height: 24)
    page.frame = CGRect(x: 0, y: 42, width: bounds.width, height: max(0, bounds.height - 42))
  }

  private var statusText: String {
    switch model.session.state {
    case .idle: "idle"
    case .launching: "launching"
    case .ready(let info):
      "pid \(info.pid) \(info.renderMode.rawValue) Chromium \(info.chromiumVersion)"
    case .failed(let error), .crashed(let error): error.localizedDescription
    case .stopped: "stopped"
    }
  }
}
