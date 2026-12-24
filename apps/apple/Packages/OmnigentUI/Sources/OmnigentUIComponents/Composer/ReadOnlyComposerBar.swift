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

final class NativeReadOnlyComposerView: NativeLayoutView {
  private let lock = NativeIcon(symbol: "lock")
  private let message = NativeLabel("", lines: 0)
  private let button = NativeReadOnlyForkButton(frame: .zero)
  private var symbolSize: CGFloat { ceil(presentation?.font.pointSize ?? 0) }
  private var presentation: Appearance?

  private struct Appearance: Equatable {
    let text: String
    let font: NativeFont
    let color: NativeColor
    let lineSpacing: CGFloat
    let rtl: Bool
    let offersFork: Bool
    let buttonSize: CGSize
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(lock)
    addSubview(message)
    addSubview(button)
    configureAccessibility(id: "composer-read-only", isElement: true)
    lock.hideControlCellAccessibility()
  }

  func show(_ content: NativeReadOnlyComposer, environment: NativeViewContext) {
    button.show(action: content.fork, environment: environment)
    let font =
      content.cliPoints.map { NativeFont.monospacedSystemFont(ofSize: $0, weight: .regular) }
      ?? environment.font(.footnote)
    let color =
      content.cliPoints == nil
      ? NativeColor.secondaryText : environment.cliPalette.placeholder.color
    let next = Appearance(
      text: content.reason
        ?? String(localized: "This session is read-only.", locale: environment.locale),
      font: font, color: color,
      lineSpacing: (content.cliPoints ?? 0) * CLIFontSize.lineSpacingRatio,
      rtl: environment.layoutDirection == .rightToLeft, offersFork: content.fork != nil,
      buttonSize: button.intrinsicContentSize)
    guard presentation != next else { return }
    presentation = next
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = next.lineSpacing
    paragraph.alignment = .center
    message.attributedText = NSAttributedString(
      string: next.text,
      attributes: [.font: next.font, .foregroundColor: next.color, .paragraphStyle: paragraph])
    lock.show(symbol: "lock", tintColor: next.color)
    button.isHidden = !next.offersFork
    #if os(macOS)
      configureAccessibility(
        label: next.offersFork ? nil : next.text, role: next.offersFork ? .group : .staticText)
      if next.offersFork { setAccessibilityLabel(nil) }
      setAccessibilityChildren(next.offersFork ? [message, button] : [])
    #else
      isAccessibilityElement = !next.offersFork
      accessibilityTraits = next.offersFork ? [] : .staticText
      accessibilityLabel = next.offersFork ? nil : next.text
      accessibilityElements = next.offersFork ? [message, button] : nil
    #endif
    invalidateMeasurement()
  }

  private struct Measurements {
    let size: CGSize
    let text: CGSize
    let button: CGSize
  }

  private func dimensions(at offeredWidth: CGFloat?) -> Measurements {
    let gap = Theme.Spacing.extraSmall
    let caption = message.intrinsicContentSize
    let action = button.isHidden ? CGSize.zero : button.intrinsicContentSize
    let width = max(0, offeredWidth ?? max(symbolSize + gap + caption.width, action.width))
    let available = max(0, width - symbolSize - gap)
    let textWidth = min(available, max(0, caption.width))
    let text = CGSize(
      width: textWidth, height: ceil(textWidth > 0 ? message.height(for: textWidth) : caption.height))
    let size = CGSize(
      width: width,
      height: max(symbolSize, text.height) + (button.isHidden ? 0 : gap + action.height))
    return Measurements(
      size: size, text: text, button: CGSize(width: min(action.width, width), height: action.height)
    )
  }

  func size(fitting width: CGFloat?) -> CGSize { dimensions(at: width).size }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    size(fitting: limit.width)
  }

  override func arrange(in rect: CGRect) {
    let measurements = dimensions(at: rect.width)
    let text = measurements.text
    let action = measurements.button
    let rtl = presentation?.rtl == true
    let rowHeight = max(symbolSize, text.height)
    let top = (rect.height - measurements.size.height) / 2
    let gap = Theme.Spacing.extraSmall
    let iconWidth = min(rect.width, symbolSize)
    let start = max(0, (rect.width - iconWidth - gap - text.width) / 2)
    let end = rect.width - start
    lock.place(
      x: rtl ? end - iconWidth : start, y: top + (rowHeight - symbolSize) / 2,
      width: iconWidth, height: symbolSize)
    message.place(
      x: rtl ? start : end - text.width, y: top + (rowHeight - text.height) / 2,
      width: text.width, height: text.height)
    button.place(
      x: (rect.width - action.width) / 2, y: top + rowHeight + gap,
      width: action.width, height: action.height)
  }
}

final class NativeReadOnlyForkButton: ContentButton {
  private var fork: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("composer-fork-to-continue")
    #if os(macOS)
      cell = AccessibleCell(textCell: "")
      bezelStyle = .rounded
      controlSize = .small
      image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
      imagePosition = .imageLeading
      cell?.setAccessibilityIdentifier("composer-fork-to-continue")
      target = self
      action = #selector(press)
    #else
      var style = UIButton.Configuration.plain()
      style.buttonSize = .small
      style.image = UIImage(systemName: "arrow.triangle.branch")
      style.imagePadding = Theme.Spacing.extraSmall
      configuration = style
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(action: (@MainActor () -> Void)?, environment: NativeViewContext) {
    fork = action
    let enabled = environment.isEnabled && action != nil
    if isEnabled != enabled { isEnabled = enabled }
    let label = String(localized: "Fork to continue", locale: environment.locale)
    #if os(macOS)
      if title != label {
        title = label
        configureAccessibility(label: label)
      }
    #else
      if configuration?.title != label { configuration?.title = label }
    #endif
  }

  @objc private func press() {
    guard isEnabled, !isHidden else { return }
    fork?()
  }
}
