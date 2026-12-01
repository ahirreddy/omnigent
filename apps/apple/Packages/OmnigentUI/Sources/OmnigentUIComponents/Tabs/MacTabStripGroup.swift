#if os(macOS)
  import AppKit
  import SwiftUI

  /// A pane's pinned or scrolling group. Tabs keep their buttons through model updates.
  struct MacTabStripGroup: NSViewRepresentable {
    let tabs: [TabItemState]
    let activeID: String?
    let isFocused: Bool
    let isSplit: Bool
    let isInTitlebar: Bool
    let numberedPanes: [TabItemState]
    let actions: TabActions
    let drag: TabDrag?
    let origin: CGPoint
    let dragChanged:
      (TabDrag.Pointer, TabItemState, [TabItemState], (TabItemState) -> CGFloat) -> Void
    let dragEnded: (CGPoint, TabItemState) -> Void
    var pinned = true

    static func width(count: Int) -> CGFloat {
      CGFloat(count) * TabMetrics.pinnedWidth + CGFloat(max(0, count - 1)) * TabMetrics.spacing
    }

    static func frame(leading: CGFloat, width: CGFloat, size: CGSize, rtl: Bool, drag: TabDrag?)
      -> NSRect
    {
      let offset = leading + (drag?.offset ?? 0)
      let start = rtl ? size.width - width - offset : offset
      let top =
        (size.height - TabMetrics.height) / 2 + (drag?.isTearing == true ? drag?.lift ?? 0 : 0)
      return NSRect(x: start, y: top, width: width, height: TabMetrics.height)
    }

    func makeNSView(context: Context) -> MacTabScrollViewport {
      MacTabScrollViewport(pinned: pinned)
    }

    func updateNSView(_ view: MacTabScrollViewport, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MacTabStripGroupView: NSView {
    private(set) var buttons: [MacTabStripButton] = []
    weak var viewport: MacTabScrollViewport?
    private var widths = (selected: TabMetrics.pinnedWidth, other: TabMetrics.pinnedWidth)
    private var titlebarMenu: TitlebarMenuClickView?
    private var strip: MacTabStripGroup?
    private var environment = EnvironmentValues()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      setAccessibilityElement(true)
      setAccessibilityRole(.group)

    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ strip: MacTabStripGroup, environment: EnvironmentValues) {
      self.strip = strip
      self.environment = environment
      setAccessibilityLabel(strip.pinned ? "Pinned tabs" : "Tabs")
      if buttons.map(\.tabID) != strip.tabs.map(\.id) {
        var previous = Dictionary(uniqueKeysWithValues: buttons.map { ($0.tabID, $0) })
        buttons = strip.tabs.map { tab in
          if let retained = previous.removeValue(forKey: tab.id) { return retained }
          let button = MacTabStripButton(id: tab.id, strip: self)
          addSubview(button)
          return button
        }
        for removed in previous.values { removed.removeFromSuperview() }
        setAccessibilityChildren(buttons)
      }
      for (button, tab) in zip(buttons, strip.tabs) {
        button.show(tab, strip: strip, environment: environment)
      }
      if strip.isInTitlebar && titlebarMenu == nil {
        let monitor = TitlebarMenuClickView()
        monitor.menuAtPoint = { [weak self] point in
          guard let button = self?.buttons.first(where: { $0.frame.contains(point) }) else {
            return nil
          }
          return { [weak button] in button?.currentMenu() ?? NSMenu() }
        }
        addSubview(monitor)
        titlebarMenu = monitor
      } else if !strip.isInTitlebar, let titlebarMenu {
        titlebarMenu.stop()
        titlebarMenu.removeFromSuperview()
        self.titlebarMenu = nil
      }
      needsLayout = true
    }

    func measure(viewportWidth: CGFloat) -> CGFloat {
      guard let strip else { return viewportWidth }
      let hasActive = strip.tabs.contains { $0.id == strip.activeID }
      widths =
        strip.pinned
        ? (TabMetrics.pinnedWidth, TabMetrics.pinnedWidth)
        : TabStrip.widths(
          available: viewportWidth, count: buttons.count, includesSelected: hasActive)
      let total =
        widths.other * CGFloat(buttons.count) + (hasActive ? widths.selected - widths.other : 0)
        + CGFloat(max(0, buttons.count - 1)) * TabMetrics.spacing
      return max(viewportWidth, total)
    }

    func positionButtons() {
      guard let strip else { return }
      titlebarMenu?.frame = bounds
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      var leading: CGFloat = 0
      for button in buttons {
        let drag = strip.drag.flatMap { $0.id == button.tabID ? $0 : nil }
        let width = button.tabID == strip.activeID ? widths.selected : widths.other
        button.frame = MacTabStripGroup.frame(
          leading: leading, width: width, size: bounds.size, rtl: rtl, drag: drag)
        button.layer?.zPosition = drag == nil ? 0 : 1
        button.alphaValue = drag?.isTearing == true ? 0.75 : 1
        leading += width + TabMetrics.spacing
      }
    }

    override func mouseDown(with event: NSEvent) {
      guard let strip else { return }
      if event.clickCount == 2 {
        if strip.isInTitlebar {
          TitlebarDoubleClick.perform(
            on: unsafe window,
            setting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
        } else {
          strip.actions.newTab()
        }
      } else if strip.isInTitlebar, let window = unsafe window {
        window.performDrag(with: event)
      }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
      strip?.isInTitlebar == true || super.acceptsFirstMouse(for: event)
    }

    func select(_ id: String) { strip?.actions.select(id) }

    func menu(for id: String) -> NSMenu? {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return nil }
      let items = TabContextMenu(
        tab: tab, actions: strip.actions,
        canCloseToRight: !tab.isPinned && tab.id != strip.tabs.last?.id, isSplit: strip.isSplit,
        numberedPanes: strip.numberedPanes)
      return NSHostingMenu(
        rootView: items.environment(\.copyWithConfirmation, environment.copyWithConfirmation))
    }

    func globalLocation(_ event: NSEvent) -> CGPoint {
      let local = (viewport as NSView? ?? self).convert(event.locationInWindow, from: nil)
      return CGPoint(x: local.x + (strip?.origin.x ?? 0), y: local.y + (strip?.origin.y ?? 0))
    }

    func drag(_ id: String, from start: CGPoint, to point: CGPoint, ended: Bool) {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return }
      if ended {
        strip.dragEnded(point, tab)
      } else {
        let deltaX = point.x - start.x
        let translation = CGSize(
          width: userInterfaceLayoutDirection == .rightToLeft ? -deltaX : deltaX,
          height: point.y - start.y)
        let widths = widths
        strip.dragChanged(.init(translation: translation, location: point), tab, strip.tabs) {
          $0.id == strip.activeID ? widths.selected : widths.other
        }
      }
    }
  }
#endif
