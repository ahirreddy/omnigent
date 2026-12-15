import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One control a CLI block reveals on hover or focus, also offered in its context menu and as a
/// VoiceOver action.
struct CLIAction: Identifiable {
  let title: String
  let systemImage: String
  /// The button's accessibility identifier.
  let identifier: String
  let perform: @MainActor () -> Void

  var id: String { identifier }

  var entry: TabMenuEntry {
    .action(.init(title: title, symbol: systemImage, identifier: identifier, run: perform))
  }
}

struct CLITouchActionsButton {
  static let width: CGFloat = 28
  let actions: [CLIAction]

  func makeView(in context: NativeViewContext) -> NativeView {
    if actions.count == 1, let action = actions.first {
      return ContentAction(
        action.title, symbol: action.systemImage, iconOnly: true,
        in: context, action: action.perform
      ).named("\(action.identifier)-touch")
    }
    return contentMenu("Actions", in: context) { actions.map(\.entry) }
      .named("\(actions.first?.identifier ?? "cli")-more")
  }
}

extension NativeView {
  func cliActions(
    _ actions: [CLIAction], trailingClearance: CGFloat = 0, in context: NativeViewContext
  ) -> NativeView {
    guard !actions.isEmpty else { return self }
    #if os(macOS)
      let controls = NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny,
        insets: .init(horizontal: Theme.Spacing.extraSmall, vertical: 0))
      controls.backdrop = ThemeBackdrop(
        .card(
          tint: .system(context.cliPalette.composerBand.color),
          stroke: .system(context.cliPalette.rule.color)), in: context, radius: 6)
      for action in actions {
        controls.append(
          ContentAction(
            action.title, symbol: action.systemImage, iconOnly: true, in: context,
            action: action.perform
          ).named(action.identifier))
      }
      let view = CLIActionOverlay(
        self, actions: actions, buttons: controls, trailingClearance: trailingClearance)
      view.hidesUntilFocused = true
      return view
    #else
      let stack = NativeStack(.horizontal, alignment: .start)
      stack.append(self, share: 1)
      stack.append(
        CLITouchActionsButton(actions: actions).makeView(in: context), fixed: Theme.Control.target)
      return ContentMenuHost(stack) { _ in actions.map(\.entry) }
    #endif
  }
}

final class CLIActionOverlay: ContentMenuHost {
  private let buttons: NativeView
  private let trailingClearance: CGFloat

  init(
    _ body: NativeView, actions: [CLIAction] = [], buttons: NativeView,
    trailingClearance: CGFloat = 0
  ) {
    self.buttons = buttons
    self.trailingClearance = trailingClearance
    super.init(body) { _ in actions.map(\.entry) }
    addSubview(buttons)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    let fit = buttons.contentSizeThatFits(width: max(0, rect.width - trailingClearance))
    buttons.place(
      in: CGRect(
        x: isLayoutRightToLeft
          ? rect.minX + trailingClearance : rect.maxX - fit.width - trailingClearance,
        y: rect.minY, width: fit.width, height: fit.height))
  }

  #if os(macOS)
    var hidesUntilFocused = false { didSet { buttons.isHidden = hidesUntilFocused } }
    override var acceptsFirstResponder: Bool { hidesUntilFocused }
    override func becomeFirstResponder() -> Bool {
      buttons.isHidden = false
      requestLayout()
      return true
    }

    override func resignFirstResponder() -> Bool {
      Task { @MainActor [weak self] in
        guard let self, hidesUntilFocused else { return }
        let responder = unsafe window?.firstResponder as? NSView
        buttons.isHidden = responder?.isDescendant(of: self) != true
      }
      return true
    }
  #endif
}
