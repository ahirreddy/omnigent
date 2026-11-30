#if os(macOS)
  import AppKit

  /// Measures the room up to the controls after the tab strip's flexible space.
  @MainActor
  final class TitlebarControlMeasurement: NSObject {
    private weak var anchor: TitlebarStripAnchorView?
    private var controls: [NSView] = []
    private var pending = false

    init(anchor: TitlebarStripAnchorView, window: NSWindow) {
      self.anchor = anchor
      super.init()
      if let toolbar = window.toolbar {
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
          NotificationCenter.default.addObserver(
            self, selector: #selector(layoutChanged(_:)), name: name, object: toolbar)
        }
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(layoutChanged(_:)), name: NSWindow.didEndLiveResizeNotification,
        object: window)
      schedule()
    }

    @objc private func layoutChanged(_ notification: Notification) {
      schedule()
    }

    /// Item frames change inside AppKit layout. Coalesce those notifications after its commit.
    func schedule() {
      guard anchor != nil, !pending else { return }
      pending = true
      MainRunLoop.performAfterDisplay { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.pending = false
          self.measure()
        }
      }
    }

    private func measure() {
      guard let anchor, let space = anchor.space, let window = unsafe anchor.window,
        !window.inLiveResize, let items = window.toolbar?.items,
        let stripIndex = items.firstIndex(where: { $0.view.map(anchor.isDescendant(of:)) == true }),
        let strip = items[stripIndex].view,
        let spacer = items[(stripIndex + 1)...].firstIndex(where: {
          $0.itemIdentifier == .flexibleSpace
        })
      else { return }
      let trailing = items[(spacer + 1)...]
      observe(trailing.compactMap(\.view))
      guard let reserved = reservation(beside: trailing, strip: strip, space: space) else {
        if space.measuredRoom != nil { space.measuredRoom = nil }
        return
      }
      if space.measuredRoom?.reserved != reserved
        || space.measuredRoom?.sidebarHidden != anchor.isSidebarHidden
      {
        space.measuredRoom = (reserved, anchor.isSidebarHidden)
      }
    }

    /// The clear space before New Tab includes the toolbar's native group padding.
    private func reservation(
      beside trailing: ArraySlice<NSToolbarItem>, strip: NSView, space: TitlebarStripSpace
    ) -> CGFloat? {
      guard let first = trailing.first, let control = first.view, first.isVisible,
        trailing.count > 1 || space.trailingItems == 0, trailing.allSatisfy({ $0.view != nil }),
        space.detailWidth > 0, unsafe control.window === strip.window
      else { return nil }
      let stripFrame = strip.convert(strip.bounds, to: nil)
      let firstFrame = control.convert(control.bounds, to: nil)
      let distance =
        strip.userInterfaceLayoutDirection == .rightToLeft
        ? stripFrame.maxX - firstFrame.maxX : firstFrame.minX - stripFrame.minX
      guard distance > 0 else { return nil }

      // Overflowed and compressed controls still have fitting sizes, including the viewer stack.
      var needed: CGFloat = 0
      for item in trailing {
        guard let view = item.view else { continue }
        let ideal = view.fittingSize.width
        needed +=
          item.isVisible
          ? max(0, ideal - view.frame.width) : ideal + Theme.Spacing.small
      }
      return (space.detailWidth - distance + needed + Theme.Spacing.extraLarge).rounded(.up)
    }

    private func observe(_ views: [NSView]) {
      guard controls != views else { return }
      let center = NotificationCenter.default
      for view in controls {
        center.removeObserver(self, name: NSView.frameDidChangeNotification, object: view)
      }
      controls = views
      for view in views {
        center.addObserver(
          self, selector: #selector(layoutChanged(_:)), name: NSView.frameDidChangeNotification,
          object: view)
      }
    }
  }
#endif
