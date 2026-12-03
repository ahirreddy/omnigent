import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Both native menus resolve an action against the harness's latest reported options.
struct NativeApprovalMenu {
  enum Style: Equatable {
    case footer
    case touch(compact: Bool)
    case statusLine(points: CGFloat)

    var isStatusLine: Bool {
      if case .statusLine = self { return true }
      return false
    }

    var isTouchChip: Bool {
      if case .touch = self { return true }
      return false
    }
  }

  let modes: ApprovalModes
  let style: Style
  let select: (@MainActor (ApprovalModeOption) -> Void)?

  var options: [ApprovalModeOption] {
    style.isStatusLine ? modes.options.filter(\.isSwitchable) : modes.options
  }

  func canSelect(_ option: ApprovalModeOption) -> Bool {
    option.isSwitchable || (!style.isStatusLine && modes.selectedID == option.id)
  }

  func choose(_ id: String) {
    guard let current = modes.options.first(where: { $0.id == id }), canSelect(current) else {
      return
    }
    select?(current)
  }

  func note(_ locale: Locale) -> String {
    String(
      localized: "Shift-Tab switches modes. The sandbox and model are separate.", locale: locale)
  }

  struct Face: Equatable {
    let title: String
    let label: String
    let value: String
    let help: String
    let text: PlatformColor
    let symbol: String?
    let symbolColor: PlatformColor
    let font: PlatformFont
    let touch: Bool

    init(_ source: NativeApprovalMenu, environment: EnvironmentValues) {
      let mode = source.modes.selected
      let name = mode?.label ?? String(localized: "Approvals", locale: environment.locale)
      let risk = mode?.risk ?? .ask
      let style = source.style
      touch = style.isTouchChip
      title = style == .touch(compact: true) ? ApprovalModeChip.shortName(name) : name
      label =
        style.isStatusLine
        ? "\(source.modes.title), \(name)"
        : String(localized: "Approval mode, \(name)", locale: environment.locale)
      value = mode?.risk.accessibilityDescription ?? "not reported"
      var description = String(localized: "Approval mode: \(name)", locale: environment.locale)
      if let harness = mode?.harnessLabel, harness != name { description += " (\(harness))" }
      if let detail = mode?.detail { description += " \u{2014} \(detail)" }
      help =
        description + ". "
        + String(localized: "Shift-Tab switches modes.", locale: environment.locale)

      if case .statusLine(let points) = style {
        let palette = environment.cliPalette
        text = risk == .fullAccess ? palette.needsYou.platformColor : palette.dim.platformColor
        font = .monospacedSystemFont(ofSize: points, weight: .regular)
        symbol = nil
      } else {
        text = PlatformColor(
          (risk == .fullAccess ? Theme.warning : ThemeColor.primary).resolve(in: environment))
        #if os(macOS)
          font = .preferredFont(forTextStyle: .callout)
        #else
          let traits = UITraitCollection(
            preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
          font = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        #endif
        symbol = risk.systemImage
      }
      let symbolTint: ThemeColor
      if style == .footer {
        symbolTint = risk.symbolColor
      } else if risk == .fullAccess {
        symbolTint = Theme.warning
      } else {
        symbolTint = risk <= .ask ? .secondary : .primary
      }
      symbolColor = PlatformColor(symbolTint.resolve(in: environment))
    }

    func size(_ intrinsic: CGSize, proposal: ProposedViewSize) -> CGSize {
      let overflow =
        touch
        ? max(
          0, ceil(title.size(withAttributes: [.font: font]).width) - ComposerBarMetrics.modeWidth)
        : 0
      return CGSize(
        width: min(proposal.width ?? .infinity, max(1, intrinsic.width - overflow)),
        height: touch ? max(Theme.Control.target, intrinsic.height) : intrinsic.height)
    }
  }
}
