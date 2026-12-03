#if os(iOS)
  import SwiftUI
  import UIKit

  /// One disclosure button. Its command stays on the first line when accessibility text needs
  /// a separate line for the elapsed time and status.
  final class TranscriptCollectionShellHeader: UIView {
    let toggle = TouchPrimaryActionButton(type: .custom)
    let fileButton = TranscriptToolFileButton(frame: .zero)
    private let column = UIStackView()
    private let commandLine = UIStackView()
    private let metadata = UIStackView()
    private let icon = UIImageView()
    private let command = UILabel()
    private let suffix = UILabel()
    private let elapsed = UILabel()
    private let added = UILabel()
    private let removed = UILabel()
    private let status = UIImageView()
    private let chevron = UIImageView()
    private let subtitle = UILabel()
    private var stateLabel = ""
    private(set) var expanded = false

    init() {
      super.init(frame: .zero)
      addSubview(toggle)
      column.axis = .vertical
      column.spacing = Theme.Spacing.tiny
      column.isAccessibilityElement = false
      addSubview(column)
      commandLine.alignment = .center
      commandLine.spacing = Theme.Spacing.extraSmall
      metadata.alignment = .center
      metadata.spacing = Theme.Spacing.small
      for field in [command, suffix, elapsed, added, removed, subtitle] {
        field.lineBreakMode = .byTruncatingTail
        field.textColor = .secondaryLabel
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      command.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      suffix.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      for image in [icon, status, chevron] {
        image.contentMode = .scaleAspectFit
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
      }
      chevron.tintColor = .tertiaryLabel
      for view in [elapsed, added, removed, status] { metadata.addArrangedSubview(view) }
      let spacer = UIView()
      spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
      for view in [icon, command, fileButton, suffix, spacer, metadata, chevron] {
        commandLine.addArrangedSubview(view)
      }
      column.addArrangedSubview(commandLine)
      column.addArrangedSubview(subtitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ presentation: TranscriptShellPresentation, style: TranscriptCollectionTextStyle,
      expanded: Bool
    ) {
      let values = style.environment.values ?? EnvironmentValues()
      let category = UIContentSizeCategory(values.dynamicTypeSize)
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      let fontSize = UIFontMetrics(forTextStyle: .callout).scaledValue(
        for: 12, compatibleWith: traits)
      let code = style.style?.code ?? MessageCodeFont()
      let codeFont = code.font(size: fontSize, weight: code.isHeavier ? .medium : .regular)
      command.font =
        presentation.title.body.hasPrefix("$ ")
        ? codeFont : UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      subtitle.font = codeFont
      suffix.font = style.captionFont
      for field in [elapsed, added, removed] {
        field.font = .monospacedDigitSystemFont(
          ofSize: style.captionFont.pointSize, weight: .regular)
      }
      suffix.text = presentation.title.lineCountLabel
      suffix.isHidden = presentation.title.lineCountLabel == nil
      subtitle.text = presentation.subtitle
      subtitle.isHidden = !expanded || presentation.subtitle.isEmpty
      added.text = presentation.added
      added.isHidden = presentation.added.isEmpty
      removed.text = presentation.failureCount ?? presentation.removed
      removed.isHidden = removed.text?.isEmpty != false
      func color(_ color: ThemeColor) -> UIColor {
        UIColor(Color(color.resolve(in: values).resolve(in: values)))
      }
      added.textColor = color(.diffAdded)
      removed.textColor = color(presentation.failureCount == nil ? .diffRemoved : Theme.failure)
      icon.tintColor = presentation.status == .failed ? color(Theme.failure) : .secondaryLabel
      switch presentation.status {
      case .failed: status.tintColor = color(Theme.failure)
      case .completed: status.tintColor = .tertiaryLabel
      case .cancelled, .running: status.tintColor = .secondaryLabel
      }
      let config = UIImage.SymbolConfiguration(font: style.captionFont)
      icon.image = UIImage(systemName: presentation.symbol, withConfiguration: config)
      status.isHidden = presentation.failureCount != nil
      status.image = UIImage(systemName: presentation.status.symbol, withConfiguration: config)
      chevron.image = UIImage(
        systemName: expanded ? "chevron.down" : "chevron.forward", withConfiguration: config)
      placeMetadata(onSeparateLine: category.isAccessibilityCategory)
      self.expanded = expanded
      stateLabel =
        presentation.failureCount == nil ? String(localized: presentation.status.label) : ""
      semanticContentAttribute =
        values.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      showTitle(presentation.title, links: values.workspaceFileLinks)
      toggle.accessibilityHint = String(localized: "Shows details")
      setDuration(elapsed.text)
    }

    private func showTitle(_ title: ToolTitle, links: WorkspaceFileLinks?) {
      fileButton.show(title, links: links, font: command.font) { [weak self] file in
        guard let self else { return }
        command.text = file?.verb ?? title.body
        command.setContentCompressionResistancePriority(
          file == nil ? .defaultLow : .required, for: .horizontal)
        toggle.accessibilityLabel = file.map { "\($0.verb) \($0.path)" } ?? title.label
        accessibilityElements = file == nil ? [toggle] : [fileButton, toggle]
        setNeedsLayout()
      }
    }

    private func placeMetadata(onSeparateLine separate: Bool) {
      if separate, metadata.superview === commandLine {
        metadata.removeFromSuperview()
        column.insertArrangedSubview(metadata, at: 1)
      } else if !separate, metadata.superview === column {
        metadata.removeFromSuperview()
        commandLine.insertArrangedSubview(metadata, at: commandLine.arrangedSubviews.count - 1)
      }
    }

    func setDuration(_ duration: String?) {
      if elapsed.text != duration || elapsed.isHidden != (duration == nil) {
        elapsed.text = duration
        elapsed.isHidden = duration == nil
      }
      let description = [
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed"), stateLabel,
        duration, added.text, removed.text,
      ]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
      if toggle.accessibilityValue != description { toggle.accessibilityValue = description }
    }

    func idealHeight(width: CGFloat) -> CGFloat {
      let inset = Theme.Spacing.small
      let size = column.systemLayoutSizeFitting(
        CGSize(width: max(0, width - 2 * inset), height: 0),
        withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
      return max(44, ceil(size.height + 2 * inset))
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard let hit = super.hitTest(point, with: event) else { return nil }
      if hit === fileButton || hit.isDescendant(of: fileButton) { return hit }
      return toggle
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      toggle.frame = bounds
      column.frame = bounds.insetBy(dx: Theme.Spacing.small, dy: Theme.Spacing.small)
    }
  }
#endif
