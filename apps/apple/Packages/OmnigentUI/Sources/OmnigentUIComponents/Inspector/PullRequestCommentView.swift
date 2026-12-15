import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The shared comment row. The native activity face and selectable prose share one measurement pass.
final class PullRequestCommentView: ActivityPlatformView {
  private let environment = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private let face = PullRequestActivityFace(frame: .zero)
  private lazy var prose = TranscriptSecondaryProse(
    environment: environment, usesSecondaryColor: false
  ) { [weak self] in self?.palette }
  private var id: String?
  private var body: String?
  private var measuredWidth: CGFloat?
  private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  #if os(macOS)
    private var blockStyle: TranscriptTableTextStyle?
    private var blocks: MacSentMessageBody?
    var readsBlockEnvironment: Bool { blockStyle != nil }
    var heightChanged: (() -> Void)?
    override var isFlipped: Bool { true }
  #endif
  private let supplementary = NativeSlot(frame: .zero)

  init(in parent: ActivityPlatformView) {
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      let vertical: CGFloat = 0
    #else
      shouldGroupAccessibilityChildren = true
      let vertical = Theme.Spacing.extraSmall
    #endif
    translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(self)
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      topAnchor.constraint(equalTo: parent.topAnchor, constant: vertical),
      bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -vertical),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ row: PullRequestActivityFeed.Row, feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    display(
      (row.id, feed.commentCard(for: row)), feed: feed, style: style, values: values,
      cellWidth: cellWidth)
  }

  func display(
    _ content: (id: String, card: PullRequestCommentCard?), feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    let (id, card) = content
    if self.id != id { closeBody() }
    self.id = id
    measuredWidth = cellWidth
    environment.values = values
    if let card, values.markdownOutputRendering == .rich {
      updatePalette(values)
      body = card.comment.body
      face.show(
        .init(comment: card.comment, hue: card.hue), provider: feed.provider, style: style,
        open: feed.open)
      if !subviews.contains(face) { addSubview(face) }
      if let bottom = place(cellWidth: cellWidth) {
        surface(values)
        setSupplementary(card.tools, top: bottom, inset: Theme.Spacing.small)
        return
      }
    }
    body = nil
    closeBody()
    face.removeFromSuperview()
    surface(nil)
    setSupplementary(card?.makeView(in: values) ?? feed.notes, top: 0, inset: 0)
  }

  func measure(_ cellWidth: CGFloat) {
    guard measuredWidth != cellWidth else { return }
    if body == nil {
      measuredWidth = cellWidth
      updateHeight(0, inset: 0)
      return
    }
    guard let bottom = place(cellWidth: cellWidth) else { return }
    updateHeight(bottom, inset: Theme.Spacing.small)
  }

  private func place(cellWidth: CGFloat) -> CGFloat? {
    guard let body else { return nil }
    let inset = Theme.Spacing.small
    let width = max(1, cellWidth - 2 * (Theme.Spacing.medium + inset))
    guard let layout = face.layout(for: width) else { return nil }
    face.frame = CGRect(origin: CGPoint(x: inset, y: inset), size: layout.size)
    let origin = CGPoint(x: inset, y: face.frame.maxY + Theme.Spacing.extraSmall)
    measuredWidth = cellWidth
    if let height = prose.show(body, streaming: false, in: self, at: origin, width: width) {
      #if os(macOS)
        closeBlocks()
        blockStyle = nil
      #endif
      return origin.y + height
    }
    #if os(macOS)
      return placeBlocks(body, at: origin, width: width)
    #else
      return nil
    #endif
  }

  private func closeBody() {
    prose.close()
    #if os(macOS)
      closeBlocks()
    #endif
  }

  private func updatePalette(_ values: NativeViewContext) {
    var reading = values
    var bodySize = CGFloat(values.transcriptAppearance.chatFontSize)
    #if os(iOS)
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      bodySize *=
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100
    #endif
    reading.typeRamp = TypeRamp(body: bodySize, usesCompactLeading: values.hasDeviceHinge)
    let style = MessageTextStyle(environment: reading, code: MessageCodeFont())
    if palette?.style != style { palette = MessageTextPalette(style) }
  }

  private func surface(_ values: NativeViewContext?) {
    #if os(macOS)
      guard let surface = layer else { return }
    #else
      let surface = layer
    #endif
    surface.cornerCurve = .continuous
    surface.cornerRadius = Theme.Radius.small
    surface.borderColor = values.map { ThemeColor.border.resolve(in: $0).cgColor }
    surface.borderWidth = values.map { $0.colorSchemeContrast == .increased ? 1.5 : 0.5 } ?? 0
    surface.backgroundColor = values.map {
      ThemeColor.surface.resolve(in: $0).cgColor
    }
  }

  private func setSupplementary(_ content: NativeView?, top: CGFloat, inset: CGFloat) {
    supplementary.sizeDidChange = nil
    supplementary.content = content
    if content != nil {
      if !subviews.contains(supplementary) { addSubview(supplementary) }
    } else {
      supplementary.removeFromSuperview()
    }
    updateHeight(top, inset: inset)
  }

  private func updateHeight(_ bottom: CGFloat, inset: CGFloat) {
    var height = bottom + inset
    if supplementary.content != nil, let measuredWidth {
      let width = max(1, measuredWidth - 2 * (Theme.Spacing.medium + inset))
      let top = bottom + (inset == 0 ? 0 : Theme.Spacing.extraSmall)
      let rows = ceil(supplementary.preferredSize(in: .init(width: width)).height)
      supplementary.place(in: CGRect(x: inset, y: top, width: width, height: rows))
      height = top + rows + inset
      supplementary.sizeDidChange = { [weak self] in
        guard let self else { return }
        let previous = self.measuredHeight.constant
        self.updateHeight(bottom, inset: inset)
        guard previous != self.measuredHeight.constant else { return }
        #if os(macOS)
          self.heightChanged?()
        #else
          self.invalidateIntrinsicContentSize()
        #endif
      }
    }
    if measuredHeight.constant != height { measuredHeight.constant = height }
    if !measuredHeight.isActive { measuredHeight.isActive = true }
  }
}

#if os(macOS)
  extension PullRequestCommentView {
    /// Keep the author and provider tools in place around selectable code, quotes and grids.
    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      let style = blockStyle ?? TranscriptTableTextStyle(environment: environment)
      blockStyle = style
      style.refresh()
      guard let split = MacSentMessageBody.split(for: source, style: style),
        !split.pieces.isEmpty
      else { return nil }
      let view = blocks ?? MacSentMessageBody(frame: .zero)
      if blocks == nil {
        blocks = view
        view.sizeChanged = { [weak self] in self?.resizeBlocks() }
        addSubview(view)
      }
      view.show(source, pieces: split.pieces, style: style, width: width)
      let size = CGSize(width: width, height: view.fit(width: width))
      view.frame = CGRect(origin: origin, size: size)
      return view.frame.maxY
    }

    private func resizeBlocks() {
      guard let blocks else { return }
      let height = blocks.fit(width: blocks.frame.width)
      guard height != blocks.frame.height else { return }
      blocks.frame.size.height = height
      updateHeight(blocks.frame.maxY, inset: Theme.Spacing.small)
      heightChanged?()
    }

    private func closeBlocks() {
      blocks?.close()
      blocks?.removeFromSuperview()
      blocks = nil
    }
  }
#endif
