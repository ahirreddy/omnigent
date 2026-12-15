internal import AppKit
internal import Foundation
internal import Observation
internal import OmnigentBrowser

/// A window hosting `BrowserTabModel`s the way the app's tab strip will: one
/// `BrowserTabController` for the selected tab, plus a plain row of tab chips so screenshots
/// show each tab's favicon, title, profile and audio state. Proof scaffolding, not app UI.
@Observable
final class BrowserTabHarness {
  let environment: BrowserEnvironment
  @ObservationIgnored let window: NSWindow
  @ObservationIgnored let defaults: UserDefaults
  private(set) var tabs: [BrowserTabModel] = []
  var selectedID: UUID?
  @ObservationIgnored private let suiteName =
    "ai.omnigent.weblayer-example.tabs.\(UUID().uuidString)"

  init(
    kind: BrowserEngineKind, provider: any BrowserEngineProvider, directory: URL, title: String,
    extensions: BrowserExtensionStore? = nil
  ) throws {
    guard let defaults = UserDefaults(suiteName: suiteName) else {
      throw ProofFailure("Cannot create a defaults suite for the tab harness.")
    }
    self.defaults = defaults
    let presenter = BrowserPromptPresenter(
      permissionStore: BrowserPermissionStore(defaults: defaults),
      credentialStore: InMemoryBrowserCredentialStore(),
      downloadSettings: BrowserDownloadSettings(defaults: defaults),
      downloadCenter: BrowserDownloadCenter())
    environment = BrowserEnvironment(
      directory: directory, provider: provider,
      preferences: BrowserPreferences(defaults: defaults, defaultEngine: kind),
      presenter: presenter, defaults: defaults, extensions: extensions)
    window = NSWindow(
      contentRect: NSRect(x: 60, y: 60, width: 1100, height: 760),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    environment.onOpenTab = { [weak self] model, _ in self?.add(model) }
    environment.onSwitchToTab = { [weak self] id in self?.selectedID = id }
    environment.onCloseTab = { [weak self] model in self?.close(model) }
    window.contentViewController = BrowserTabHarnessRoot(harness: self)
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
  }

  var selected: BrowserTabModel? { tabs.first { $0.id == selectedID } }

  func requireSelected() throws -> BrowserTabModel {
    guard let selected else { throw ProofFailure("The harness has no selected tab.") }
    return selected
  }

  @discardableResult
  func add(_ model: BrowserTabModel, select: Bool = true) -> BrowserTabModel {
    tabs.append(model)
    if select { selectedID = model.id }
    return model
  }

  @discardableResult
  func close(_ model: BrowserTabModel) -> BrowserTabRestoreState {
    let state = model.close()
    tabs.removeAll { $0.id == model.id }
    if selectedID == model.id { selectedID = tabs.last?.id }
    return state
  }

  func snapshot() -> BrowserSessionSnapshot {
    BrowserSessionSnapshot(tabs: tabs.map { $0.snapshotForRestore() }, selectedTabID: selectedID)
  }

  func tearDown() {
    for tab in tabs { tab.close() }
    tabs = []
    window.close()
    UserDefaults.standard.removePersistentDomain(forName: suiteName)
  }
}

private final class BrowserTabHarnessRoot: NSViewController {
  private weak var harness: BrowserTabHarness?
  private let tabs = NSStackView()
  private var selected: BrowserTabController?
  private var models: [BrowserTabModel] = []

  init(harness: BrowserTabHarness) {
    self.harness = harness
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func loadView() {
    view = NSView(frame: CGRect(x: 0, y: 0, width: 1100, height: 760))
    tabs.spacing = 6
    tabs.distribution = .fillProportionally
    view.addSubview(tabs)
    refresh()
  }

  private func refresh() {
    guard let harness else { return }
    withObservationTracking {
      models = harness.tabs
      for button in tabs.arrangedSubviews { button.removeFromSuperview() }
      for (index, tab) in models.enumerated() {
        let button = NSButton(title: "", target: self, action: #selector(selectTab(_:)))
        let title = NSMutableAttributedString()
        let image =
          tab.favicon?.image ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        if let image { append(image, to: title) }
        title.append(NSAttributedString(string: " \(tab.displayTitle) "))
        if tab.isAudible || tab.isMuted {
          let icon = tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
          if let symbol = NSImage(
            systemSymbolName: icon,
            accessibilityDescription: tab.isMuted ? "Muted" : "Playing audio")
          {
            append(symbol, to: title)
          }
        }
        if tab.isPinned,
          let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned")
        {
          append(pin, to: title)
        }
        append(BrowserProfileAvatar.image(for: tab.profile, size: 14), to: title)
        button.attributedTitle = title
        button.tag = index
        button.bezelStyle = .rounded
        button.bezelColor = tab.id == harness.selectedID ? .controlAccentColor : nil
        button.setAccessibilityLabel(tab.displayTitle)
        tabs.addArrangedSubview(button)
      }
      if selected?.model !== harness.selected {
        selected?.view.removeFromSuperview()
        selected?.removeFromParent()
        selected = harness.selected.map {
          BrowserTabController(model: $0, environment: harness.environment)
        }
        if let selected {
          addChild(selected)
          view.addSubview(selected.view)
        }
      }
      view.needsLayout = true
    } onChange: { [weak self] in
      Task { @MainActor in self?.refresh() }
    }
  }

  private func append(_ image: NSImage, to title: NSMutableAttributedString) {
    let icon = NSTextAttachment()
    icon.image = image
    icon.bounds = CGRect(x: 0, y: -2, width: 14, height: 14)
    title.append(NSAttributedString(attachment: icon))
  }

  @objc private func selectTab(_ button: NSButton) {
    guard models.indices.contains(button.tag) else { return }
    harness?.selectedID = models[button.tag].id
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    let bounds = view.bounds
    tabs.frame = CGRect(
      x: 6, y: bounds.height - 34,
      width: max(0, min(bounds.width - 12, CGFloat(models.count) * 206)), height: 28)
    selected?.view.frame = CGRect(
      x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 40))
  }
}
