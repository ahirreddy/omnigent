#if os(macOS)
  import AppKit
  import SwiftUI

  /// While the sidebar is collapsed, shows it over the content when the pointer rests on the
  /// window's leading edge (``SidebarPeek``). The peek floats: the content keeps its width.
  struct SidebarPeekOverlay<Panel: View>: ViewModifier {
    let isCollapsed: Bool
    let panel: () -> Panel

    @State private var isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(isCollapsed: Bool, startsShown: Bool = false, @ViewBuilder panel: @escaping () -> Panel) {
      self.isCollapsed = isCollapsed
      self.panel = panel
      _isShown = State(initialValue: startsShown)
    }

    /// The panel's width, the sidebar column's ideal one.
    static var panelWidth: CGFloat { AppShellMetrics.sidebarIdealWidth }

    func body(content: Content) -> some View {
      content
        .overlay(alignment: .leading) {
          ZStack(alignment: .leading) {
            if isCollapsed, isShown {
              panel()
                .environment(\.isSidebarPeek, true)
                .frame(width: Self.panelWidth)
                .frame(maxHeight: .infinity)
                .glassSurface(
                  in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
                )
                .padding(Theme.Spacing.small)
                .transition(.move(edge: .leading).combined(with: .opacity))
                .accessibilityIdentifier("sidebar-peek")
            }
          }
          // Only the panel animates; the content under it stays still.
          .animation(reduceMotion ? nil : Theme.Motion.disclosure, value: isShown)
        }
        .overlay {
          if isCollapsed {
            LeadingEdgePointerTracker(
              isShown: $isShown, panelWidth: Self.panelWidth + Theme.Spacing.small * 2
            ).ignoresSafeArea()
          }
        }
        .onChange(of: isCollapsed) { isShown = false }
    }
  }

  /// The sidebar's peek over the shell, reading whether the sidebar is hidden in a modifier of
  /// its own, so a toggle renders the peek and not the shell.
  struct SidebarPeekBesideShell<Panel: View>: ViewModifier {
    let space: TitlebarStripSpace
    let startsShown: Bool
    @ViewBuilder let panel: () -> Panel

    func body(content: Content) -> some View {
      content.modifier(
        SidebarPeekOverlay(
          isCollapsed: space.isSidebarHidden, startsShown: startsShown, panel: panel))
    }
  }

  /// Owns pointer tracking and both dwell timers. Only a visibility change reaches the shell.
  private struct LeadingEdgePointerTracker: NSViewRepresentable {
    @Binding var isShown: Bool
    let panelWidth: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection

    func makeNSView(context: Context) -> TrackingView {
      let view = TrackingView()
      view.peek = SidebarPeek(isShown: isShown)
      updateNSView(view, context: context)
      return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
      view.visibility = $isShown
      view.panelWidth = panelWidth
      view.isRightToLeft = layoutDirection == .rightToLeft
    }

    final class TrackingView: NSView {
      var visibility: Binding<Bool>?
      var panelWidth: CGFloat = 0
      var peek = SidebarPeek()
      var isRightToLeft = false
      private var area: NSTrackingArea?
      private var delay: Task<Void, Never>?

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let area = NSTrackingArea(
          rect: .zero,
          options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self)
        addTrackingArea(area)
        self.area = area
      }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        delay?.cancel()
        delay = nil
        peek = SidebarPeek(isShown: peek.isShown)
      }

      override func mouseEntered(with event: NSEvent) { report(event) }
      override func mouseMoved(with event: NSEvent) { report(event) }
      override func mouseExited(with event: NSEvent) { move(to: nil) }

      private func report(_ event: NSEvent) {
        let pointX = convert(event.locationInWindow, from: nil).x
        move(to: isRightToLeft ? bounds.width - pointX : pointX)
      }

      private func move(to offset: CGFloat?) {
        let previous = peek.pendingTimer
        peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: isBlocked)
        guard previous != peek.pendingTimer else { return }
        delay?.cancel()
        delay = nil
        guard let timer = peek.pendingTimer else { return }
        delay = Task { [weak self] in
          do {
            try await Task.sleep(for: Theme.Timing.pause(timer.delay))
          } catch {
            return  // Superseded by another move or detached from the window.
          }
          guard !Task.isCancelled, let self, peek.pendingTimer == timer else { return }
          delay = nil
          if isBlocked {
            peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: true)
          } else {
            peek.timerFired(timer.token)
            visibility?.wrappedValue = peek.isShown
          }
        }
      }

      /// A button is down (a tab, divider or selection drag) or a sheet or modal is up.
      private var isBlocked: Bool {
        // AppKit declares `window` unowned(unsafe); it is only read here, never retained.
        let hasSheet = unsafe window?.attachedSheet != nil
        return NSEvent.pressedMouseButtons != 0 || hasSheet || NSApp.modalWindow != nil
      }
    }
  }
#endif
