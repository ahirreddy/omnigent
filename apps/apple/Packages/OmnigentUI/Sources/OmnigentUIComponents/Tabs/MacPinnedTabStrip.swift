#if os(macOS)
  import AppKit
  import SwiftUI

  /// A pane's pinned tabs share a native strip. A tab keeps its button across reorders and updates.
  struct MacPinnedTabStrip: NSViewRepresentable {
    let tabs: [TabItemState]
    let activeID: String?
    let isFocused: Bool
    let isSplit: Bool
    let isInTitlebar: Bool
    let numberedPanes: [TabItemState]
    let actions: TabActions
    let drag: TabDrag?
    let origin: CGPoint
    let dragChanged: (TabDrag.Pointer, TabItemState, [TabItemState]) -> Void
    let dragEnded: (CGPoint, TabItemState) -> Void

    static func width(count: Int) -> CGFloat {
      CGFloat(count) * TabMetrics.pinnedWidth + CGFloat(max(0, count - 1)) * TabMetrics.spacing
    }

    static func buttonFrame(at index: Int, in size: CGSize, rtl: Bool, drag: TabDrag?) -> NSRect {
      let offset =
        CGFloat(index) * (TabMetrics.pinnedWidth + TabMetrics.spacing) + (drag?.offset ?? 0)
      let leading = rtl ? size.width - TabMetrics.pinnedWidth - offset : offset
      let top =
        (size.height - TabMetrics.height) / 2 + (drag?.isTearing == true ? drag?.lift ?? 0 : 0)
      return NSRect(x: leading, y: top, width: TabMetrics.pinnedWidth, height: TabMetrics.height)
    }

    func makeNSView(context: Context) -> MacPinnedTabStripView { MacPinnedTabStripView() }

    func updateNSView(_ view: MacPinnedTabStripView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class MacPinnedTabStripView: NSView {
    private(set) var buttons: [MacPinnedTabButton] = []
    private var strip: MacPinnedTabStrip?
    private var environment = EnvironmentValues()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Pinned tabs")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ strip: MacPinnedTabStrip, environment: EnvironmentValues) {
      self.strip = strip
      self.environment = environment
      if buttons.map(\.tabID) != strip.tabs.map(\.id) {
        var previous = Dictionary(uniqueKeysWithValues: buttons.map { ($0.tabID, $0) })
        buttons = strip.tabs.map { tab in
          if let retained = previous.removeValue(forKey: tab.id) { return retained }
          let button = MacPinnedTabButton(id: tab.id, strip: self)
          addSubview(button)
          return button
        }
        for removed in previous.values { removed.removeFromSuperview() }
        setAccessibilityChildren(buttons)
      }
      for (button, tab) in zip(buttons, strip.tabs) {
        button.show(tab, strip: strip, environment: environment)
      }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      for (index, button) in buttons.enumerated() {
        let drag = strip?.drag.flatMap { $0.id == button.tabID ? $0 : nil }
        button.frame = MacPinnedTabStrip.buttonFrame(
          at: index, in: bounds.size, rtl: rtl, drag: drag)
        button.layer?.zPosition = drag == nil ? 0 : 1
        button.alphaValue = drag?.isTearing == true ? 0.75 : 1
      }
    }

    func select(_ id: String) { strip?.actions.select(id) }

    func menu(for id: String) -> NSMenu? {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return nil }
      let items = TabContextMenu(
        tab: tab, actions: strip.actions, canCloseToRight: false, isSplit: strip.isSplit,
        numberedPanes: strip.numberedPanes)
      return NSHostingMenu(
        rootView: items.environment(\.copyWithConfirmation, environment.copyWithConfirmation))
    }

    func globalLocation(_ event: NSEvent) -> CGPoint {
      let local = convert(event.locationInWindow, from: nil)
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
        strip.dragChanged(.init(translation: translation, location: point), tab, strip.tabs)
      }
    }
  }
#endif
