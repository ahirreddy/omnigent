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
    @State private var fallback = TabPreviewCapture()

    func body(content: Content) -> some View {
      content.background {
        if isPresented {
          MobileTabOverviewPresentation(
            overview: TabGridOverview(state: state, actions: actions) { isPresented = false },
            fallback: fallback
          )
          .frame(width: 0, height: 0)
        }
      }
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
