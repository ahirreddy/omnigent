#if os(macOS)
  import AppKit
  import SwiftUI

  /// Hosts the cached Ghostty surface and its native controls in a session or shell tab.
  struct MacAttachedTerminal: NSViewRepresentable {
    let controller: TerminalSurfaceController

    func makeNSView(context: Context) -> MacTerminalPage { MacTerminalPage(frame: .zero) }

    func updateNSView(_ page: MacTerminalPage, context: Context) {
      page.show(controller, environment: context.environment)
    }

    static func dismantleNSView(_ page: MacTerminalPage, coordinator: Void) {
      page.unmount()
    }
  }

  final class MacTerminalPage: NSView {
    private weak var controller: TerminalSurfaceController?
    private let links = TerminalLinkHandler()
    private var readOnly: MacTerminalNotice?
    private var finder: TerminalFindBar?
    private var consent: MacTerminalNotice?
    private var error: MacTerminalNotice?
    private var status: MacTerminalStatusView?
    private var scheme: TerminalColorScheme?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: TerminalSurfaceController, environment: EnvironmentValues) {
      if controller !== next {
        unmount()
        controller = next
        if !bounds.isEmpty { next.view.frame = bounds }
        addSubview(next.view, positioned: .below, relativeTo: nil)
        needsLayout = true
      } else if unsafe next.view.superview == nil {
        addSubview(next.view, positioned: .below, relativeTo: nil)
        needsLayout = true
      }
      guard unsafe next.view.superview === self else { return }
      links.bind(to: next, opener: environment.openTerminalURL)
      let title = next.title ?? String(localized: "Terminal")
      if accessibilityLabel() != title { setAccessibilityLabel(title) }
      let appearance = next.runtime.appearance.colorScheme
      if scheme != appearance {
        scheme = appearance
        layer?.backgroundColor = NSColor(white: appearance == .dark ? 0.04 : 1, alpha: 1).cgColor
      }
      let direction: NSUserInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      let enabled = environment.isEnabled
      readOnly = notice(
        next.state == .attached(readOnly: true) ? .readOnly : nil,
        replacing: readOnly, controller: next, enabled: enabled)
      if next.search != nil {
        let bar = finder ?? TerminalFindBar(frame: .zero)
        bar.apply(next, direction: direction, enabled: enabled)
        if finder == nil {
          finder = bar
          insertNotice(bar)
        }
      } else if let finder {
        finder.removeFromSuperview()
        self.finder = nil
        needsLayout = true
      }
      let request = next.pendingClipboard.map(MacTerminalNotice.Kind.clipboard)
      consent = notice(request, replacing: consent, controller: next, enabled: enabled)
      error = notice(
        next.lastError.map(MacTerminalNotice.Kind.error), replacing: error,
        controller: next, enabled: enabled)
      showStatus(next, enabled: enabled)
    }

    private func notice(
      _ kind: MacTerminalNotice.Kind?, replacing current: MacTerminalNotice?,
      controller: TerminalSurfaceController, enabled: Bool
    ) -> MacTerminalNotice? {
      if current?.kind == kind {
        current?.enableButtons(enabled)
        return current
      }
      current?.removeFromSuperview()
      needsLayout = true
      guard let kind else { return nil }
      let view = MacTerminalNotice(kind: kind, controller: controller)
      view.enableButtons(enabled)
      insertNotice(view)
      return view
    }

    private func insertNotice(_ view: NSView) {
      addSubview(view, positioned: status == nil ? .above : .below, relativeTo: status)
      needsLayout = true
    }

    private func showStatus(_ controller: TerminalSurfaceController, enabled: Bool) {
      switch controller.state {
      case .idle, .attached:
        status?.show(.idle, wasAttached: false, retry: {})
        status?.removeFromSuperview()
        status = nil
      default:
        let view = status ?? MacTerminalStatusView(frame: bounds)
        if status == nil {
          status = view
          addSubview(view)
        }
        view.isRetryEnabled = enabled
        view.show(controller.state, wasAttached: controller.wasAttached) { [weak self] in
          guard let self, let controller = self.controller,
            unsafe controller.view.superview === self
          else { return }
          if case .reconnecting = controller.state {
            controller.connection?.foreground()
          } else {
            controller.connection?.start()
          }
        }
      }
    }

    func unmount() {
      links.unbind(from: controller)
      if let surface = controller?.view, unsafe surface.superview === self {
        surface.removeFromSuperview()
      }
      controller = nil
      status?.show(.idle, wasAttached: false, retry: {})
      for view in [readOnly, finder, consent, error, status] as [NSView?] {
        view?.removeFromSuperview()
      }
      readOnly = nil
      finder = nil
      consent = nil
      error = nil
      status = nil
    }

    override func layout() {
      super.layout()
      guard let surface = controller?.view, unsafe surface.superview === self else { return }
      if !bounds.isEmpty, surface.frame != bounds { surface.frame = bounds }
      if let status, status.frame != bounds { status.frame = bounds }
      let inset = min(8, bounds.width / 2)
      let width = max(0, bounds.width - 2 * inset)
      var top: CGFloat = 8
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      for case let view? in [readOnly, finder, consent, error] as [NSView?] {
        let size: CGSize
        let left: CGFloat
        if let notice = view as? MacTerminalNotice {
          size = notice.size(for: width)
          left = notice === readOnly && !rtl ? bounds.width - inset - size.width : inset
          notice.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        } else {
          size = CGSize(width: min(420, width), height: view.fittingSize.height)
          left = (bounds.width - size.width) / 2
        }
        let frame = CGRect(origin: CGPoint(x: left, y: top), size: size)
        if view.frame != frame { view.frame = frame }
        top = frame.maxY + 8
      }
    }
  }
#endif
