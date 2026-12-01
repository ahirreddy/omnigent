#if os(iOS)
  import Observation
  import SwiftUI
  import UIKit

  /// The settled answer's elapsed time, message actions and timestamp beneath its selectable text.
  final class TranscriptCollectionAnswerFooter: UIView {
    private let style: TranscriptCollectionTextStyle
    private let worked = UILabel()
    private let finished = UIToolTipInteraction()
    private let timestamp = UILabel()
    private var buttons: [MessageActionItem.Kind: AnswerActionButton] = [:]
    private var row: Row?
    private var decoration = MessageDecoration()
    private var columnWidth: CGFloat = 0
    private var observing = false
    var sizeChanged: (() -> Void)?

    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for label in [worked, timestamp] {
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        addSubview(label)
      }
      worked.accessibilityIdentifier = "worked-for"
      worked.addInteraction(finished)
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
      if window != nil, row != nil { refreshHeight() }
    }

    private func refreshHeight() {
      if refresh() != bounds.height { sizeChanged?() }
    }

    private func refresh() -> CGFloat {
      guard let row else { return 0 }
      let values: EnvironmentValues?
      if window != nil && !observing {
        observing = true
        values = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            if self.window != nil { self.refreshHeight() }
          }
        }
      } else {
        values = style.environment.values
      }
      guard let values else { return 0 }
      let items =
        decoration.showsActions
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
      let stamp = decoration.timestamp.map { MessageTimestamp.format($0, now: Date()) }
      timestamp.font = style.captionFont
      timestamp.text = decoration.showsActions ? stamp : nil
      timestamp.isHidden = timestamp.text == nil
      if !timestamp.isHidden { controls.append(timestamp) }
      worked.font = style.captionFont
      worked.text = decoration.workedFor.map(TurnElapsed.worked)
      worked.isHidden = worked.text == nil
      finished.defaultToolTip = stamp.map { "Finished \($0)" }
      accessibilityElements = (worked.isHidden ? [] : [worked as UIView]) + controls
      return place(controls, rtl: values.layoutDirection == .rightToLeft)
    }

    /// At full width the controls share the elapsed line. Narrow columns wrap at control boundaries.
    private func place(_ controls: [UIView], rtl: Bool) -> CGFloat {
      let limit = CGSize(width: columnWidth, height: .greatestFiniteMagnitude)
      let target = max(Theme.Control.target, style.captionHeight)
      let gap = Theme.Spacing.medium
      func size(of view: UIView) -> CGSize {
        let size =
          view is UIButton ? CGSize(width: target, height: target) : view.sizeThatFits(limit)
        return CGSize(width: min(columnWidth, ceil(size.width)), height: ceil(size.height))
      }
      func position(_ view: UIView, _ size: CGSize, leading: CGFloat, top: CGFloat) {
        view.frame = CGRect(
          origin: CGPoint(x: rtl ? columnWidth - leading - size.width : leading, y: top), size: size
        )
      }
      let workedSize = worked.isHidden ? .zero : size(of: worked)
      guard !controls.isEmpty else {
        position(worked, workedSize, leading: 0, top: 0)
        return workedSize.height
      }
      let sizes = controls.map { size(of: $0) }
      let controlsWidth =
        sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(controls.count - 1) * gap
      let shareLine = !worked.isHidden && workedSize.width + gap + controlsWidth <= columnWidth
      let lineHeight = max(shareLine ? workedSize.height : 0, sizes.map(\.height).max() ?? 0)
      position(
        worked, workedSize, leading: 0, top: shareLine ? (lineHeight - workedSize.height) / 2 : 0)
      var leading: CGFloat = shareLine ? columnWidth - controlsWidth : 0
      var top: CGFloat = worked.isHidden || shareLine ? 0 : workedSize.height + Theme.Spacing.tiny
      for (control, size) in zip(controls, sizes) {
        if leading > 0, leading + size.width > columnWidth {
          leading = 0
          top += lineHeight + Theme.Spacing.tiny
        }
        position(control, size, leading: leading, top: top + (lineHeight - size.height) / 2)
        leading += size.width + gap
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
#endif
