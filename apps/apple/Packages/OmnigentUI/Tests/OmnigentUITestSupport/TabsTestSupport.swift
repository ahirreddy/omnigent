#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents

  extension RenderSupport {
    /// The view's pixels, for telling two states apart.
    static func picture(_ view: NSView, width: CGFloat, height: CGFloat) throws -> Data {
      let rendered = try render(
        view, width: width, height: height, scheme: .light, layout: .regular)
      return try #require(rendered.image.tiffRepresentation)
    }
  }

  extension NSView {
    func hoveredByPointer(_ inside: Bool, at point: CGPoint? = nil) throws {
      let area = try #require(trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === self)
      let window = try #require(unsafe self.window)
      let center = point ?? CGPoint(x: bounds.midX, y: bounds.midY)
      if point != nil { #expect(area.rect.contains(center)) }
      let event = try #require(
        unsafe NSEvent.enterExitEvent(
          with: inside ? .mouseEntered : .mouseExited, location: convert(center, to: nil),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, trackingNumber: 0, userData: nil))
      if inside { mouseEntered(with: event) } else { mouseExited(with: event) }
    }
  }

  extension OffscreenWindow {
    func hoverTab(_ id: String) throws {
      let button = try #require(
        drawnViews.compactMap { $0 as? MacTabStripButton }.first { $0.tabID == id })
      try button.hoveredByPointer(true)
      settle()
    }

    func tabButton(_ identifier: String) throws -> NSButton {
      try #require(
        drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier && !$0.isHiddenOrHasHiddenAncestor
        })
    }

    /// Visible portions of strip controls in screen order.
    var tabControlFrames: [CGRect] {
      let native = drawnViews.compactMap { view -> CGRect? in
        guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor else {
          return nil
        }
        let id = button.accessibilityIdentifier()
        let isStripAction =
          ["tab-new", "tab-overview", "tab-toggle-split", "arrange-panes"].contains(id)
        guard isStripAction || id.hasPrefix("tab-close-") || id.hasPrefix("tab-view-mode-") else {
          return nil
        }
        let visible = button.bounds.intersection(button.visibleRect)
        guard !visible.isEmpty else { return nil }
        return button.convert(visible, to: host)
      }
      return native.sorted { $0.midX < $1.midX }
    }

    func clickTabControl(at index: Int) throws {
      let frames = tabControlFrames
      guard frames.indices.contains(index) else {
        throw OffscreenWindowError.notFound("tab control \(index) of \(frames.count)")
      }
      try click(CGPoint(x: frames[index].midX, y: frames[index].midY))
    }

    /// The middle of the tab at this distance along an unpinned strip with equal tabs.
    func tabCenter(index: Int, width: CGFloat, leading: CGFloat = 4) -> CGPoint {
      CGPoint(x: leading + width * (CGFloat(index) + 0.5), y: host.bounds.midY)
    }
  }
#endif
