#if os(macOS)
  import AppKit

  extension NSView {
    /// Prevent an enclosing system split view from placing detail content beneath the sidebar.
    func detailBesideSidebar() -> Self {
      if !subviews.contains(where: { $0 is DetailColumnProbe }) {
        addSubview(DetailColumnProbe(frame: .zero))
      }
      return self
    }
  }

  private final class DetailColumnProbe: NSView {
    private var configurationPending = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      scheduleConfiguration()
    }

    func scheduleConfiguration() {
      guard !configurationPending, unsafe window != nil else { return }
      configurationPending = true
      // Adjust the safe area outside the current layout pass.
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.configurationPending = false
          guard unsafe self.window != nil, let item = DetailBesideSidebarItem.item(holding: self),
            item.automaticallyAdjustsSafeAreaInsets
          else { return }
          item.automaticallyAdjustsSafeAreaInsets = false
        }
      }
    }
  }
  /// The split view item a view is in.
  enum DetailBesideSidebarItem {
    /// The item of the nearest enclosing split view controller whose view holds `view`.
    static func item(holding view: NSView) -> NSSplitViewItem? {
      // AppKit declares `superview` unowned(unsafe); the chain is only walked here, not kept.
      var ancestor = unsafe view.superview
      while let current = ancestor {
        if let split = current as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController
        {
          return controller.splitViewItems.first { view.isDescendant(of: $0.viewController.view) }
        }
        ancestor = unsafe current.superview
      }
      return nil
    }
  }
#endif
