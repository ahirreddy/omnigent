import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

extension TranscriptTableRow {
  var systemNotice: Activity? {
    guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
      !row.isStreaming, let activity = row.activity, activity.kind == .systemNotice
    else { return nil }
    return activity
  }
}

#if os(iOS)
  import UIKit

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
