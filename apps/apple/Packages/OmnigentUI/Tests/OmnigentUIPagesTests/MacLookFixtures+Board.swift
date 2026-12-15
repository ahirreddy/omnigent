import OmnigentPlatform

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension LookFixtures {
  // MARK: Project board

  /// A project board screen, under a window root's appearance so controls take the theme's
  /// accent as they do in the app.
  static func board(_ screen: LookScreen, in context: NativeViewContext = .init()) -> NativeView {
    var state = PreviewData.boardState
    switch screen {
    case .projectBoardEmpty: state = PreviewData.emptyBoardState
    case .projectBoardQuickView: state.quickViewID = "board_unread"
    case .projectBoardComposer: state.isComposerShown = true
    default: break
    }
    return PreviewData.projectBoard(state, in: context.setting(\.omnigentTheme, .omni)) { _ in }
  }
}
