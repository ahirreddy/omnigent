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
    #if os(macOS)
      textSize = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      detailSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      textSize = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize
      detailSize = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).pointSize
    #endif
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

  var titleFont: PlatformFont { .systemFont(ofSize: textSize, weight: bold ? .semibold : .regular) }
  var detailFont: PlatformFont {
    .systemFont(ofSize: detailSize, weight: bold ? .semibold : .regular)
  }
  private func lineHeight(_ font: PlatformFont) -> CGFloat {
    ceil(font.ascender - font.descender + font.leading)
  }

  var titleHeight: CGFloat { lineHeight(titleFont) }
  var detailHeight: CGFloat { lineHeight(detailFont) }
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

#if os(macOS)
  typealias DraftChipBase = NSView
#else
  typealias DraftChipBase = UIView
#endif

/// The controls keep their identity while a visible file changes upload state.
final class DraftAttachmentChip: DraftChipBase {
  private(set) var file: DraftAttachment?
  private var style: DraftAttachmentStyle?
  var invoke: ((Bool) -> Void)?
  private let icon = DraftAttachmentIcon(frame: .zero)
  #if os(macOS)
    private let name = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let retry = MacPressButton()
    private let remove = MacPressButton()
    override var isFlipped: Bool { true }
  #else
    private let name = UILabel()
    private let status = UILabel()
    private let retry = UIButton(type: .system)
    private let remove = UIButton(type: .system)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingMiddle
      status.maximumNumberOfLines = 2
    #else
      isAccessibilityElement = false
      name.lineBreakMode = .byTruncatingMiddle
      status.numberOfLines = 2
    #endif
    status.lineBreakMode = .byTruncatingTail
    for button in [retry, remove] {
      let selector = button === retry ? #selector(retryFile) : #selector(removeFile)
      let symbol = button === retry ? "arrow.clockwise" : "xmark.circle.fill"
      #if os(macOS)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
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
    for child in [icon, name, status, retry, remove] as [DraftChipBase] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
    let detail = next.statusText(locale: nextStyle.locale)
    updateLabels(next, detail: detail, style: nextStyle, identityChanged: identityChanged)
    let border =
      failure && !nextStyle.highContrast
      ? warning.withAlphaComponent(0.4) : nextStyle.border
    #if os(macOS)
      retry.contentTintColor = ink
      remove.contentTintColor = secondary
      let surface = layer
      if geometryChanged { needsLayout = true }
    #else
      retry.tintColor = ink
      remove.tintColor = secondary
      let surface: CALayer? = layer
      if geometryChanged { setNeedsLayout() }
    #endif
    surface?.backgroundColor = nextStyle.surface.cgColor
    surface?.borderColor = border.cgColor
    surface?.borderWidth = nextStyle.highContrast ? 1.5 : 0.5
    surface?.cornerRadius = Theme.Radius.medium
    icon.update(next, tint: failure ? warning : secondary, reduceMotion: nextStyle.reduceMotion)
  }

  private func updateLabels(
    _ next: DraftAttachment, detail: String, style nextStyle: DraftAttachmentStyle,
    identityChanged: Bool
  ) {
    let label = "Retry \(next.title)"
    let chipID = "draft-attachment-\(next.id)"
    let retryID = "draft-attachment-retry-\(next.id)"
    let removeID = "draft-attachment-remove-\(next.id)"
    #if os(macOS)
      name.alignment = nextStyle.rtl ? .right : .left
      status.alignment = name.alignment
      name.stringValue = next.title
      status.stringValue = detail
      status.cell?.setAccessibilityLabel(
        next.state.failureMessage == nil ? detail : "Failed, \(detail)")
      toolTip = "\(next.title)\n\(detail)"
      retry.toolTip = label
      remove.toolTip = next.removalLabel
      retry.setAccessibilityLabel(label)
      remove.setAccessibilityLabel(next.removalLabel)
      if identityChanged {
        retry.cancelPress()
        remove.cancelPress()
        setAccessibilityIdentifier(chipID)
        retry.setAccessibilityIdentifier(retryID)
        remove.setAccessibilityIdentifier(removeID)
      }
    #else
      name.textAlignment = nextStyle.rtl ? .right : .left
      status.textAlignment = name.textAlignment
      name.text = next.title
      status.text = detail
      status.accessibilityLabel = next.state.failureMessage == nil ? detail : "Failed, \(detail)"
      retry.accessibilityLabel = label
      remove.accessibilityLabel = next.removalLabel
      if identityChanged {
        accessibilityIdentifier = chipID
        retry.accessibilityIdentifier = retryID
        remove.accessibilityIdentifier = removeID
      }
    #endif
  }

  private func place() {
    guard let style else { return }
    let side = Theme.Spacing.small
    var trailing = bounds.width - side
    func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: style.rtl ? bounds.width - leading - width : leading, y: top, width: width,
        height: height)
    }
    for button in [remove, retry] where !button.isHidden {
      trailing -= style.target
      button.frame = rect(trailing, (bounds.height - style.target) / 2, style.target, style.target)
      trailing -= Theme.Spacing.tiny
    }
    let iconSize = min(style.iconSize, max(0, trailing - side))
    icon.frame = rect(side, (bounds.height - iconSize) / 2, iconSize, iconSize)
    let textLeading = side + iconSize + Theme.Spacing.extraSmall
    let width = max(0, trailing - textLeading)
    let detailHeight = style.detailHeight * (file?.state.failureMessage == nil ? 1 : 2)
    let top = floor((bounds.height - style.titleHeight - detailHeight) / 2)
    name.frame = rect(textLeading, top, width, style.titleHeight)
    status.frame = rect(textLeading, top + style.titleHeight, width, detailHeight)
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      place()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      place()
    }
  #endif
}

final class DraftAttachmentIcon: DraftChipBase {
  private let ring = CAShapeLayer()
  #if os(macOS)
    private let image = NSImageView()
    private var spinner: NSProgressIndicator?
  #else
    private let image = UIImageView()
    private var spinner: UIActivityIndicatorView?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      image.imageScaling = .scaleProportionallyUpOrDown
      layer?.addSublayer(ring)
      setAccessibilityElement(false)
      image.setAccessibilityElement(false)
      image.cell?.setAccessibilityElement(false)
    #else
      isAccessibilityElement = false
      image.contentMode = .scaleAspectFit
      layer.addSublayer(ring)
    #endif
    ring.fillColor = nil
    ring.lineWidth = 2
    ring.lineCap = .round
    addSubview(image)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ file: DraftAttachment, tint: PlatformColor, reduceMotion: Bool) {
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
    #if os(macOS)
      image.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      image.contentTintColor = tint
      if spins && spinner == nil {
        let progress = NSProgressIndicator(frame: bounds)
        progress.style = .spinning
        progress.controlSize = .small
        progress.setAccessibilityElement(false)
        progress.startAnimation(nil)
        addSubview(progress)
        spinner = progress
      }
    #else
      image.image = symbol.flatMap { UIImage(systemName: $0) }
      image.tintColor = tint
      if spins && spinner == nil {
        let progress = UIActivityIndicatorView(style: .medium)
        progress.isAccessibilityElement = false
        addSubview(progress)
        progress.startAnimating()
        spinner = progress
      }
    #endif
    if !spins {
      spinner?.removeFromSuperview()
      spinner = nil
    }
  }

  private func place() {
    image.frame = bounds
    spinner?.frame = bounds
    let path = CGMutablePath()
    path.addArc(
      center: CGPoint(x: bounds.midX, y: bounds.midY),
      radius: max(0, min(bounds.width, bounds.height) / 2 - 1),
      startAngle: -.pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
    ring.path = path
  }
  #if os(macOS)
    override func layout() {
      super.layout()
      place()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      place()
    }
  #endif
}

struct DraftAttachmentStrip {
  let attachments: [DraftAttachment]
  let remove: ((DraftAttachment) -> Void)?
  var retry: ((DraftAttachment) -> Void)?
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

/// Both native collections update visible faces in place and resolve presses against the latest draft.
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

#if os(macOS)
  extension DraftAttachmentStrip: NativeControlConfiguration {
    typealias Coordinator = MacDraftAttachmentSource
    func makeCoordinator() -> MacDraftAttachmentSource { MacDraftAttachmentSource() }

    typealias Control = MacDraftAttachmentScroll
    func makeControl(context: Context) -> MacDraftAttachmentScroll {
      let scroll = MacDraftAttachmentScroll()
      context.coordinator.attach(scroll.collection)
      return scroll
    }
    func refresh(_ scroll: MacDraftAttachmentScroll, context: Context) {
      context.coordinator.update(self, environment: context.environment, in: scroll)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacDraftAttachmentScroll, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? nsView.bounds.width,
        height: context.coordinator.items?.style.stripHeight ?? 44)
    }
  }

  final class MacDraftAttachmentScroll: NSScrollView {
    let collection = NSCollectionView(frame: .zero)
    private var viewport: CGSize = .zero

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      drawsBackground = false
      scrollerStyle = .overlay
      autohidesScrollers = true
      hasVerticalScroller = false
      hasHorizontalScroller = false
      let layout = NSCollectionViewFlowLayout()
      layout.scrollDirection = .horizontal
      layout.minimumLineSpacing = Theme.Spacing.small
      layout.minimumInteritemSpacing = 0
      let inset = Theme.Spacing.tiny
      layout.sectionInset = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
      collection.collectionViewLayout = layout
      collection.backgroundColors = [.clear]
      collection.autoresizingMask = [.height]
      collection.register(
        MacDraftAttachmentItem.self, forItemWithIdentifier: MacDraftAttachmentItem.reuseID)
      documentView = collection
      hasHorizontalScroller = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func tile() {
      super.tile()
      let size = contentView.bounds.size
      if viewport != size {
        viewport = size
        collection.collectionViewLayout?.invalidateLayout()
      }
    }
  }

  final class MacDraftAttachmentItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("draft-file")
    let chip = DraftAttachmentChip(frame: .zero)
    override func loadView() { view = chip }
  }

  final class MacDraftAttachmentSource: NSObject, NSCollectionViewDelegateFlowLayout {
    fileprivate var items: DraftAttachmentItems?
    private typealias Source = NSCollectionViewDiffableDataSource<Int, String>
    private var source: Source?
    private var ordered: [String] = []

    func attach(_ collection: NSCollectionView) {
      collection.delegate = self
      source = Source(collectionView: collection) { [weak self] list, path, id in
        let item = list.makeItem(withIdentifier: MacDraftAttachmentItem.reuseID, for: path)
        if let file = item as? MacDraftAttachmentItem { self?.items?.configure(file.chip, id: id) }
        return item
      }
    }

    func update(
      _ next: DraftAttachmentStrip, environment: NativeViewContext,
      in scroll: MacDraftAttachmentScroll
    ) {
      let model = items ?? DraftAttachmentItems(next, environment: environment)
      items = model
      let layoutChanged = model.update(next, environment: environment)
      let collection = scroll.collection
      if model.ids != ordered {
        ordered = model.ids
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ordered)
        source?.apply(snapshot, animatingDifferences: false)
      }
      if layoutChanged { collection.collectionViewLayout?.invalidateLayout() }
      for case let item as MacDraftAttachmentItem in collection.visibleItems() {
        if let id = item.chip.file?.id { model.configure(item.chip, id: id) }
      }
    }

    func collectionView(
      _ collectionView: NSCollectionView, layout: NSCollectionViewLayout,
      sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
      guard let items else { return .zero }
      let width =
        collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width
      return CGSize(
        width: items.width(at: indexPath.item, viewport: width),
        height: max(
          1, min(items.style.height, collectionView.bounds.height - 2 * Theme.Spacing.tiny)))
    }
  }
#endif

#if os(iOS)
  extension DraftAttachmentStrip: NativeControlConfiguration {
    typealias Coordinator = MobileDraftAttachmentSource
    func makeCoordinator() -> MobileDraftAttachmentSource { MobileDraftAttachmentSource() }

    typealias Control = UICollectionView
    func makeControl(context: Context) -> UICollectionView {
      let layout = DraftAttachmentFlowLayout()
      layout.scrollDirection = .horizontal
      layout.minimumLineSpacing = Theme.Spacing.small
      layout.minimumInteritemSpacing = 0
      let inset = Theme.Spacing.tiny
      layout.sectionInset = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
      let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
      view.backgroundColor = .clear
      view.showsHorizontalScrollIndicator = false
      view.contentInsetAdjustmentBehavior = .never
      view.register(MobileDraftAttachmentCell.self, forCellWithReuseIdentifier: "draft-file")
      context.coordinator.attach(view)
      return view
    }
    func refresh(_ view: UICollectionView, context: Context) {
      context.coordinator.update(self, environment: context.environment, in: view)
    }
    func measure(_ proposal: ControlSizeLimit, control uiView: UICollectionView, context: Context)
      -> CGSize?
    {
      CGSize(
        width: proposal.width ?? uiView.bounds.width,
        height: context.coordinator.items?.style.stripHeight ?? 44)
    }
  }

  private final class DraftAttachmentFlowLayout: UICollectionViewFlowLayout {
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { true }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }
  }

  final class MobileDraftAttachmentCell: UICollectionViewCell {
    let chip = DraftAttachmentChip(frame: .zero)
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(chip)
      chip.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      chip.frame = contentView.bounds
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }

  final class MobileDraftAttachmentSource: NSObject, UICollectionViewDelegateFlowLayout {
    fileprivate var items: DraftAttachmentItems?
    private typealias Source = UICollectionViewDiffableDataSource<Int, String>
    private var source: Source?
    private var ordered: [String] = []

    func attach(_ collection: UICollectionView) {
      collection.delegate = self
      source = Source(collectionView: collection) { [weak self] list, path, id in
        let cell = list.dequeueReusableCell(withReuseIdentifier: "draft-file", for: path)
        if let file = cell as? MobileDraftAttachmentCell {
          self?.items?.configure(file.chip, id: id)
        }
        return cell
      }
    }
    func update(
      _ next: DraftAttachmentStrip, environment: NativeViewContext, in collection: UICollectionView
    ) {
      let model = items ?? DraftAttachmentItems(next, environment: environment)
      items = model
      let layoutChanged = model.update(next, environment: environment)
      if model.ids != ordered {
        ordered = model.ids
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(ordered)
        source?.apply(snapshot, animatingDifferences: false)
      }
      if layoutChanged { collection.collectionViewLayout.invalidateLayout() }
      for case let cell as MobileDraftAttachmentCell in collection.visibleCells {
        if let id = cell.chip.file?.id { model.configure(cell.chip, id: id) }
      }
    }
    func collectionView(
      _ collectionView: UICollectionView, layout: UICollectionViewLayout,
      sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
      guard let items else { return .zero }
      return CGSize(
        width: items.width(at: indexPath.item, viewport: collectionView.bounds.width),
        height: items.style.height)
    }
  }
#endif
