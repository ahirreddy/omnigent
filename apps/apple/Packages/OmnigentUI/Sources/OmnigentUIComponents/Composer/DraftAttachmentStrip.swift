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

struct DraftAttachmentStyle: Equatable {
  let textSize: CGFloat
  let detailSize: CGFloat
  let bold: Bool
  let rtl: Bool
  let enabled: Bool
  let highContrast: Bool
  let reduceMotion: Bool
  let locale: Locale
  let foreground: NativeColor
  let secondary: NativeColor
  let border: NativeColor
  let surface: NativeColor
  let failure: NativeColor

  init(_ environment: NativeViewContext) {
    textSize = environment.font(.caption1).pointSize
    detailSize = environment.font(.caption2).pointSize
    bold = environment.legibilityWeight == .bold
    rtl = environment.layoutDirection == .rightToLeft
    enabled = environment.isEnabled
    highContrast = environment.colorSchemeContrast == .increased
    reduceMotion = environment.accessibilityReduceMotion
    locale = environment.locale
    foreground = ThemeColor.primary.resolve(in: environment)
    secondary = ThemeColor.secondary.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
    surface = ThemeColor.surface.resolve(in: environment)
    failure = ThemeColor.failure.resolve(in: environment)
  }

  var titleFont: NativeFont { .systemFont(ofSize: textSize, weight: bold ? .semibold : .regular) }
  var detailFont: NativeFont {
    .systemFont(ofSize: detailSize, weight: bold ? .semibold : .regular)
  }
  var titleHeight: CGFloat { ceil(titleFont.lineHeight) }
  var detailHeight: CGFloat { ceil(detailFont.lineHeight) }
  var iconSize: CGFloat { max(Theme.Control.icon, textSize) }
  var target: CGFloat {
    #if os(macOS)
      max(20, textSize + 6)
    #else
      max(Theme.Control.target, textSize + 6)
    #endif
  }
  var height: CGFloat { max(target, titleHeight + 2 * detailHeight + 2 * Theme.Spacing.extraSmall) }
  var stripHeight: CGFloat { height + 2 * Theme.Spacing.tiny }

  func width(of file: DraftAttachment, retry: Bool, remove: Bool) -> CGFloat {
    let status: String
    if case .uploading = file.state {
      status = "Uploading 100%"
    } else {
      status = file.statusText(locale: locale)
    }
    let titleWidth = file.title.size(withAttributes: [.font: titleFont]).width
    let statusWidth = status.size(withAttributes: [.font: detailFont]).width
    let actionCount = (retry ? 1 : 0) + (remove ? 1 : 0)
    return 2 * Theme.Spacing.small + iconSize + Theme.Spacing.extraSmall
      + min(200 * max(1, textSize / 13), ceil(max(titleWidth, statusWidth)))
      + CGFloat(actionCount) * (target + Theme.Spacing.tiny)
  }
}

/// The controls keep their identity while a visible file changes upload state.
final class DraftAttachmentChip: NativeLayoutView {
  private(set) var file: DraftAttachment?
  private var style: DraftAttachmentStyle?
  var invoke: ((Bool) -> Void)?
  private let icon = DraftAttachmentIcon(frame: .zero)
  private let name = NativeLabel("", lines: 1)
  private let status = NativeLabel("", lines: 2)
  private let retry = ContentButton(frame: .zero)
  private let remove = ContentButton(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    name.lineBreakMode = .byTruncatingMiddle
    status.lineBreakMode = .byTruncatingTail
    setAccessibilityGroup()
    for button in [retry, remove] {
      let selector = button === retry ? #selector(retryFile) : #selector(removeFile)
      let symbol = button === retry ? "arrow.clockwise" : "xmark.circle.fill"
      #if os(macOS)
        button.configureAccessibility(role: .button, isElement: true)
        button.cell?.setAccessibilityElement(false)
        button.title = ""
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.target = self
        button.action = selector
      #else
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.addTarget(self, action: selector, for: .primaryActionTriggered)
      #endif
    }
    for child in [icon, name, status, retry, remove] as [NativeView] { addSubview(child) }
  }

  @objc private func retryFile() { invoke?(true) }
  @objc private func removeFile() { invoke?(false) }

  func apply(
    _ next: DraftAttachment, style nextStyle: DraftAttachmentStyle, retry canRetry: Bool,
    remove canRemove: Bool
  ) {
    guard
      file != next || style != nextStyle || retry.isHidden == canRetry
        || remove.isHidden == canRemove
    else { return }
    let identityChanged = file?.id != next.id
    let geometryChanged =
      style != nextStyle || retry.isHidden == canRetry || remove.isHidden == canRemove
      || file?.state.failureMessage != next.state.failureMessage
    file = next
    style = nextStyle
    let failure = next.state.failureMessage != nil
    let ink = nextStyle.foreground
    let secondary = nextStyle.secondary
    let warning = nextStyle.failure
    name.font = nextStyle.titleFont
    status.font = nextStyle.detailFont
    name.textColor = ink
    status.textColor = failure ? warning : secondary
    retry.isHidden = !canRetry
    remove.isHidden = !canRemove
    retry.isEnabled = nextStyle.enabled
    remove.isEnabled = nextStyle.enabled
    updateLabels(
      next, detail: next.statusText(locale: nextStyle.locale), style: nextStyle,
      identityChanged: identityChanged)
    let border =
      failure && !nextStyle.highContrast
      ? warning.withAlphaComponent(0.4) : nextStyle.border
    retry.setButtonTint(ink)
    remove.setButtonTint(secondary)
    setSurface(
      background: nextStyle.surface, border: border,
      borderWidth: nextStyle.highContrast ? 1.5 : 0.5, cornerRadius: Theme.Radius.medium,
      continuous: false)
    if geometryChanged { requestLayout() }
    icon.update(next, tint: failure ? warning : secondary, reduceMotion: nextStyle.reduceMotion)
  }

  private func updateLabels(
    _ next: DraftAttachment, detail: String, style nextStyle: DraftAttachmentStyle,
    identityChanged: Bool
  ) {
    let label = "Retry \(next.title)"
    let alignment: NSTextAlignment = nextStyle.rtl ? .right : .left
    name.align(alignment)
    status.align(alignment)
    name.value = next.title
    status.value = detail
    status.configureAccessibility(
      label: next.state.failureMessage == nil ? detail : "Failed, \(detail)")
    setToolTip("\(next.title)\n\(detail)")
    retry.setToolTip(label)
    remove.setToolTip(next.removalLabel)
    retry.configureAccessibility(label: label)
    remove.configureAccessibility(label: next.removalLabel)
    if identityChanged {
      retry.cancelActivePress()
      remove.cancelActivePress()
      identify("draft-attachment-\(next.id)")
      retry.identify("draft-attachment-retry-\(next.id)")
      remove.identify("draft-attachment-remove-\(next.id)")
    }
  }

  override func arrange(in rect: CGRect) {
    guard let style else { return }
    let side = Theme.Spacing.small
    var trailing = rect.width - side
    func frame(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: style.rtl ? rect.width - leading - width : leading, y: top, width: width, height: height)
    }
    for button in [remove, retry] where !button.isHidden {
      trailing -= style.target
      button.place(
        in: frame(trailing, (rect.height - style.target) / 2, style.target, style.target))
      trailing -= Theme.Spacing.tiny
    }
    let iconSize = min(style.iconSize, max(0, trailing - side))
    icon.place(in: frame(side, (rect.height - iconSize) / 2, iconSize, iconSize))
    let textLeading = side + iconSize + Theme.Spacing.extraSmall
    let width = max(0, trailing - textLeading)
    let detailHeight = style.detailHeight * (file?.state.failureMessage == nil ? 1 : 2)
    let top = floor((rect.height - style.titleHeight - detailHeight) / 2)
    name.place(in: frame(textLeading, top, width, style.titleHeight))
    status.place(in: frame(textLeading, top + style.titleHeight, width, detailHeight))
  }
}

final class DraftAttachmentIcon: NativeLayoutView {
  private let ring = CAShapeLayer()
  private let image = NativeIcon()
  private var spinner: NativeSpinner?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    composerLayer?.addSublayer(ring)
    image.hideControlCellAccessibility()
    ring.fillColor = nil
    ring.lineWidth = 2
    ring.lineCap = .round
    addSubview(image)
  }

  func update(_ file: DraftAttachment, tint: NativeColor, reduceMotion: Bool) {
    let symbol: String?
    var fraction: Double?
    var spins = false
    switch file.state {
    case .ready, .uploaded: symbol = file.kind == .image ? "photo" : "doc"
    case .failed, .uncertain: symbol = "exclamationmark.triangle.fill"
    case .uploading(let progress):
      fraction = progress
      spins = progress == nil && !reduceMotion
      symbol = progress == nil && reduceMotion ? "arrow.up.circle" : nil
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    ring.isHidden = fraction == nil
    ring.strokeColor = tint.cgColor
    ring.strokeEnd = CGFloat(min(1, max(0, fraction ?? 0)))
    CATransaction.commit()
    image.show(symbol: symbol, tintColor: tint)
    if spins, spinner == nil {
      let progress = NativeSpinner(size: .small)
      progress.configureAccessibility(isElement: false)
      addSubview(progress)
      spinner = progress
      requestLayout()
    } else if !spins {
      spinner?.removeFromSuperview()
      spinner = nil
    }
  }

  override func arrange(in rect: CGRect) {
    image.place(in: rect)
    spinner?.place(in: rect)
    let path = CGMutablePath()
    path.addArc(
      center: CGPoint(x: rect.midX, y: rect.midY),
      radius: max(0, min(rect.width, rect.height) / 2 - 1),
      startAngle: -.pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
    ring.path = path
  }
}

struct DraftAttachmentStrip: NativeControlConfiguration {
  let attachments: [DraftAttachment]
  let remove: ((DraftAttachment) -> Void)?
  var retry: ((DraftAttachment) -> Void)?

  typealias Coordinator = Void
  typealias Control = DraftAttachmentStripView

  func makeControl(context: Context) -> DraftAttachmentStripView {
    DraftAttachmentStripView(frame: .zero)
  }

  func refresh(_ view: DraftAttachmentStripView, context: Context) {
    view.update(self, environment: context.environment)
  }

  func measure(
    _ proposal: ControlSizeLimit, control view: DraftAttachmentStripView, context: Context
  ) -> CGSize? {
    CGSize(width: proposal.width ?? view.bounds.width, height: view.stripHeight)
  }
}

extension DraftAttachment {
  var canRetry: Bool {
    if case .failed = state { return true }
    return false
  }

  var removalLabel: String {
    if case .uploading = state { return "Cancel upload of \(title)" }
    return "Remove \(title)"
  }

  func statusText(locale: Locale) -> String {
    switch state {
    case .failed(let message), .uncertain(let message): return message
    case .uploading(let progress):
      guard let progress else { return "Uploading" }
      return
        "Uploading \(progress.formatted(.percent.precision(.fractionLength(0)).locale(locale)))"
    case .uploaded: return "Uploaded"
    case .ready:
      return byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        ?? "Ready"
    }
  }

  /// A progress tick doesn't change the space the longest percentage needs.
  func hasSameWidth(as other: Self) -> Bool {
    guard title == other.title, canRetry == other.canRetry else { return false }
    if case .uploading = state, case .uploading = other.state { return true }
    return state == other.state && byteCount == other.byteCount
  }
}

/// Retains visible attachment chips in place while upload progress or actions change.
final class DraftAttachmentStripView: NativeLayoutView {
  private let row = Row(frame: .zero)
  private let pane: NativeScrollPane
  private var items: DraftAttachmentItems?

  var stripHeight: CGFloat { items?.style.stripHeight ?? 44 }

  override init(frame: CGRect) {
    pane = NativeScrollPane(content: row, axis: .horizontal)
    super.init(frame: frame)
    pane.hideHorizontalScroller()
    addSubview(pane)
  }

  func update(_ next: DraftAttachmentStrip, environment: NativeViewContext) {
    let model = items ?? DraftAttachmentItems(next, environment: environment)
    items = model
    let layoutChanged = model.update(next, environment: environment)
    row.sync(with: model, layoutChanged: layoutChanged)
    if layoutChanged { invalidateMeasurement() }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? pane.preferredSize(in: limit).width, height: stripHeight)
  }

  override func arrange(in rect: CGRect) {
    row.viewportWidth = rect.width
    pane.place(in: rect)
  }

  private final class Row: NativeLayoutView {
    private var chips: [String: DraftAttachmentChip] = [:]
    private var items: DraftAttachmentItems?
    var viewportWidth: CGFloat = 0 {
      didSet { if oldValue != viewportWidth { invalidateMeasurement() } }
    }

    func sync(with model: DraftAttachmentItems, layoutChanged: Bool) {
      items = model
      let active = Set(model.ids)
      for (id, chip) in chips where !active.contains(id) {
        chip.removeFromSuperview()
        chips[id] = nil
      }
      for id in model.ids {
        let chip = chips[id] ?? DraftAttachmentChip(frame: .zero)
        if chips[id] == nil {
          chips[id] = chip
          addSubview(chip)
        }
        model.configure(chip, id: id)
      }
      if layoutChanged { invalidateMeasurement() } else { requestLayout() }
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      guard let items else { return .zero }
      let inset = Theme.Spacing.tiny
      let viewport = viewportWidth > 0 ? viewportWidth : (limit.width ?? .greatestFiniteMagnitude)
      var total = 2 * inset
      for index in items.ids.indices {
        if index > 0 { total += Theme.Spacing.small }
        total += items.width(at: index, viewport: viewport)
      }
      return CGSize(width: total, height: items.style.stripHeight)
    }

    override func arrange(in rect: CGRect) {
      guard let items else { return }
      let inset = Theme.Spacing.tiny
      let viewport = viewportWidth > 0 ? viewportWidth : rect.width
      let chipHeight = max(1, min(items.style.height, rect.height - 2 * inset))
      let rtl = items.style.rtl
      var cursor = inset
      for (index, id) in items.ids.enumerated() {
        let width = items.width(at: index, viewport: viewport)
        let originX = rtl ? rect.width - cursor - width : cursor
        chips[id]?.place(x: originX, y: inset, width: width, height: chipHeight)
        cursor += width + Theme.Spacing.small
      }
    }
  }
}

/// Updates visible faces in place and resolves presses against the latest draft.
@MainActor
final class DraftAttachmentItems: NSObject {
  private(set) var strip: DraftAttachmentStrip
  private(set) var style: DraftAttachmentStyle
  private(set) var ids: [String] = []
  private var files: [String: DraftAttachment] = [:]
  private var widths: [String: CGFloat] = [:]

  init(_ strip: DraftAttachmentStrip, environment: NativeViewContext) {
    self.strip = strip
    style = DraftAttachmentStyle(environment)
  }

  func update(_ next: DraftAttachmentStrip, environment: NativeViewContext) -> Bool {
    let nextStyle = DraftAttachmentStyle(environment)
    let metricsChanged =
      style.textSize != nextStyle.textSize || style.bold != nextStyle.bold
      || style.locale != nextStyle.locale || (strip.retry == nil) != (next.retry == nil)
      || (strip.remove == nil) != (next.remove == nil)
    if metricsChanged { widths.removeAll(keepingCapacity: true) }
    let filesChanged = ids.isEmpty || strip.attachments != next.attachments
    strip = next
    style = nextStyle
    guard filesChanged else { return metricsChanged }
    var ids: [String] = []
    var layoutChanged = metricsChanged
    for file in next.attachments {
      ids.append(file.id)
      if let previous = files[file.id] {
        if previous == file { continue }
        if !file.hasSameWidth(as: previous) {
          widths[file.id] = nil
          layoutChanged = true
        }
      }
      files[file.id] = file
    }
    if self.ids != ids {
      let removed = Set(self.ids).subtracting(ids)
      for id in removed {
        files[id] = nil
        widths[id] = nil
      }
      self.ids = ids
      layoutChanged = true
    }
    return layoutChanged
  }

  func configure(_ chip: DraftAttachmentChip, id: String) {
    guard let file = files[id] else { return }
    chip.apply(
      file, style: style, retry: strip.retry != nil && file.canRetry, remove: strip.remove != nil)
    chip.invoke = { [weak self] retry in
      guard let self, style.enabled, let live = files[id] else { return }
      if retry {
        if live.canRetry { strip.retry?(live) }
      } else {
        strip.remove?(live)
      }
    }
  }

  func width(at index: Int, viewport: CGFloat) -> CGFloat {
    guard ids.indices.contains(index), let file = files[ids[index]] else { return 1 }
    let width: CGFloat
    if let measured = widths[file.id] {
      width = measured
    } else {
      width = style.width(
        of: file, retry: strip.retry != nil && file.canRetry, remove: strip.remove != nil)
      widths[file.id] = width
    }
    return max(1, min(width, viewport - 2 * Theme.Spacing.tiny))
  }
}
