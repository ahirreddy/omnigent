import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Why each action on an automation shared with the caller is disabled (the web's
/// `OWNER_ONLY_REASONS`).
enum OwnerOnlyReason {
  static let runNow = "Only the automation\u{2019}s owner can run it."
  static let edit = "Only the automation\u{2019}s owner can edit it."
  static let share = "Only the automation\u{2019}s owner can share it."
  static let clone = "Only the automation\u{2019}s owner can clone it."
  static let pause = "Only the automation\u{2019}s owner can pause it."
  static let resume = "Only the automation\u{2019}s owner can resume it."
  static let delete = "Only the automation\u{2019}s owner can delete it."
}

/// One automation card: name, failure warning, Paused pill, schedule and next run (or that a
/// trigger runs when items match), and its menu. A shared one's actions show disabled.
struct AutomationRowView {
  struct Actions {
    var edit: (@MainActor () -> Void)?
    var togglePaused: (@MainActor () -> Void)?
    var runNow: (@MainActor () -> Void)?
    var delete: (@MainActor () -> Void)?
    var share: (@MainActor () -> Void)?
    var clone: (@MainActor () -> Void)?
    /// The server clones automations: Clone shows, disabled on one shared with the caller.
    var offersClone = false
    var openLastRun: (@MainActor () -> Void)?
    /// Opens the automation's page; without it a double click edits.
    var open: (@MainActor () -> Void)?
  }

  let row: AutomationRow
  let actions: Actions

  #if os(macOS)
    typealias Card = MacAutomationCard
  #else
    typealias Card = AutomationTouchCard
  #endif

  func makeView(in context: NativeViewContext = .init()) -> Card {
    let view = Card(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: Card, in context: NativeViewContext) {
    #if os(macOS)
      view.show(row: row, actions: actions, rightToLeft: context.isRightToLeft)
    #else
      view.show(row: row, actions: actions, layoutDirection: context.layoutDirection)
    #endif
  }
}
