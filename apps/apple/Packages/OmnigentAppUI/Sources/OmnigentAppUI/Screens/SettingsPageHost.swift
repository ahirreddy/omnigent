#if os(macOS)
  public import AppKit
  public import OmnigentPlatform
  import OmnigentUIComponents

  /// Covers a workspace with its Settings page, retaining its tabs, scroll offsets and drafts.
  public final class SettingsPageHost: NativeLayoutView {
    private let navigator: SettingsNavigator
    private let screen = SettingsScreenPresenter()
    private let appearancePresenter = AppearanceSettingsPresenter()
    private let takeover = SettingsWindowTakeover()
    private let presentation = NativeObservation()
    private let navigation = NativeObservation()
    private var content: NSView?
    private var displayedPage: NSView?
    private var context = NativeViewContext()
    private let makePage: @MainActor (NativeViewContext) -> NSView
    private let updatePage: @MainActor (NSView, NativeViewContext) -> Void

    /// Builds the page only when Settings opens. The host keeps the workspace mounted underneath.
    public init(
      navigator: SettingsNavigator,
      page: @escaping @MainActor (NativeViewContext) -> NSView,
      update: @escaping @MainActor (NSView, NativeViewContext) -> Void = { _, _ in }
    ) {
      self.navigator = navigator
      makePage = page
      updatePage = update
      super.init(frame: .zero)
      screen.open = { navigator.open() }
      appearancePresenter.open = { navigator.open(.tab(SettingsNavigator.appearanceTab)) }
    }

    /// Supplies the window's gear, Appearance command and direct Settings links.
    public func configure(_ context: inout NativeViewContext) {
      context.openSettingsAt = .settingsPage(navigator)
      context.openSettingsPage = OpenSettingsScreenAction(presenter: screen)
      context.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: appearancePresenter)
    }

    /// Mounts a workspace or refreshes its current Settings page after appearance changes.
    public func show(_ view: NSView, in context: NativeViewContext = .init()) {
      self.context = context
      guard content !== view else {
        if let displayedPage { updatePage(displayedPage, context) }
        return
      }
      content?.removeFromSuperview()
      content = view
      view.isHidden = displayedPage != nil
      addSubview(view, positioned: .below, relativeTo: displayedPage)
      presentation.bind { [navigator] in
        navigator.isPresented
      } update: { [weak self] in
        self?.present($0)
      }
    }

    /// A shortcut or deep link changing the underlying page leaves Settings.
    public func leaveOnNavigation<Place: Equatable>(_ read: @escaping @MainActor () -> Place) {
      var previous = read()
      navigation.bind(read) { [navigator] current in
        if current != previous { navigator.close() }
        previous = current
      }
    }

    private func present(_ shown: Bool) {
      guard shown != (displayedPage != nil) else { return }
      if shown {
        addSubview(takeover)
        content?.isHidden = true
        let page = makePage(context)
        displayedPage = page
        addSubview(page)
      } else {
        content?.isHidden = false
        displayedPage?.removeFromSuperview()
        displayedPage = nil
        takeover.removeFromSuperview()
      }
      setAccessibilityChildren([shown ? displayedPage : content].compactMap { $0 })
      needsLayout = true
    }

    public override func arrange(in rect: CGRect) {
      content?.place(in: rect)
      displayedPage?.place(in: rect)
    }
  }

  /// Gives Settings the title bar and keyboard while its page covers the workspace.
  final class SettingsWindowTakeover: NSView {
    static let title = "Settings"
    private weak var covered: NSWindow?
    private weak var previousResponder: NSResponder?
    /// The title and subtitle (a session's status) the covered content last gave the window.
    private var coveredTitle = ""
    private var coveredSubtitle = ""
    /// The toolbars this hid, and whether each saved its own configuration.
    private var hiddenToolbars: [(toolbar: NSToolbar, autosaves: Bool)] = []
    private var observations: [NSKeyValueObservation] = []

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if covered !== newWindow { handBack() }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // `NSView.window` is `unowned(unsafe)`; it is read while AppKit attaches the view.
      guard let window = unsafe self.window, covered == nil else { return }
      covered = window
      previousResponder = window.firstResponder
      window.makeFirstResponder(nil)
      (coveredTitle, coveredSubtitle) = (window.title, window.subtitle)
      keepTitle(of: window)
      hideToolbar(of: window)
      // The covered content still names the window and swaps its toolbar as it changes.
      observations = [
        window.observe(\.title) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.keepTitle(of: window) }
        },
        window.observe(\.subtitle) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.keepTitle(of: window) }
        },
        window.observe(\.toolbar) { [weak self] window, _ in
          MainActor.assumeIsolated { self?.hideToolbar(of: window) }
        },
      ]
    }

    /// Titles the window Settings, with no subtitle, remembering what the content called it.
    private func keepTitle(of window: NSWindow) {
      if window.title != Self.title {
        coveredTitle = window.title
        window.title = Self.title
      }
      if !window.subtitle.isEmpty {
        coveredSubtitle = window.subtitle
        window.subtitle = ""
      }
    }

    /// Hides the window's toolbar, leaving the title bar. Its hidden state is not saved: a
    /// quit from Settings must not start the next launch without a toolbar.
    private func hideToolbar(of window: NSWindow) {
      guard let toolbar = window.toolbar, toolbar.isVisible else { return }
      hiddenToolbars.append((toolbar, toolbar.autosavesConfiguration))
      toolbar.autosavesConfiguration = false
      toolbar.isVisible = false
    }

    /// Gives the window back: its own title, the toolbars this hid, and the keyboard to the
    /// view that had it, if that view is still in the window.
    func handBack() {
      observations = []
      guard let window = covered else { return }
      covered = nil
      window.title = coveredTitle
      window.subtitle = coveredSubtitle
      for (toolbar, autosaves) in hiddenToolbars {
        toolbar.isVisible = true
        toolbar.autosavesConfiguration = autosaves
      }
      hiddenToolbars = []
      guard let view = previousResponder as? NSView, unsafe view.window === window else { return }
      window.makeFirstResponder(view)
    }
  }
#endif
