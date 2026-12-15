public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Opens a window's tab overview from any tab-count button in it. The window presents the
/// overview above its tabs, so closing the tab whose button opened it keeps the overview open.
@MainActor
public final class TabOverviewPresenter {
  /// Shows the overview; the window sets it.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension NativeViewContext {
  /// The window's tab overview; `nil` lets ``TabSwitcherButton`` present its own.
  public var tabOverviewPresenter: TabOverviewPresenter? {
    get { self[TabOverviewPresenterOption.self] }
    set { self[TabOverviewPresenterOption.self] = newValue }
  }

  private enum TabOverviewPresenterOption: NativeContextKey {
    static let defaultValue: TabOverviewPresenter? = nil
  }
}

/// A window-owned anchor keeps the overview open when the tab that opened it closes.
public struct TabOverviewPresentation {
  let isPresented: NativeValue<Bool>
  let state: TabsState
  let actions: TabActions

  /// Binds presentation to the window’s state and current tab commands.
  public init(isPresented: NativeValue<Bool>, state: TabsState, actions: TabActions) {
    self.isPresented = isPresented
    self.state = state
    self.actions = actions
  }

  /// Creates a zero-size anchor for the presentation window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let anchor = TabOverviewAnchor()
    anchor.show(self, in: context)
    return anchor
  }

  /// Refreshes an open overview and follows the presentation binding.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TabOverviewAnchor)?.show(self, in: context)
  }
}

final class TabOverviewAnchor: NativeSlot {
  private let observation = NativeObservation()
  private let local = NativeValue<Bool>.local(false)
  private var presenter: TabOverviewPresenter?
  #if os(iOS)
    private let fallback = TabPreviewCapture()
  #endif

  func show(state: TabsState, actions: TabActions, in context: NativeViewContext) {
    presenter = context.tabOverviewPresenter
    show(.init(isPresented: local, state: state, actions: actions), in: context)
  }

  func open() {
    if let open = presenter?.open { open() } else { local.value = true }
  }

  func show(_ model: TabOverviewPresentation, in context: NativeViewContext) {
    observation.bind {
      model.isPresented.value
    } update: { [weak self] presented in
      guard let self else { return }
      guard presented else {
        content = nil
        return
      }
      let dismiss: @MainActor () -> Void = { model.isPresented.value = false }
      #if os(iOS)
        let overview = TabGridOverview(state: model.state, actions: model.actions, dismiss: dismiss)
        mount(MobileTabOverviewPresentation(overview: overview, fallback: fallback), in: context)
      #else
        let overview = MacTabOverviewCollection(
          state: model.state, actions: model.actions, dismiss: dismiss)
        let panel = MacAttachedPanel(
          make: { _ in MacTabOverviewPanel(overview) },
          update: { panel, environment in
            overview.show(panel.overview, coordinator: panel.coordinator, environment: environment)
          }, dismissed: dismiss)
        mount(panel, in: context)
      #endif
    }
  }
}

#if os(macOS)
  /// The window's Show All Tabs sheet, backed directly by its searchable AppKit collection.
  final class MacTabOverviewPanel: NSPanel {
    let coordinator: MacTabOverviewCollection.Coordinator
    let overview: MacOverviewSheetContent

    init(_ source: MacTabOverviewCollection) {
      coordinator = source.makeCoordinator()
      overview = source.makeContent(coordinator: coordinator)
      let size = NSSize(width: 470, height: 420)
      super.init(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow],
        backing: .buffered, defer: false)
      isReleasedWhenClosed = false
      isRestorable = false
      contentView = overview
      // The first collection snapshot needs the viewport width to lay out its cards.
      overview.layoutSubtreeIfNeeded()
      defaultButtonCell = overview.done.cell as? NSButtonCell
      initialFirstResponder = overview.search
    }

    override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
  }
#endif
