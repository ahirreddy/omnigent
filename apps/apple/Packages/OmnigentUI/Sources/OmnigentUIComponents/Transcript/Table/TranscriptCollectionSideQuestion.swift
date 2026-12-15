import OmnigentPlatform

#if os(iOS)
  import Observation
  import UIKit

  extension TranscriptTableRow {
    var sideQuestion: Row? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        row.activity?.kind == .sidechat
      else { return nil }
      return row
    }
  }

  /// Side questions stay visible between folds. Only rich embeds need a hosted answer.
  final class TranscriptCollectionSideQuestion: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let card = UIView()
    private let stripe = UIView()
    private let symbol = UIImageView()
    private let title = UILabel()
    private let openTab = TouchPrimaryActionButton(type: .system)
    private let question = UITextView(usingTextLayoutManager: true)
    private let summary = UILabel()
    private let prose: TranscriptSecondaryProse
    private let rich = TranscriptCollectionHostedContent()
    private let environment: TranscriptCollectionRowEnvironment
    private var richSource: String?
    private var richWidth: CGFloat = 0
    private var row: Row?
    private var styleSerial = -1
    private var watch: Task<Void, Never>?
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .text(.activity) }
    var rowView: UIView { self }
    var sizeChanged: ((TranscriptCollectionSideQuestion) -> Void)?
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    var flashFrame: CGRect {
      card.frame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      environment = TranscriptCollectionRowEnvironment(style.environment)
      prose = TranscriptSecondaryProse(environment: style.environment, usesSecondaryColor: false) {
        guard style.isEnabled, style.environment.unobservedValues?.markdownOutputRendering == .rich
        else { return nil }
        return style.palette
      }
      super.init(frame: .zero)
      accessibilityContainerType = .semanticGroup
      card.layer.cornerRadius = Theme.Radius.medium
      card.layer.cornerCurve = .continuous
      card.clipsToBounds = true
      symbol.contentMode = .scaleAspectFit
      symbol.tintColor = .secondaryLabel
      symbol.isAccessibilityElement = false
      for label in [title, summary] {
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
      }
      openTab.setImage(UIImage(systemName: "rectangle.portrait.and.arrow.right"), for: .normal)
      openTab.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
      openTab.isPointerInteractionEnabled = true
      question.isEditable = false
      question.isSelectable = true
      question.isScrollEnabled = false
      question.backgroundColor = .clear
      question.textContainerInset = .zero
      question.textContainer.lineFragmentPadding = 0
      addSubview(card)
      for view in [stripe, symbol, title, openTab, question, summary] { card.addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ item: TranscriptTableRow, version: Int, width: CGFloat) {
      guard let row = item.sideQuestion, let activity = row.activity else { return }
      environment.prepare()
      let next = TranscriptTableShown(id: item.id, version: version, width: width)
      let values = style.environment.unobservedValues ?? NativeViewContext()
      let canOpen = values.conversationActions.openSideChat != nil
      let changed = shown?.id != item.id || shown?.version != version
      let refresh = changed || styleSerial != style.serial || openTab.isHidden == canOpen
      guard refresh || shown?.width != width else { return }
      if shown?.id != next.id {
        openTab.cancelTracking(with: nil)
        question.selectedRange = NSRange(location: 0, length: 0)
        prose.close()
        closeRichAnswer()
      }
      self.row = row
      shown = next
      styleSerial = style.serial
      if refresh { configure(in: values, canOpen: canOpen) }
      if changed {
        accessibilityIdentifier = "sidechat-\(row.id)"
        let prompt = activity.detail("question")
        question.isHidden = prompt == nil
        if question.text != prompt { question.text = prompt }
        summary.isHidden = activity.detail("answer") != nil || activity.summary.isEmpty
        summary.text = summary.isHidden ? nil : activity.summary
      }
      place()
      showFlash(values.transcriptFocus?.flashedRowID)
    }

    private func configure(in values: NativeViewContext, canOpen: Bool) {
      guard let row else { return }
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      title.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      title.text = String(localized: "Side question", locale: values.locale)
      symbol.image = UIImage(
        systemName: ActivityKind.sidechat.systemImage,
        withConfiguration: UIImage.SymbolConfiguration(font: title.font))
      summary.font = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
      let font = UIFont.systemFont(ofSize: summary.font.pointSize, weight: .medium)
      if question.font != font { question.font = font }
      if question.textColor != .label { question.textColor = .label }
      let rtl = values.layoutDirection == .rightToLeft
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      title.textAlignment = rtl ? .right : .left
      summary.textAlignment = title.textAlignment
      if question.textAlignment != title.textAlignment {
        question.textAlignment = title.textAlignment
      }
      openTab.isHidden = !canOpen
      openTab.isEnabled = canOpen && values.isEnabled
      openTab.accessibilityIdentifier = "sidechat-open-tab-\(row.id)"
      openTab.accessibilityLabel = String(localized: "Open in Tab", locale: values.locale)
      openTab.toolTip = String(
        localized: "Open this side question in its own tab", locale: values.locale)
      openTab.accessibilityHint = openTab.toolTip
      card.backgroundColor = ThemeColor.surface.resolve(in: values)
      stripe.backgroundColor = ThemeColor.border.resolve(in: values)
      card.layer.borderColor = stripe.backgroundColor?.cgColor
      card.layer.borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
    }

    @objc private func open() {
      guard openTab.isEnabled, let row, let values = style.environment.unobservedValues,
        values.isEnabled
      else { return }
      values.conversationActions.openSideChat?(row)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      environment.setMounted(window != nil)
      watch?.cancel()
      watch = nil
      guard window != nil else { return }
      let source = style.environment
      watch = Task { [weak self] in
        let availability = Observations { source.values?.conversationActions.openSideChat != nil }
        for await canOpen in availability {
          guard !Task.isCancelled, let self else { return }
          guard openTab.isHidden == canOpen, let values = source.unobservedValues else { continue }
          configure(in: values, canOpen: canOpen)
          resized()
        }
      }
    }

    func idealHeight(at width: CGFloat) -> CGFloat { ceil(card.frame.height + Theme.Spacing.row) }
    func didLeaveScreen() { endFlash() }

    private func resized() {
      let previous = card.frame.height
      place()
      if card.frame.height != previous { sizeChanged?(self) }
    }

    private func place() {
      guard let shown else { return }
      let metrics = style.metrics(width: shown.width)
      let width = metrics.columnWidth
      let rtl = style.layoutDirection == .rightToLeft
      let inset = min(Theme.Spacing.medium, width / 5)
      let inner = width - 2 * inset
      let gap = min(Theme.Spacing.small, inner / 8)
      let icon = min(symbol.intrinsicContentSize.width, inner / 5)
      let action = openTab.isHidden ? 0 : min(Theme.Control.target, inner / 3)
      let available = max(0, inner - icon - gap - action)
      let size = title.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
      let header = ceil(max(size.height, symbol.intrinsicContentSize.height, action))
      symbol.frame = CGRect(
        x: rtl ? width - inset - icon : inset, y: inset, width: icon, height: header)
      title.frame = CGRect(
        x: inset + (rtl ? action : icon + gap), y: inset, width: available, height: header)
      openTab.frame = CGRect(
        x: rtl ? inset : width - inset - action, y: inset, width: action, height: header)
      var bottom = inset + header
      for view in [question, summary] as [UIView] where !view.isHidden {
        let size = view.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude))
        view.frame = CGRect(
          x: inset, y: bottom + Theme.Spacing.small, width: inner, height: ceil(size.height))
        bottom = view.frame.maxY
      }
      let origin = CGPoint(x: inset, y: bottom + Theme.Spacing.small)
      if let answer = placeAnswer(at: origin, width: inner) { bottom = origin.y + answer }
      let height = ceil(bottom + inset)
      card.frame = CGRect(x: metrics.columnX, y: 0, width: width, height: height)
      stripe.frame = CGRect(
        x: rtl ? max(0, width - 3) : 0, y: 0, width: min(3, width), height: height)
      flashView?.frame = flashFrame
    }

    private func placeAnswer(at origin: CGPoint, width: CGFloat) -> CGFloat? {
      guard let source = row?.activity?.detail("answer") else {
        prose.close()
        closeRichAnswer()
        return nil
      }
      if let height = prose.show(source, streaming: false, in: card, at: origin, width: width) {
        closeRichAnswer()
        return height
      }
      if richSource != source || richWidth != width {
        richSource = source
        richWidth = width
        let answer = RichAnswer(source: source, width: width, environment: environment)
        rich.show(answer, in: card) { [weak self] in self?.resized() }
      }
      rich.place(at: origin, width: width)
      return rich.height
    }

    private func closeRichAnswer() {
      guard richSource != nil else { return }
      rich.close()
      richSource = nil
    }

    private struct RichAnswer: TranscriptTablePieceContent {
      let source: String
      let width: CGFloat
      let environment: TranscriptCollectionRowEnvironment

      func makeView(reusing previous: NativeView?) -> NativeView {
        let context = environment.values ?? NativeViewContext()
        return MarkdownView(source).reusing(previous, in: context)
      }
    }
  }
#endif
