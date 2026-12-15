import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerActionFace: Equatable {
  struct Alternative: Equatable {
    let intent: ComposerSendIntent
    let title: String
    let enabled: Bool
  }

  enum Kind: Equatable {
    case stop
    case submit(ComposerSendIntent)
  }

  let kind: Kind
  let title: String
  let help: String
  var hint: String?
  var value: String?
  var busy = false
  var enabled = true
  var alternative: Alternative?

  var isStop: Bool { kind == .stop }
  var symbol: String {
    switch kind {
    case .stop: "stop.fill"
    case .submit(.queue): "text.append"
    case .submit: "arrow.up"
    }
  }
  var identifier: String { isStop ? "composer-stop" : "composer-send" }
}

struct ComposerActionAppearance: Equatable {
  let diameter: CGFloat
  let radius: CGFloat
  let pointSize: CGFloat
  let reducedMotion: Bool
  let fill: NativeColor
  let ink: NativeColor

  init(face: ComposerActionFace, environment: NativeViewContext) {
    let layout = environment.composerLayoutStyle
    diameter = layout.sendCircle
    radius = layout.sendCornerRadius
    reducedMotion = environment.accessibilityReduceMotion
    #if os(macOS)
      pointSize = NSFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      pointSize =
        UIFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body, compatibleWith: traits)
        .pointSize
    #endif
    if face.isStop {
      let dark = environment.colorScheme == .dark
      fill = NativeColor(white: dark ? 0.92 : 0.1, alpha: 1).resolved(in: environment)
      ink = (dark ? NativeColor.black : .white).resolved(in: environment)
    } else {
      let background = face.value == nil ? ThemeColor.accent : .hover
      let foreground = face.value == nil || face.busy ? ThemeColor.onAccent : .secondary
      fill = background.resolve(in: environment)
      ink = foreground.resolve(in: environment)
    }
  }

  func rect(in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter,
      height: diameter)
  }
}
