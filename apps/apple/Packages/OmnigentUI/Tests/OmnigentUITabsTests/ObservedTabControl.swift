import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Exercises the same make/update boundary as the window when an observable fixture changes.
@MainActor
protocol TabControlFixture {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}

extension TabStrip: TabControlFixture {}
extension TabStripControls: TabControlFixture {}
extension TabOverviewPresentation: TabControlFixture {}
extension PaneArrangerButton: TabControlFixture {}
extension TabSplitView: TabControlFixture {}
extension KeptAliveTabs: TabControlFixture {}
extension TerminalSplitView: TabControlFixture {}

@MainActor
final class ObservedTabControl: NativeSlot {
  private let observation = NativeObservation()

  init<Model: TabControlFixture>(
    in context: NativeViewContext = .init(), model: @escaping () -> Model
  ) {
    super.init(frame: .zero)
    observation.observe { [weak self] in
      guard let self else { return }
      let next = model()
      if let content {
        next.update(content, in: context)
      } else {
        content = next.makeView(in: context)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

#if os(macOS)
  import OmnigentViewTesting
  import Testing

  extension OffscreenWindow {
    /// Checks the mounted but invisible label, which is intentionally absent from shownText.
    func hasHiddenTab(_ name: String) -> Bool {
      allViews.contains {
        guard let label = $0 as? NSTextField else { return false }
        return label.stringValue == "\(name) hidden" && label.isHiddenOrHasHiddenAncestor
      }
    }
  }
#endif
