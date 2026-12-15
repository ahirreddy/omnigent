import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Generic data for the agent browser's choice: This Mac, the agent's machine or Auto.
@MainActor
extension SweepLookFixtures {
  /// The chip (Mac) or title-menu entry (iOS) for each choice, then the menu's items for a
  /// shared session: This Mac off with the owner-only reason, and the logins note.
  static func browserTarget(in values: NativeViewContext) -> NativeView {
    let shared = BrowserTargetState(
      choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
    let states = BrowserTargetChoice.menuOrder.map { BrowserTargetState(choice: $0) }
    #if os(macOS)
      let controls = NativeStack(
        .horizontal, spacing: 12, insets: .init(8),
        views: states.map {
          BrowserTargetChip(state: $0, choose: { _ in }).makeView(in: values)
        })
    #else
      let controls = NativeStack(
        spacing: 12, insets: .init(8),
        views: states.map { state in
          contentMenu(state.summary, symbol: state.choice.systemImage, iconOnly: false, in: values)
          {
            [BrowserTargetMenuItems(state: state, choose: { _ in }).submenu]
          }
        })
    #endif
    controls.backdrop = ThemeBackdrop(.card(), in: values, radius: 16)
    let choices = BrowserTargetChoice.menuOrder.map { choice in
      let control = ContentAction(choice.title, symbol: choice.systemImage, in: values) {}
      control.isEnabled = shared.allows(choice)
      return control as NativeView
    }
    let notice = [shared.localUnavailableReason, BrowserTargetState.separateLogins].compactMap {
      $0
    }.map { values.formDetail($0) }
    let section = values.formSection("Browser", views: choices + notice)
    return NativeStack(spacing: 16, insets: .init(16), views: [controls, section])
  }
}
