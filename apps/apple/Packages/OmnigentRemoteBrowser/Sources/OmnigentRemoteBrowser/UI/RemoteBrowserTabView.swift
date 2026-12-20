import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The toolbar and the remote video surface. One controller belongs to one store.
public final class RemoteBrowserTabController: NativeViewController {
  /// The connection shown by this tab.
  public let store: RemoteBrowserStore
  private let page: RemoteBrowserPage
  /// An attached tab may be retained in a hidden split or background tab.
  public var isTabVisible: Bool {
    get { page.isTabVisible }
    set { page.isTabVisible = newValue }
  }

  /// Creates a tab with optional reopen, session list, and tab overview controls.
  public init(
    store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil
  ) {
    self.store = store
    page = RemoteBrowserPage(
      store: store, reopen: reopen, showSessions: showSessions, tabsButton: tabsButton)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  /// Installs the native page without wrapping its video surface.
  public override func loadView() {
    view = page
    #if os(iOS)
      page.chrome.presenter = self
    #endif
  }

  #if os(iOS)
    /// The phone's address bar replaces the app navigation bar.
    public var hidesNavigationBar: Bool { traitCollection.horizontalSizeClass == .compact }
  #endif
}

final class RemoteBrowserPage: RemotePlatformView {
  let store: RemoteBrowserStore
  let surface: RemoteBrowserView
  let status: RemoteBrowserStatusOverlay
  private var visible = false
  var isTabVisible = true { didSet { updateVisibility() } }
  #if os(macOS)
    private let toolbar: RemoteBrowserToolbar
    private let controls: RemoteBrowserControlStrip
    private let progress = NSProgressIndicator()
    private let separator = NSBox()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let observation = NativeObservation()
    override var isFlipped: Bool { true }

    private struct State: Equatable {
      let progress: Double?
      let notice: String?
      let hasControls: Bool
    }
  #else
    let chrome: RemoteBrowserTouchLayout
  #endif

  init(
    store: RemoteBrowserStore, reopen: (@MainActor (String) -> Void)? = nil,
    showSessions: (@MainActor () -> Void)? = nil, tabsButton: RemotePlatformView? = nil
  ) {
    self.store = store
    surface = RemoteBrowserView(store: store)
    status = RemoteBrowserStatusOverlay(store: store, reopen: reopen)
    #if os(macOS)
      toolbar = RemoteBrowserToolbar(store: store)
      controls = RemoteBrowserControlStrip(store: store)
    #else
      chrome = RemoteBrowserTouchLayout(
        store: store, showSessions: showSessions, tabsButton: tabsButton)
    #endif
    super.init(frame: .zero)
    addSubview(surface)
    addSubview(status)
    #if os(macOS)
      installChrome()
    #else
      accessibilityIdentifier = "remote-browser.tab"
      chrome.install(in: self)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private func updateVisibility() {
    #if os(macOS)
      let next = unsafe window != nil && isTabVisible
    #else
      let next = window != nil && isTabVisible
    #endif
    guard visible != next else { return }
    visible = next
    store.setVisible(next)
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateVisibility()
    }

    private func installChrome() {
      setAccessibilityIdentifier("remote-browser.tab")
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      separator.boxType = .separator
      progress.style = .bar
      progress.isIndeterminate = false
      progress.maxValue = 1
      progress.setAccessibilityIdentifier("remote-browser.progress")
      notice.setAccessibilityIdentifier("remote-browser.notice")
      notice.font = .preferredFont(forTextStyle: .callout)
      notice.alignment = .center
      notice.isBezeled = true
      notice.bezelStyle = .roundedBezel
      notice.drawsBackground = true
      for child in [toolbar, progress, separator, controls, notice] as [NSView] {
        addSubview(child)
      }
      observation.bind { [store] in
        let navigation = store.navigation
        let fraction = navigation.progress.isFinite ? navigation.progress : 0
        let state = RemoteControlStatus(
          connection: store.snapshot.connection, control: store.snapshot.control)
        return State(
          progress: navigation.loading ? min(1, max(0.05, fraction)) : nil,
          notice: store.notice, hasControls: !store.isChrome && state.kind != .unavailable)
      } update: { [weak self] state in
        guard let self else { return }
        progress.isHidden = state.progress == nil
        progress.doubleValue = state.progress ?? 0
        controls.isHidden = !state.hasControls
        notice.isHidden = state.notice == nil
        notice.stringValue = state.notice ?? ""
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      toolbar.frame = CGRect(x: 0, y: 0, width: width, height: 40)
      progress.frame = CGRect(x: 0, y: 40, width: width, height: 2)
      separator.frame = CGRect(x: 0, y: 42, width: width, height: 1)
      controls.frame = CGRect(x: 0, y: 43, width: width, height: controls.isHidden ? 0 : 32)
      let top = controls.frame.maxY
      let page = CGRect(x: 0, y: top, width: width, height: max(0, bounds.height - top))
      if surface.frame != page { surface.frame = page }
      status.frame = page
      guard !notice.isHidden else { return }
      let available = max(1, width - 24)
      let size =
        notice.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: available, height: page.height))
        ?? .zero
      let messageWidth = min(available, ceil(size.width) + 24)
      let height = min(ceil(size.height) + 12, page.height)
      notice.frame = CGRect(
        x: (width - messageWidth) / 2, y: max(top, bounds.height - height - 12),
        width: messageWidth, height: height)
    }
  #else
    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateVisibility()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      chrome.layout(in: self)
    }
  #endif
}
