import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AgentTreeCellStyle: Equatable {
  let scheme: InterfaceScheme
  let scale: CGFloat
  let failure: NativeColor
  let attention: NativeColor
  let success: NativeColor

  init(environment: NativeViewContext) {
    scheme = environment.colorScheme
    scale = environment.displayScale
    failure = Theme.failure.resolve(in: environment)
    attention = Theme.attention.resolve(in: environment)
    success = Theme.success.resolve(in: environment)
  }

  func tint(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou: attention
    case .failed: failure
    case .done: success
    default:
      #if os(macOS)
        .secondaryLabelColor
      #else
        .secondaryLabel
      #endif
    }
  }
}

struct AgentGraphCardStyle: Equatable {
  let cell: AgentTreeCellStyle
  let running: NativeColor
  let border: NativeColor

  init(_ environment: NativeViewContext) {
    cell = AgentTreeCellStyle(environment: environment)
    running = Theme.running.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }

  func outline(_ activity: AgentTreeActivity) -> PlatformColor {
    switch activity {
    case .needsYou, .failed: cell.tint(activity)
    case .working: running
    default: border
    }
  }
}
