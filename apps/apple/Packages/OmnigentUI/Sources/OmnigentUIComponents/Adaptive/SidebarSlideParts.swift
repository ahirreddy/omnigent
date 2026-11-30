#if os(macOS)
  import AppKit
  import QuartzCore

  extension SidebarSlide {
    /// The nearest split view controller whose split view holds `view`.
    static func controller(holding view: NSView) -> NSSplitViewController? {
      // AppKit declares `superview` unowned(unsafe); the chain is only walked here.
      var ancestor = unsafe view.superview
      while let current = ancestor {
        if let split = current as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController
        {
          return controller
        }
        ancestor = unsafe current.superview
      }
      return nil
    }

    /// The view holding the titlebar's controls and toolbar: the traffic lights' ancestor as
    /// wide as the window.
    static func titlebar(in window: NSWindow) -> NSView? {
      // AppKit declares `superview` unowned(unsafe); the chain is only walked here.
      var view = unsafe window.standardWindowButton(.closeButton)?.superview
      while let current = view, current.frame.width < window.frame.width - 1 {
        view = unsafe current.superview
      }
      return view
    }

  }
#endif
