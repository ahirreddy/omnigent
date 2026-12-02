import CoreGraphics
import Foundation
import OmnigentUIComponents

struct PaneHeaderState: Equatable {
  let id: String
  let number: Int
  let title: String
  let symbol: String
  let focused: Bool
  let canClose: Bool

  var closeLabel: String {
    canClose ? String(localized: "Close \(title)") : String(localized: "Close pane \(number)")
  }
}

enum PaneHeaderAction: Int {
  case splitRight, splitDown, hide, close

  var title: String {
    switch self {
    case .splitRight: String(localized: "Split Right")
    case .splitDown: String(localized: "Split Down")
    case .hide: String(localized: "Hide Pane")
    case .close: String(localized: "Close Pane")
    }
  }

  var symbol: String {
    switch self {
    case .splitRight: "rectangle.split.2x1"
    case .splitDown: "rectangle.split.1x2"
    case .hide: "minus.square"
    case .close: "xmark"
    }
  }
}

@MainActor
struct PaneHeaderControls {
  let state: PaneHeaderState
  let store: TabStore
  let resolve: (AppTab, SideChatNumbers?) -> TabItemState

  struct TabChoice {
    let id: String
    let title: String
    let symbol: String
    let isCurrent: Bool
  }

  /// Resolve other tab titles only when their picker opens.
  func tabChoices() -> [TabChoice] {
    let numbers = store.splitLayout?.paneNumbers ?? [:]
    let sideChats = SideChatNumbers(store.tabs)
    return store.tabs.map { tab in
      let item = resolve(tab, sideChats)
      let title = numbers[tab.id].map { "Pane \($0) · \(item.displayTitle)" } ?? item.displayTitle
      return TabChoice(
        id: tab.id, title: title, symbol: item.kind.systemImage, isCurrent: tab.id == state.id)
    }
  }

  func perform(_ action: PaneHeaderAction) {
    switch action {
    case .splitRight: store.splitPane(state.id, axis: .columns)
    case .splitDown: store.splitPane(state.id, axis: .rows)
    case .hide: store.hidePane(state.id)
    case .close: store.requestClosePane(state.id)
    }
  }
}

struct PaneHeaderFrames {
  let badge: CGRect
  let picker: CGRect
  private let bounds: CGRect
  private let mirrored: Bool
  private let actionStart: CGFloat
  private let actionWidth: CGFloat

  init(bounds: CGRect, badgeSize: CGSize, actionCount: Int, mirrored: Bool) {
    self.bounds = bounds
    self.mirrored = mirrored
    let width = max(0, bounds.width - 16)
    actionWidth = min(max(27, bounds.height), width / CGFloat(actionCount + 1))
    actionStart = 8 + width - CGFloat(actionCount) * actionWidth
    let badgeWidth = min(max(14, badgeSize.width + 6), width / 5)
    let badgeHeight = min(bounds.height, max(15, badgeSize.height))
    let pickerStart = 8 + badgeWidth + 4
    func frame(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: mirrored ? bounds.width - leading - width : leading, y: top, width: width, height: height
      )
    }
    badge = frame(8, (bounds.height - badgeHeight) / 2, badgeWidth, badgeHeight)
    picker = frame(pickerStart, 0, max(0, actionStart - pickerStart), bounds.height)
  }

  func action(at index: Int) -> CGRect {
    let leading = actionStart + CGFloat(index) * actionWidth
    return CGRect(
      x: mirrored ? bounds.width - leading - actionWidth : leading,
      y: 0, width: actionWidth, height: bounds.height)
  }
}
