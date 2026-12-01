import SwiftUI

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
  let fill: Color.Resolved
  let ink: Color.Resolved

  init(face: ComposerActionFace, environment: EnvironmentValues) {
    let layout = environment.composerLayoutStyle
    diameter = layout.sendCircle
    radius = layout.sendCornerRadius
    reducedMotion = environment.accessibilityReduceMotion
    #if os(macOS)
      pointSize = NSFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      pointSize =
        UIFont.preferredFont(forTextStyle: face.isStop ? .caption1 : .body, compatibleWith: traits)
        .pointSize
    #endif
    if face.isStop {
      let dark = environment.colorScheme == .dark
      fill = Color(white: dark ? 0.92 : 0.1).resolve(in: environment)
      ink = (dark ? Color.black : .white).resolve(in: environment)
    } else {
      let background = face.value == nil ? ThemeColor.accent : .hover
      let foreground = face.value == nil || face.busy ? ThemeColor.onAccent : .secondary
      fill = background.resolve(in: environment).resolve(in: environment)
      ink = foreground.resolve(in: environment).resolve(in: environment)
    }
  }

  func rect(in bounds: CGRect) -> CGRect {
    CGRect(
      x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2, width: diameter,
      height: diameter)
  }
}
