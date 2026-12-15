#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class TranscriptCollectionFileCard: TouchPrimaryActionButton,
    TranscriptCollectionAttachmentCard
  {
    private(set) var file: Attachment?
    private weak var style: TranscriptCollectionTextStyle?
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let help = UIToolTipInteraction()
    private var mirrored = false
    private var nameHeight: CGFloat = 0
    private var detailHeight: CGFloat = 0

    init() {
      super.init(frame: .zero)
      layer.cornerCurve = .continuous
      layer.cornerRadius = Theme.Radius.medium
      clipsToBounds = true
      isAccessibilityElement = true
      icon.contentMode = .scaleAspectFit
      for view in [icon, name, detail] {
        view.isAccessibilityElement = false
        addSubview(view)
      }
      addInteraction(help)
      addAction(UIAction { [weak self] _ in self?.open() }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ attachment: Attachment, metrics: TranscriptCollectionFileMetrics,
      style: TranscriptCollectionTextStyle, environment: NativeViewContext
    ) {
      self.style = style
      let changed = file != attachment
      file = attachment
      if changed {
        name.text = attachment.title
        detail.text = attachment.cardSubtitle
        accessibilityIdentifier = "attachment-\(attachment.id)"
        accessibilityLabel = attachment.cardLabel
        help.defaultToolTip = attachment.reference ?? attachment.title
        accessibilityCustomActions = attachment.copyableReference.map { reference in
          [
            UIAccessibilityCustomAction(
              name: String(localized: "Copy Reference", locale: environment.locale)
            ) { _ in
              Pasteboard.copy(reference)
              return true
            }
          ]
        }
      }
      nameHeight = metrics.nameHeight
      detailHeight = metrics.detailHeight
      name.font = metrics.name
      detail.font = metrics.detail
      icon.image = metrics.icon(for: attachment)
      mirrored = style.layoutDirection == .rightToLeft
      name.textAlignment = mirrored ? .right : .left
      detail.textAlignment = name.textAlignment
      name.textColor = style.palette?.text ?? .label
      detail.textColor = style.palette?.secondary ?? .secondaryLabel
      icon.tintColor = detail.textColor
      backgroundColor = ThemeColor.surface.resolve(in: environment)
      layer.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      layer.borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
      isEnabled =
        environment.isEnabled && style.canOpenAttachments && attachment.copyableReference != nil
      accessibilityHint =
        isEnabled ? String(localized: "Opens a preview", locale: environment.locale) : nil
      alpha = isEnabled ? 1 : 0.5
      setNeedsLayout()
    }

    func showFailure(_ reason: String) {
      help.defaultToolTip = reason
      accessibilityHint = [reason, accessibilityHint].compactMap { $0 }.joined(separator: ". ")
    }

    private func open() {
      guard isEnabled, let file, file.copyableReference != nil else { return }
      style?.environment.values?.conversationActions.openAttachment?(file)
    }

    func retire() {
      file = nil
      style = nil
      isEnabled = false
      accessibilityCustomActions = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let inset = Theme.Spacing.medium
      let size = icon.image?.size ?? .zero
      let iconWidth = min(size.width, max(0, bounds.width - 2 * inset))
      icon.frame = CGRect(
        x: mirrored ? bounds.width - inset - iconWidth : inset,
        y: (bounds.height - size.height) / 2, width: iconWidth, height: size.height)
      let leading = inset + iconWidth + Theme.Spacing.small
      let labelX = mirrored ? inset : leading
      let width = max(0, bounds.width - leading - inset)
      name.frame = CGRect(
        x: labelX, y: Theme.Spacing.small, width: width, height: nameHeight)
      detail.frame = CGRect(
        x: labelX, y: name.frame.maxY, width: width, height: detailHeight)
    }
  }
#endif
