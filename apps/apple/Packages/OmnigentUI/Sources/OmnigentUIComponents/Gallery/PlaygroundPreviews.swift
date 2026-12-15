import DeveloperToolsSupport

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#Preview("Full layout", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .streaming)).makeView()
}

#Preview("Terminal mode", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .terminal)).makeView()
}

#Preview("Pending approvals", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .approvals)).makeView()
}

#Preview("Errors", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .errors)).makeView()
}

#Preview("Empty", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .empty)).makeView()
}

#Preview("Compact", traits: .fixedLayout(width: 480, height: 900)) {
  PlaygroundView(model: PlaygroundModel(scenario: .compact)).makeView()
}

#Preview("New session", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .newSession)).makeView()
}

#Preview("Inbox", traits: .fixedLayout(width: 1_400, height: 860)) {
  PlaygroundView(model: PlaygroundModel(scenario: .inbox)).makeView()
}

#Preview("Server settings", traits: .fixedLayout(width: 900, height: 600)) {
  PlaygroundView(model: PlaygroundModel(scenario: .serverSettings)).makeView()
}

#Preview("Themes", traits: .fixedLayout(width: 1_000, height: 900)) {
  ThemeGalleryView().makeView()
}
