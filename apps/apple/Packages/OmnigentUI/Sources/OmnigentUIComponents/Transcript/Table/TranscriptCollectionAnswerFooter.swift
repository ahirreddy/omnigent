#if os(macOS) || os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
#endif

#if os(iOS)
  import Observation
  import UIKit
#endif

#if os(iOS)
  /// Actions and timestamp under a settled answer or a queued prompt.
  final class TranscriptCollectionAnswerFooter: UIView {
    private typealias Inputs = (values: NativeViewContext?, submission: PendingSubmission?)
    private let style: TranscriptCollectionTextStyle
    private let caption = UILabel()
    private let finished = UIToolTipInteraction()
    private let timestamp = UILabel()
    private var buttons: [MessageActionItem.Kind: AnswerActionButton] = [:]
    private var row: Row?
    private var decoration = MessageDecoration()
    private var columnWidth: CGFloat = 0
    private let changes = NativeObservation()
    private var submitButton: TouchPrimaryActionButton?
    var sizeChanged: (() -> Void)?

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for label in [caption, timestamp] {
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        addSubview(label)
      }
      caption.addInteraction(finished)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ row: Row, decoration: MessageDecoration, width: CGFloat) -> CGFloat {
      self.row = row
      self.decoration = decoration
      columnWidth = max(0, width)
      return refresh()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      changes.cancel()
      if window != nil, row != nil, refresh() != bounds.height { sizeChanged?() }
    }

    private func refresh() -> CGFloat {
      guard let row else { return 0 }
      let read: @MainActor () -> Inputs = { [style] in
        let values = style.environment.values
        let submission =
          row.awaitingAgentSince == nil
          ? nil : values?.conversationActions.pendingSubmission?(row.id)
        return (values, submission)
      }
      guard window != nil else { return render(row, read()) }
      // The first measurement belongs to show(). Only later changes invalidate the row.
      var initialHeight: CGFloat?
      changes.start(read) { [weak self] state in
        guard let self else { return }
        let height = render(row, state)
        if initialHeight == nil {
          initialHeight = height
        } else if height != bounds.height {
          sizeChanged?()
        }
      }
      return initialHeight ?? 0
    }

    private func render(_ row: Row, _ state: Inputs) -> CGFloat {
      configureSubmission(state.submission, id: row.id, enabled: state.values?.isEnabled == true)
      guard let values = state.values else { return 0 }
      let showsActions = decoration.showsActions || row.awaitingAgentSince != nil
      let items =
        showsActions
        ? MessageActionItem.items(
          for: row, actions: values.conversationActions, copy: values.copyWithConfirmation)
        : []
      for kind in buttons.keys where !items.contains(where: { $0.kind == kind }) {
        buttons.removeValue(forKey: kind)?.removeFromSuperview()
      }
      var controls: [UIView] = []
      for item in items {
        let button = buttons[item.kind] ?? AnswerActionButton(type: .system)
        if button.superview == nil {
          buttons[item.kind] = button
          addSubview(button)
        }
        button.show(item, font: style.captionFont, enabled: values.isEnabled)
        controls.append(button)
      }
      let stamp = (decoration.timestamp ?? row.awaitingAgentSince).map {
        MessageTimestamp.format($0, now: Date())
      }
      timestamp.font = style.captionFont
      timestamp.text = showsActions ? stamp : nil
      timestamp.isHidden = timestamp.text == nil
      if !timestamp.isHidden { controls.append(timestamp) }
      let rtl = values.layoutDirection == .rightToLeft
      configureCaption(
        for: row, stamp: stamp, rtl: rtl, reason: state.submission?.unavailableReason)
      let heading: [UIView?] = [caption.isHidden ? nil : caption, submitButton]
      accessibilityElements = heading.compactMap { $0 } + controls
      return place(controls, rtl: rtl, pending: row.awaitingAgentSince != nil)
    }

    fileprivate func clearSubmission() {
      submitButton?.removeFromSuperview()
      submitButton = nil
    }

    private func configureSubmission(_ offer: PendingSubmission?, id: String, enabled: Bool) {
      guard let offer else {
        clearSubmission()
        return
      }
      let button = submitButton ?? TouchPrimaryActionButton(type: .system)
      if submitButton == nil {
        submitButton = button
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.titleLabel?.textAlignment = .center
        button.isPointerInteractionEnabled = true
        button.addTarget(self, action: #selector(submit), for: .primaryActionTriggered)
        addSubview(button)
      }
      let identifier = "message-submit-now-\(id)"
      if button.accessibilityIdentifier != identifier { button.cancelTracking(with: nil) }
      let title = offer.title(locale: style.locale)
      button.accessibilityIdentifier = identifier
      button.accessibilityLabel = title
      button.accessibilityHint = offer.unavailableReason
      button.titleLabel?.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      button.setTitle(title, for: .normal)
      button.isEnabled = enabled && offer.isEnabled
    }

    @objc private func submit(_ sender: UIButton) {
      guard sender === submitButton, sender.isEnabled, let row, row.awaitingAgentSince != nil,
        let values = style.environment.unobservedValues, values.isEnabled,
        let offer = values.conversationActions.pendingSubmission?(row.id), offer.isEnabled
      else { return }
      offer.submit()
    }

    private func configureCaption(for row: Row, stamp: String?, rtl: Bool, reason: String?) {
      caption.font = style.captionFont
      if row.awaitingAgentSince != nil {
        caption.text = MessageActionRow.awaitingCaption(locale: style.locale, reason: reason)
        caption.textAlignment = rtl ? .left : .right
        caption.accessibilityIdentifier = "awaiting-agent-\(row.id)"
        finished.defaultToolTip = nil
      } else {
        caption.text = decoration.workedFor.map(TurnElapsed.worked)
        caption.textAlignment = .natural
        caption.accessibilityIdentifier = "worked-for"
        finished.defaultToolTip = stamp.map { "Finished \($0)" }
      }
      caption.isHidden = caption.text == nil
    }

    private func placeSubmission(_ button: UIButton, captionSize: CGSize, rtl: Bool) -> CGFloat {
      let gap = Theme.Spacing.small
      let limit = CGSize(width: columnWidth, height: .greatestFiniteMagnitude)
      let title = button.titleLabel?.sizeThatFits(limit) ?? .zero
      let width = min(columnWidth, max(Theme.Control.target, ceil(title.width)))
      let height = max(Theme.Control.target, ceil(title.height))
      let wraps = captionSize.width + gap + width > columnWidth
      let lineHeight = max(captionSize.height, height)
      let inset = wraps ? 0 : width + gap
      caption.frame = CGRect(
        x: rtl ? inset : columnWidth - inset - captionSize.width,
        y: wraps ? 0 : (lineHeight - captionSize.height) / 2,
        width: captionSize.width, height: captionSize.height)
      button.frame = CGRect(
        x: rtl ? 0 : columnWidth - width,
        y: wraps ? captionSize.height + Theme.Spacing.tiny : (lineHeight - height) / 2,
        width: width, height: height)
      return wraps ? button.frame.maxY : lineHeight
    }

    private func controlSize(_ view: UIView) -> CGSize {
      let limit = CGSize(width: columnWidth, height: .greatestFiniteMagnitude)
      let target = max(Theme.Control.target, style.captionHeight)
      let size =
        view is UIButton ? CGSize(width: target, height: target) : view.sizeThatFits(limit)
      return CGSize(width: min(columnWidth, ceil(size.width)), height: ceil(size.height))
    }

    /// At full width the controls share the elapsed line. Narrow columns wrap at control boundaries.
    private func place(_ controls: [UIView], rtl: Bool, pending: Bool) -> CGFloat {
      let gap = Theme.Spacing.medium
      func position(_ view: UIView, _ size: CGSize, leading: CGFloat, top: CGFloat) {
        view.frame = CGRect(
          origin: CGPoint(x: rtl ? columnWidth - leading - size.width : leading, y: top), size: size
        )
      }
      let captionSize = caption.isHidden ? .zero : controlSize(caption)
      guard !controls.isEmpty else {
        position(caption, captionSize, leading: 0, top: 0)
        return captionSize.height
      }
      let sizes = controls.map { controlSize($0) }
      let controlsWidth =
        sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(controls.count - 1) * gap
      let shareLine =
        !pending && !caption.isHidden && captionSize.width + gap + controlsWidth <= columnWidth
      let lineHeight = max(shareLine ? captionSize.height : 0, sizes.map(\.height).max() ?? 0)
      var top: CGFloat = 0
      if let submitButton {
        top = placeSubmission(submitButton, captionSize: captionSize, rtl: rtl) + Theme.Spacing.tiny
      } else if !caption.isHidden {
        position(
          caption, captionSize, leading: pending ? columnWidth - captionSize.width : 0,
          top: shareLine ? (lineHeight - captionSize.height) / 2 : 0)
        if !shareLine { top = captionSize.height + Theme.Spacing.tiny }
      }
      var start = 0
      while start < controls.count {
        var end = start + 1
        var width = sizes[start].width
        while end < controls.count && width + gap + sizes[end].width <= columnWidth {
          width += gap + sizes[end].width
          end += 1
        }
        var leading = pending || shareLine ? columnWidth - width : 0
        for index in start..<end {
          let size = sizes[index]
          position(
            controls[index], size, leading: leading, top: top + (lineHeight - size.height) / 2)
          leading += size.width + gap
        }
        if end < controls.count { top += lineHeight + Theme.Spacing.tiny }
        start = end
      }
      return top + lineHeight
    }
  }

  private final class AnswerActionButton: UIButton {
    private let tooltip = UIToolTipInteraction()
    private var item: MessageActionItem?
    private var copyReset: Task<Void, Never>?

    override init(frame: CGRect) {
      super.init(frame: frame)
      tintColor = .secondaryLabel
      isPointerInteractionEnabled = true
      addInteraction(tooltip)
      addTarget(self, action: #selector(press), for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: MessageActionItem, font: UIFont, enabled: Bool) {
      let changed = item?.identifier != next.identifier
      if changed {
        copyReset?.cancel()
        copyReset = nil
      }
      item = next
      accessibilityIdentifier = next.identifier
      accessibilityHint = next.unavailableReason
      isEnabled = enabled && next.unavailableReason == nil
      tooltip.defaultToolTip = next.unavailableReason ?? next.title
      setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(font: font), forImageIn: .normal)
      if changed { setCopied(false) }
    }

    @objc private func press() {
      guard isEnabled, let item else { return }
      item.perform()
      guard item.kind == .copy else { return }
      setCopied(true)
      copyReset?.cancel()
      copyReset = Task { [weak self] in
        do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
        self?.setCopied(false)
      }
    }

    private func setCopied(_ copied: Bool) {
      guard let item else { return }
      setImage(UIImage(systemName: copied ? "checkmark" : item.systemImage), for: .normal)
      accessibilityLabel = copied ? String(localized: "Copied") : item.title
    }
  }

  extension TranscriptCollectionTextView {
    func placeMessageFooter(
      _ message: TranscriptTableTextMessage, frames: inout TranscriptCollectionTextFrames
    ) {
      if message.messageStatus != nil || messageStatus != nil {
        var column = frames.content
        if frames.bubble == nil { column.size.height = frames.strip?.maxY ?? frames.run.maxY }
        let extra = placeStatus(message, in: self, column: column)
        frames.worked?.origin.y += extra
        frames.content.size.height += extra
        frames.height = ceil(frames.content.maxY + Theme.Spacing.row)
      }
      if let workedFor = message.decoration.workedFor, let frame = frames.worked {
        let label = workedLabel ?? makeWorkedLabel()
        label.font = style.captionFont
        label.text = TurnElapsed.worked(workedFor)
        label.frame = frame
        label.accessibilityCustomActions = messageAccessibilityActions()
        label.isHidden = false
      } else {
        workedLabel?.isHidden = true
      }
      let awaiting = message.row.awaitingAgentSince != nil
      guard awaiting || (message.role == .answer && message.decoration.showsActions) else {
        clearActionFooter()
        return
      }
      setPromptOpacity(awaiting ? 0.7 : 1)
      let footer = actionFooter ?? TranscriptCollectionAnswerFooter(style: style)
      if actionFooter == nil {
        actionFooter = footer
        footer.sizeChanged = { [weak self] in self?.showAgain() }
      }
      let height = footer.show(
        message.row, decoration: message.decoration, width: frames.content.width)
      let gap = awaiting ? Theme.Spacing.extraSmall : Theme.Spacing.small
      footer.frame = CGRect(
        x: frames.content.minX, y: frames.content.maxY + gap,
        width: frames.content.width, height: height)
      if footer.superview == nil { addSubview(footer) }
      frames.content.size.height = footer.frame.maxY
      frames.height = ceil(frames.content.maxY + Theme.Spacing.row)
    }

    func clearActionFooter() {
      guard let actionFooter else { return }
      actionFooter.clearSubmission()
      actionFooter.removeFromSuperview()
      self.actionFooter = nil
      setPromptOpacity(1)
      accessibilityElements = nil
    }

    private func setPromptOpacity(_ opacity: CGFloat) {
      bubbleView.alpha = opacity
      runView?.alpha = opacity
      prose?.alpha = opacity
      promptButton?.alpha = opacity
      fileCards?.alpha = opacity
      mentionChips?.alpha = opacity
    }

    private func makeWorkedLabel() -> UILabel {
      let label = UILabel()
      label.textColor = .secondaryLabel
      label.accessibilityIdentifier = "worked-for"
      addSubview(label)
      workedLabel = label
      return label
    }
  }
#endif

// MARK: - TranscriptCollectionNoticeView

#if os(iOS) || os(macOS)
  extension TranscriptTableRow {
    var systemNotice: Activity? {
      guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
        !row.isStreaming, let activity = row.activity, activity.kind == .systemNotice
      else { return nil }
      return activity
    }
  }
#endif

#if os(iOS)
  /// A centered runtime notice. Only an open notice needs a selectable text view.
  final class TranscriptCollectionNoticeView: UIView, TranscriptCollectionFlashRow {
    let style: TranscriptCollectionTextStyle
    private let disclosures: TranscriptDisclosures
    private let header = TouchPrimaryActionButton(type: .custom)
    private let symbol = UIImageView()
    private let title = UILabel()
    private let chevron = UIImageView()
    private var detail: UITextView?
    private var body: String?
    private var expanded = false
    private var styleSerial = -1
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.activity) }
    var rowView: UIView { self }
    var sizeChanged: ((TranscriptCollectionNoticeView) -> Void)?
    var flashView: UIView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private(set) var flashFrame = CGRect.zero

    init(style: TranscriptCollectionTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      title.numberOfLines = 0
      title.textColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      chevron.contentMode = .scaleAspectFit
      for view in [symbol, title, chevron] {
        view.isAccessibilityElement = false
        view.tintColor = .secondaryLabel
        header.addSubview(view)
      }
      header.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let open = disclosures.madeChoice(TranscriptMarker.noticeKey(row.id)) == true
      guard shown != next || styleSerial != style.serial || expanded != (open && body != nil)
      else { return }
      if shown?.id != next.id || shown?.version != version || styleSerial != style.serial {
        guard let notice = row.systemNotice else { return }
        if shown?.id != next.id { removeDetail() }
        body = TranscriptMarker.noticeBody(notice)
        configureHeader(notice, id: row.id)
      }
      shown = next
      styleSerial = style.serial
      expanded = open && body != nil
      layoutNotice()
      showFlash(style.environment.unobservedValues?.transcriptFocus?.flashedRowID)
    }

    private var font: UIFont {
      let size = style.environment.unobservedValues?.dynamicTypeSize ?? .large
      return .preferredFont(
        forTextStyle: .callout,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: size.category)
      )
    }

    private func configureHeader(_ notice: Activity, id: String) {
      let font = font
      semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      let text = NSMutableAttributedString(
        string: String(localized: "System:", locale: style.locale),
        attributes: [.font: UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)])
      text.append(NSAttributedString(string: " " + notice.title, attributes: [.font: font]))
      title.attributedText = text
      symbol.image = UIImage(
        systemName: TranscriptMarker.noticeSymbol(notice.status),
        withConfiguration: UIImage.SymbolConfiguration(font: font))
      header.isEnabled = body != nil
      header.isPointerInteractionEnabled = body != nil
      header.isAccessibilityElement = body != nil
      header.accessibilityIdentifier = body == nil ? nil : "system-notice-toggle-\(id)"
      header.accessibilityHint = body == nil ? nil : String(localized: "Shows details")
      header.accessibilityLabel = text.string
      isAccessibilityElement = body == nil
      accessibilityTraits = .staticText
      accessibilityLabel = body == nil ? text.string : nil
      accessibilityIdentifier = "system-notice-\(id)"
    }

    @objc private func toggle() {
      guard let shown, body != nil else { return }
      expanded.toggle()
      disclosures.choice(TranscriptMarker.noticeKey(shown.id)).isExpanded = expanded
      disclosures.changed()
      layoutNotice()
      sizeChanged?(self)
    }

    private func layoutNotice() {
      guard let shown else { return }
      let column = style.metrics(width: shown.width)
      let width = column.columnWidth
      chevron.isHidden = body == nil
      if body != nil {
        chevron.image = UIImage(
          systemName: expanded ? "chevron.down" : "chevron.forward",
          withConfiguration: UIImage.SymbolConfiguration(
            pointSize: style.captionFont.pointSize, weight: .semibold))
        header.accessibilityValue =
          expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      } else {
        header.accessibilityValue = nil
      }
      placeHeader(width: width, origin: column.columnX)
      var bottom = header.frame.maxY
      if expanded, let body {
        let detail = displayDetail(body)
        let height = ceil(
          detail.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        detail.frame = CGRect(
          x: column.columnX, y: bottom + Theme.Spacing.extraSmall, width: width, height: height)
        bottom = detail.frame.maxY
      } else {
        removeDetail()
      }
      flashFrame = CGRect(x: column.columnX, y: 0, width: width, height: bottom)
      flashView?.frame = flashFrame
    }

    private func placeHeader(width: CGFloat, origin: CGFloat) {
      let gap = min(Theme.Spacing.small, width / 8)
      func symbolSize(_ view: UIImageView) -> CGSize {
        guard !view.isHidden, let size = view.image?.size else { return .zero }
        return CGSize(width: min(width / 5, size.width), height: size.height)
      }
      let icon = symbolSize(symbol)
      let arrow = symbolSize(chevron)
      let leading = gap + icon.width + gap
      let trailing = gap + (chevron.isHidden ? 0 : arrow.width + gap)
      let available = max(1, width - leading - trailing)
      let size = title.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
      let textWidth = min(available, ceil(size.width))
      let total = leading + textWidth + trailing
      let height = max(
        body == nil ? 0 : Theme.Control.target,
        ceil(max(icon.height, size.height, arrow.height) + 2 * Theme.Spacing.tiny))
      header.frame = CGRect(x: origin + (width - total) / 2, y: 0, width: total, height: height)
      let rtl = style.layoutDirection == .rightToLeft
      func frame(_ start: CGFloat, _ size: CGSize) -> CGRect {
        CGRect(
          x: rtl ? total - start - size.width : start, y: (height - size.height) / 2,
          width: size.width, height: size.height)
      }
      symbol.frame = frame(gap, icon)
      title.frame = frame(leading, CGSize(width: textWidth, height: ceil(size.height)))
      chevron.frame = frame(total - gap - arrow.width, arrow)
    }

    private func displayDetail(_ body: String) -> UITextView {
      let view = detail ?? UITextView(usingTextLayoutManager: false)
      if detail == nil {
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.maximumNumberOfLines = TranscriptMarker.noticeLineLimit
        view.textContainer.lineBreakMode = .byTruncatingTail
        let horizontal = Theme.Spacing.medium
        let vertical = Theme.Spacing.small
        view.textContainerInset = UIEdgeInsets(
          top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        view.layer.cornerRadius = Theme.Radius.medium
        view.layer.cornerCurve = .continuous
        view.backgroundColor = .quaternarySystemFill
        view.textColor = .secondaryLabel
        addSubview(view)
        detail = view
      }
      let font = font
      if view.font != font { view.font = font }
      if view.text != body { view.text = body }
      return view
    }

    private func removeDetail() {
      detail?.removeFromSuperview()
      detail = nil
    }

    func idealHeight(at width: CGFloat) -> CGFloat { flashFrame.height + Theme.Spacing.row }
    func didLeaveScreen() { endFlash() }
  }
#endif

// MARK: - TranscriptCollectionSideQuestion

#if os(iOS)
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
