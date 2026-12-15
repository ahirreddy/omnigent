import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Native harness receipt group")
struct HarnessInputShellTests {
  private func layout(_ panel: HarnessInputStatusView) {
    #if os(macOS)
      panel.layoutSubtreeIfNeeded()
    #else
      panel.layoutIfNeeded()
    #endif
  }

  private func elements(_ panel: HarnessInputStatusView) -> [HarnessInputRowBase] {
    #if os(macOS)
      panel.accessibilityChildren() as? [HarnessInputRowBase] ?? []
    #else
      panel.accessibilityElements as? [HarnessInputRowBase] ?? []
    #endif
  }

  @Test(
    "Receipt geometry, reading order and the active line survive the overflow threshold",
    arguments: [143, 520])
  func threshold(width: Int) throws {
    let panel = HarnessInputStatusView(frame: CGRect(x: 0, y: 0, width: width, height: 300))
    let style = HarnessInputStyle(NativeViewContext())
    var state = ComposerViewState()
    let queue = (0..<4).map {
      HarnessQueuedPrompt(id: "id-\($0)", text: "Receipt \($0)", action: "start-\($0)")
    }
    func update(_ count: Int) {
      state.harnessQueue = Array(queue.prefix(count))
      panel.apply(HarnessInputRows(state, hasStart: true), style: style, start: { _ in })
      layout(panel)
    }
    update(0)
    #expect(panel.size(at: CGFloat(width)).height == 0)
    state.activePrompt = "Running"
    update(2)
    let first = try #require(elements(panel).first as? HarnessInputRowView)
    let second = try #require(elements(panel).dropFirst().first as? HarnessInputRowView)
    update(3)
    let inline = elements(panel)
    try #require(inline.count == 4)
    #expect(inline[0] === first && inline[1] === second)
    #expect(first.frame.minX == Theme.Spacing.medium)
    #expect(first.frame.width == CGFloat(width) - 2 * Theme.Spacing.medium)
    #expect(abs(second.frame.minY - first.frame.maxY - Theme.Spacing.extraSmall) < 0.001)
    #expect(panel.size(at: CGFloat(width)).height == inline.last?.frame.maxY)
    update(4)
    let overflow = try #require(elements(panel).last as? HarnessInputQueueView)
    #expect(elements(panel).count == 2 && elements(panel).first === first)
    #expect(overflow.frame.height == 100)
    #expect(abs(overflow.frame.minY - first.frame.maxY - Theme.Spacing.extraSmall) < 0.001)
    update(3)
    #if os(macOS)
      let detached = unsafe overflow.superview == nil
    #else
      let detached = overflow.superview == nil
    #endif
    #expect(detached && elements(panel).count == 4)
    #expect(elements(panel).first === first)
    state.activePrompt = nil
    update(0)
    #expect(elements(panel).isEmpty && panel.subviews.isEmpty)
  }

  @Test("Inline Submit follows the receipt after reordering and uses the newest callback")
  func retainedSubmit() throws {
    let panel = HarnessInputStatusView(frame: CGRect(x: 0, y: 0, width: 320, height: 130))
    let style = HarnessInputStyle(NativeViewContext())
    var state = ComposerViewState()
    let one = HarnessQueuedPrompt(id: "first", text: "One", action: "start-one")
    let two = HarnessQueuedPrompt(id: "second", text: "Two", action: "start-two")
    state.harnessQueue = [one, two]
    var actions: [String] = []
    func update(_ callback: @escaping @MainActor (String) -> Void) {
      panel.apply(HarnessInputRows(state, hasStart: true), style: style, start: callback)
      layout(panel)
    }
    update { _ in actions.append("old") }
    let receipt = try #require(elements(panel).first as? HarnessInputRowView)
    state.harnessQueue = [two, one]
    update { _ in actions.append("stale") }
    update { actions.append($0) }
    #expect(elements(panel).last === receipt)
    #if os(macOS)
      _ = NSApplication.shared
      #expect(receipt.button.accessibilityPerformPress())
    #else
      receipt.button.sendActions(for: .primaryActionTriggered)
    #endif
    #expect(actions == ["start-one"])
    state.isReadOnly = true
    update { _ in actions.append("disabled") }
    #expect(receipt.button.isHidden)
  }

  #if os(macOS)
    @Test("Keyboard focus follows the same Submit action into and out of the scroll table")
    func submitFocusAtThreshold() throws {
      let panel = HarnessInputStatusView(frame: CGRect(x: 0, y: 0, width: 340, height: 140))
      let window = NSWindow(
        contentRect: panel.bounds, styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = panel
      defer { window.close() }
      let style = HarnessInputStyle(NativeViewContext())
      var state = ComposerViewState()
      let queue = (0..<4).map {
        HarnessQueuedPrompt(id: String($0), text: "Item", action: String($0))
      }
      func update(_ count: Int) {
        state.harnessQueue = Array(queue.prefix(count))
        panel.apply(HarnessInputRows(state, hasStart: true), style: style, start: { _ in })
        panel.layoutSubtreeIfNeeded()
      }
      update(3)
      let first = try #require(elements(panel).first as? HarnessInputRowView)
      try #require(window.makeFirstResponder(first.button))
      update(4)
      let table = try #require(elements(panel).last as? HarnessInputQueueView)
      let visible = try #require(
        table.table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? HarnessInputRowView)
      #expect(window.firstResponder === visible.button)
      update(3)
      let restored = try #require(elements(panel).first as? HarnessInputRowView)
      #expect(window.firstResponder === restored.button)
    }
  #endif
}
