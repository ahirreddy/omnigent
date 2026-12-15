import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ReadOnlyComposerBar {
  let reason: String?
  var isCLI = false
  var fork: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let native = NativeReadOnlyComposer(
      reason: reason, cliPoints: isCLI ? CLIFontSize(context).points : nil, fork: fork)
    let band = NativeStack(insets: .init(horizontal: 0, vertical: ComposerBarMetrics.outerPadding))
    if isCLI {
      band.backdrop = ThemeBackdrop(
        .card(tint: .system(context.cliPalette.composerBand.color)), in: context)
    }
    band.append(native.makeView(in: context))
    return band
  }
}

struct UnavailableComposerNotice {
  let reason: String
  let fork: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: Theme.Spacing.extraSmall, leading: Theme.Spacing.small, trailing: Theme.Spacing.small))
    line.append(
      contentCaption(reason, symbol: "lock", in: context).named("composer-unavailable"), share: 1)
    if let fork { line.append(ForkToContinueButton(action: fork).makeView(in: context)) }
    return line
  }
}

struct NativeReadOnlyComposer: NativeControlConfiguration {
  let reason: String?
  let cliPoints: CGFloat?
  let fork: (@MainActor () -> Void)?

  typealias Coordinator = Void
  typealias Control = NativeReadOnlyComposerView

  func makeControl(context: Context) -> Control { .init(frame: .zero) }

  func refresh(_ view: Control, context: Context) {
    view.show(self, environment: context.environment)
  }

  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.size(fitting: proposal.width)
  }
}

struct ForkToContinueButton: NativeControlConfiguration {
  let action: @MainActor () -> Void
  typealias Control = NativeReadOnlyForkButton
  typealias Coordinator = Void

  func makeControl(context: Context) -> Control { .init(frame: .zero) }

  func refresh(_ button: Control, context: Context) {
    button.show(action: action, environment: context.environment)
  }

  func measure(_ proposal: ControlSizeLimit, control button: Control, context: Context) -> CGSize? {
    button.intrinsicContentSize
  }
}
