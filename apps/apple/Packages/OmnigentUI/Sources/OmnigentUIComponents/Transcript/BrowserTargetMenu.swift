import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Which browser a session's agent drives through Chrome DevTools.
nonisolated public enum BrowserTargetChoice: String, CaseIterable, Hashable, Sendable {
  /// Omnigent picks, and asks once when both browsers would do.
  case auto
  /// The Mac app's browser, with the owner's logins.
  case local
  /// The browser on the agent's machine, which works while the Mac sleeps.
  case remote

  /// The menu's order: the two browsers, then letting Omnigent pick.
  public static let menuOrder: [Self] = [.local, .remote, .auto]

  /// The name the chip and the menu give it.
  public var title: String {
    switch self {
    case .auto: "Auto"
    case .local: "This Mac"
    case .remote: "Agent\u{2019}s machine"
    }
  }

  /// The SF Symbol beside the name.
  public var systemImage: String {
    switch self {
    case .auto: "wand.and.stars"
    case .local: "laptopcomputer"
    case .remote: "cloud"
    }
  }
}

/// The session's browser choice, for the Mac toolbar's chip and the iOS title menu.
nonisolated public struct BrowserTargetState: Hashable, Sendable {
  /// The current choice.
  public var choice: BrowserTargetChoice
  /// Why this Mac's browser can't be chosen; `nil` when it can.
  public var localUnavailableReason: String?

  /// Why a session others can see or write to can't use the owner's browser. The server's 403
  /// shows as this too.
  public static let ownerOnly =
    "Only the owner of an unshared session can use this Mac\u{2019}s browser."
  /// That each browser keeps its own logins.
  public static let separateLogins =
    "Logins and cookies don\u{2019}t carry over between this Mac and the agent\u{2019}s machine."

  /// Creates the state.
  /// - Parameters:
  ///   - choice: The current choice.
  ///   - localUnavailableReason: Why This Mac is disabled; `nil` enables it.
  public init(choice: BrowserTargetChoice, localUnavailableReason: String? = nil) {
    self.choice = choice
    self.localUnavailableReason = localUnavailableReason
  }

  /// Whether `option` can be picked: This Mac only where the session allows it.
  public func allows(_ option: BrowserTargetChoice) -> Bool {
    option != .local || localUnavailableReason == nil
  }

  /// What the chip says to VoiceOver and on hover.
  var summary: String { "Browser: \(choice.title)" }
}

/// The browser choices with a check on the current one, then why This Mac is off (when it is)
/// and that logins don't carry over.
struct BrowserTargetMenuItems {
  let state: BrowserTargetState
  let choose: @MainActor (BrowserTargetChoice) -> Void

  var entries: [TabMenuEntry] {
    var menu = BrowserTargetChoice.menuOrder.map { option in
      TabMenuEntry.action(
        .init(
          title: option.title, symbol: option == state.choice ? "checkmark" : option.systemImage,
          identifier: "browser-target-\(option.rawValue)", enabled: state.allows(option)
        ) {
          if state.choice != option, state.allows(option) { choose(option) }
        })
    }
    menu.append(.divider)
    for note in [state.localUnavailableReason, BrowserTargetState.separateLogins].compactMap({ $0 })
    {
      menu.append(.action(.init(title: note, enabled: false) {}))
    }
    return menu
  }

  var submenu: TabMenuEntry {
    .submenu(
      state.summary, entries, symbol: state.choice.systemImage, identifier: "header-browser-target")
  }
}

#if os(macOS)
  struct BrowserTargetChip {
    let state: BrowserTargetState
    let choose: @MainActor (BrowserTargetChoice) -> Void
    static func width(_ choice: BrowserTargetChoice) -> Int {
      choice == .remote ? 4 : 3
    }

    func makeView(in context: NativeViewContext) -> NativeView {
      let button = contentMenu(
        state.choice.title, symbol: state.choice.systemImage, iconOnly: false, in: context
      ) {
        BrowserTargetMenuItems(state: state, choose: choose).entries
      }
      button.explain(state.summary)
      button.describeContent(state.summary)
      return button.named("header-browser-target")
    }
  }
#endif
