#if os(macOS)
  import AppKit
  import SwiftUI

  /// The tab's independently focusable actions retain the same controls as the touch strip.
  @MainActor
  final class MacTabInlineControls {
    private(set) var mode: NSView?
    private(set) var close: NSView?
    var setCloseHovered: ((Bool) -> Void)?
    private var tab: TabItemState?
    private var actions = TabActions()
    private var environment = EnvironmentValues()

    func update(
      tab: TabItemState, actions: TabActions, environment: EnvironmentValues, in owner: NSView
    ) {
      self.tab = tab
      self.actions = actions
      self.environment = environment
      if !tab.isPinned, let value = tab.viewMode, actions.setViewMode != nil {
        let control = TabViewModeSwitch(mode: value) { [weak self] side in
          self?.actions.setViewMode?(tab.id, side)
        }
        mode = install(control, into: mode, on: owner)
      } else if let mode {
        mode.removeFromSuperview()
        self.mode = nil
      }
      if close != nil { makeClose(in: owner) }
      updateAccessibility(on: owner)
    }

    func showClose(_ show: Bool, in owner: NSView) {
      guard (close != nil) != show else { return }
      if show {
        makeClose(in: owner)
      } else {
        close?.removeFromSuperview()
        close = nil
      }
      updateAccessibility(on: owner)
    }

    private func makeClose(in owner: NSView) {
      guard let tab else { return }
      let control = TabCloseButton(
        id: tab.id, title: tab.displayTitle, close: { [weak self] id in self?.actions.close(id) },
        hover: { [weak self] inside in self?.setCloseHovered?(inside) })
      close = install(control, into: close, on: owner)
    }

    func hitTest(_ point: NSPoint) -> NSView? {
      close?.hitTest(point) ?? mode?.hitTest(point)
    }

    private func updateAccessibility(on owner: NSView) {
      owner.setAccessibilityChildren([mode, close].compactMap { $0 })
    }

    private func install<Content: View>(_ view: Content, into existing: NSView?, on owner: NSView)
      -> NSView
    {
      let content = ActionContent(view: view, values: environment)
      if let host = existing as? NSHostingView<ActionContent<Content>> {
        host.rootView = content
        return host
      }
      let host = NSHostingView(rootView: content)
      host.sizingOptions = []
      owner.addSubview(host)
      return host
    }

    private struct ActionContent<Content: View>: View {
      let view: Content
      let values: EnvironmentValues
      var body: some View { view.environment(\.self, values) }
    }
  }
#endif
