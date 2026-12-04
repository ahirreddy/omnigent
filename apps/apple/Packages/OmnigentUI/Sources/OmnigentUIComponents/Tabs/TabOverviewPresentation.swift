public import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

extension View {
  /// Presents the tab overview while `isPresented`: on iPhone and iPad the shown tab zooms out
  /// into Safari's grid of cards (``TabGridOverview``); on the Mac, the list sheet.
  /// - Parameters:
  ///   - isPresented: Whether the overview shows.
  ///   - state: The shown session's tabs.
  ///   - actions: What the tabs do.
  /// - Returns: The view, presenting the overview.
  public func tabOverview(
    isPresented: Binding<Bool>, state: TabsState, actions: TabActions
  ) -> some View {
    modifier(TabOverviewPresentation(isPresented: isPresented, state: state, actions: actions))
  }
}

/// Opens a window's tab overview from any tab-count button in it. The window presents the
/// overview above its tabs, so closing the tab whose button opened it keeps the overview open.
@MainActor
public final class TabOverviewPresenter {
  /// Shows the overview; the window sets it.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension EnvironmentValues {
  /// The window's tab overview; `nil` lets ``TabSwitcherButton`` present its own.
  @Entry public var tabOverviewPresenter: TabOverviewPresenter?
}

struct TabOverviewPresentation: ViewModifier {
  @Binding var isPresented: Bool
  let state: TabsState
  let actions: TabActions

  #if os(iOS)
    @State private var showsGrid = false
    @State private var window = WindowReference()
    @State private var fallback = TabPreviewCapture()
    @Environment(\.tabPreviewCapture) private var previews

    func body(content: Content) -> some View {
      content
        .background { WindowReader(reference: window) }
        .onChange(of: isPresented, initial: true) { _, shows in present(shows) }
        .fullScreenCover(isPresented: Binding(get: { showsGrid }, set: { if !$0 { close() } })) {
          TabGridOverview(state: state, actions: actions, dismiss: close)
            .environment(\.tabPreviewCapture, previews ?? fallback)
            // The theme's control tint, set here: a full-screen cover does not inherit it.
            .tint(ThemeColor.controlTint)
        }
    }

    /// The grid covers the window at once, over a picture of the shown tab taken just before,
    /// so the zoom starts from what was on screen.
    private func present(_ shows: Bool) {
      guard shows != showsGrid else { return }
      if shows, let tab = state.selected {
        if let previews {
          previews.capture(tab.id)
        } else {
          fallback.captureOverview(tab, in: window.window)
        }
      }
      withoutAnimation { showsGrid = shows }
    }

    private func close() {
      withoutAnimation {
        showsGrid = false
        isPresented = false
      }
    }

    private func withoutAnimation(_ change: () -> Void) {
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction, change)
    }

  #else
    func body(content: Content) -> some View {
      content.background {
        if isPresented {
          let overview = MacTabOverviewCollection(state: state, actions: actions) {
            isPresented = false
          }
          MacAttachedPanel { _ in
            MacTabOverviewPanel(overview)
          } update: { panel, environment in
            overview.show(panel.overview, coordinator: panel.coordinator, environment: environment)
          } dismissed: {
            isPresented = false
          }
          .frame(width: 0, height: 0)
        }
      }
    }
  #endif
}

#if os(iOS)
  /// The window a view is in, read without touching any observed state.
  @MainActor
  final class WindowReference {
    weak var window: UIWindow?
  }

  /// Keeps ``WindowReference`` pointing at the window its view moves into.
  private struct WindowReader: UIViewRepresentable {
    let reference: WindowReference

    func makeUIView(context: Context) -> ReaderView { ReaderView(reference: reference) }

    func updateUIView(_ view: ReaderView, context: Context) {}

    final class ReaderView: UIView {
      private let reference: WindowReference

      init(reference: WindowReference) {
        self.reference = reference
        super.init(frame: .zero)
        isUserInteractionEnabled = false
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        reference.window = window
      }
    }
  }
#endif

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
