import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class DraftAttachmentChip: NativeSlot {
  private(set) var file: DraftAttachment?
  var invoke: ((Bool) -> Void)?
  private let icon = ChipIcon()
  private let (name, status) = (NativeLabel("", lines: 1), NativeLabel("", lines: 2))
  private let retry = NativeButton("", symbol: "arrow.clockwise", iconOnly: true)
  private let remove = NativeButton("", symbol: "xmark.circle.fill", iconOnly: true)
  private var (maxWidth, chipHeight): (CGFloat, CGFloat) = (260, 32)
  override init(frame: CGRect) {
    super.init(frame: frame)
    (name.lineBreakMode, status.lineBreakMode) = (.byTruncatingMiddle, .byTruncatingTail)
    configureSemanticGroup()
    retry.onPress = { [weak self] in self?.invoke?(true) }
    remove.onPress = { [weak self] in self?.invoke?(false) }
    retry.hideControlCellAccessibility()
    remove.hideControlCellAccessibility()
    let row = hRow(Gap.extraSmall, insets: .edges(Gap.small, Gap.extraSmall))
    row.append(icon)
    row.append(vCol(0, [name, status]), share: 1)
    row.append(retry)
    row.append(remove)
    content = row
  }
  func apply(
    _ next: DraftAttachment, retry canRetry: Bool, remove canRemove: Bool, in env: NativeViewContext
  ) {
    let idChanged = file?.id != next.id
    file = next
    let (textSize, detailSize) = (env.font(.caption1).pointSize, env.font(.caption2).pointSize)
    let weight: NativeFont.Weight = env.legibilityWeight == .bold ? .semibold : .regular
    let titleFont: NativeFont = .systemFont(ofSize: textSize, weight: weight)
    let detailFont: NativeFont = .systemFont(ofSize: detailSize, weight: weight)
    let fail = next.state.failureMessage != nil
    let (ink, secondary, warn) = (env.tint(.primary), env.tint(.secondary), env.tint(.failure))
    (name.font, status.font) = (titleFont, detailFont)
    (name.textColor, status.textColor) = (ink, fail ? warn : secondary)
    (retry.isHidden, remove.isHidden) = (!canRetry, !canRemove)
    (retry.isEnabled, remove.isEnabled) = (env.isEnabled, env.isEnabled)
    let detail = next.statusText(locale: env.locale)
    name.alignRTL(env.isRightToLeft)
    status.alignRTL(env.isRightToLeft)
    (name.value, status.value) = (next.title, detail)
    status.configureAccessibility(label: fail ? "Failed, \(detail)" : detail)
    let retryTitle = "Retry \(next.title)"
    setToolTip("\(next.title)\n\(detail)")
    retry.composerMeta(
      id: idChanged ? "draft-attachment-retry-\(next.id)" : nil, label: retryTitle, help: retryTitle
    )
    remove.composerMeta(
      id: idChanged ? "draft-attachment-remove-\(next.id)" : nil, label: next.removalLabel,
      help: next.removalLabel)
    if idChanged { identify("draft-attachment-\(next.id)") }
    retry.setSymbolTint(ink)
    remove.setSymbolTint(secondary)
    let high = env.colorSchemeContrast == .increased
    let border = fail && !high ? warn.withAlphaComponent(0.4) : env.tint(.border)
    setSurface(
      background: env.tint(.surface), border: border, borderWidth: high ? 1.5 : 0.5,
      cornerRadius: Theme.Radius.medium, continuous: false)
    let iconSize = max(Theme.Control.icon, textSize)
    icon.update(
      next, size: iconSize, tint: fail ? warn : secondary,
      reduceMotion: env.accessibilityReduceMotion)
    let target = max(platformValue(mac: 20, ios: Theme.Control.target), textSize + 6)
    let actions = CGFloat((canRetry ? 1 : 0) + (canRemove ? 1 : 0))
    maxWidth =
      2 * Gap.small + iconSize + Gap.extraSmall + 200 * max(1, textSize / 13)
      + actions * (target + Gap.tiny)
    chipHeight = max(
      target, ceil(titleFont.lineHeight) + 2 * ceil(detailFont.lineHeight) + 2 * Gap.extraSmall)
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let fit = super.preferredSize(
      in: .init(width: min(maxWidth, limit.width ?? maxWidth), height: chipHeight))
    return CGSize(width: min(maxWidth, fit.width), height: chipHeight)
  }
  private final class ChipIcon: NativeLayoutView {
    private let (ring, image) = (CAShapeLayer(), NativeIcon())
    private var (spinner, side): (NativeSpinner?, CGFloat) = (nil, Theme.Control.icon)
    override init(frame: CGRect) {
      super.init(frame: frame)
      configureAccessibility(isElement: false)
      backingLayer?.addSublayer(ring)
      image.hideControlCellAccessibility()
      (ring.fillColor, ring.lineWidth, ring.lineCap) = (nil, 2, .round)
      addSubview(image)
    }
    func update(_ file: DraftAttachment, size: CGFloat, tint: NativeColor, reduceMotion: Bool) {
      if side != size {
        side = size
        invalidateMeasurement()
      }
      let symbol: String?
      var (fraction, spins): (Double?, Bool) = (nil, false)
      switch file.state {
      case .ready, .uploaded: symbol = file.kind == .image ? "photo" : "doc"
      case .failed, .uncertain: symbol = "exclamationmark.triangle.fill"
      case .uploading(let progress):
        (fraction, spins) = (progress, progress == nil && !reduceMotion)
        symbol = progress == nil && reduceMotion ? "arrow.up.circle" : nil
      }
      withoutLayerAnimations {
        (ring.isHidden, ring.strokeColor) = (fraction == nil, tint.cgColor)
        ring.strokeEnd = CGFloat(min(1, max(0, fraction ?? 0)))
      }
      image.show(symbol: symbol, tintColor: tint)
      if spins, spinner == nil {
        let prog = NativeSpinner(size: .small)
        prog.configureAccessibility(isElement: false)
        addSubview(prog)
        spinner = prog
        requestLayout()
      } else if !spins {
        spinner?.removeFromSuperview()
        spinner = nil
      }
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: side, height: side)
    }
    override func arrange(in rect: CGRect) {
      image.place(in: rect)
      spinner?.place(in: rect)
      let path = CGMutablePath()
      let radius = max(0, min(rect.width, rect.height) / 2 - 1)
      path.addArc(
        center: CGPoint(x: rect.midX, y: rect.midY), radius: radius, startAngle: -.pi / 2,
        endAngle: 3 * .pi / 2, clockwise: false)
      ring.path = path
    }
  }
}
extension DraftAttachment {
  var canRetry: Bool { if case .failed = state { true } else { false } }
  var removalLabel: String {
    if case .uploading = state { "Cancel upload of \(title)" } else { "Remove \(title)" }
  }
  func statusText(locale: Locale) -> String {
    switch state {
    case .failed(let message), .uncertain(let message): message
    case .uploading(let progress):
      progress.map {
        "Uploading \($0.formatted(.percent.precision(.fractionLength(0)).locale(locale)))"
      } ?? "Uploading"
    case .uploaded: "Uploaded"
    case .ready:
      byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Ready"
    }
  }
}
final class DraftAttachmentStripView: NativeLayoutView {
  private let row = hRow(Gap.small, insets: .init(Gap.tiny))
  private let pane: NativeScrollPane
  private var chips: [String: DraftAttachmentChip] = [:]
  private var files: [String: DraftAttachment] = [:]
  private var remove: ((DraftAttachment) -> Void)?
  private var retry: ((DraftAttachment) -> Void)?
  private var (enabled, stripHeight): (Bool, CGFloat) = (true, 36)
  override init(frame: CGRect) {
    pane = NativeScrollPane(content: row, axis: .horizontal)
    super.init(frame: frame)
    pane.hideHorizontalScroller()
    addSubview(pane)
  }
  func update(
    attachments next: [DraftAttachment], remove nextRemove: ((DraftAttachment) -> Void)?,
    retry nextRetry: ((DraftAttachment) -> Void)?, in env: NativeViewContext
  ) {
    (remove, retry, enabled) = (nextRemove, nextRetry, env.isEnabled)
    files = next.keyed(by: \.id, keepFirst: false)
    let active = Set(next.map(\.id))
    for id in chips.keys where !active.contains(id) { chips[id] = nil }
    var ordered: [NativeView] = []
    for file in next {
      let chip = chips[file.id] ?? DraftAttachmentChip()
      chips[file.id] = chip
      chip.apply(file, retry: retry != nil && file.canRetry, remove: remove != nil, in: env)
      let fileID = file.id
      chip.invoke = { [weak self] isRetry in
        guard let self, enabled, let live = files[fileID] else { return }
        if isRetry { if live.canRetry { retry?(live) } } else { remove?(live) }
      }
      ordered.append(chip)
    }
    row.setViews(ordered)
    stripHeight = (ordered.first?.contentSizeThatFits().height ?? 32) + 2 * Gap.tiny
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? pane.preferredSize(in: limit).width, height: stripHeight)
  }
  override func arrange(in rect: CGRect) { pane.place(in: rect) }
}
