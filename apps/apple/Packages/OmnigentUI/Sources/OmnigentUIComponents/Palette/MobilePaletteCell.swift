#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobilePaletteCell: UITableViewCell {
    private let title = UILabel()
    private let detail = UILabel()
    private let breadcrumb = UILabel()
    private let shortcut = UILabel()
    private let symbol = UIImageView()
    private var entry: PaletteEntry?
    private var styledText: (title: AttributedString, detail: AttributedString)?
    private var activate: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      selectionStyle = .none
      title.numberOfLines = 0
      detail.numberOfLines = 2
      detail.textColor = .secondaryLabel
      breadcrumb.textColor = .secondaryLabel
      shortcut.textColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      symbol.tintColor = .label
      symbol.adjustsImageSizeForAccessibilityContentSizeCategory = true
      let labels = UIStackView(arrangedSubviews: [title, breadcrumb, detail])
      labels.axis = .vertical
      labels.spacing = Theme.Spacing.tiny
      let line = UIStackView(arrangedSubviews: [symbol, labels, shortcut])
      line.alignment = .center
      line.spacing = Theme.Spacing.medium
      shortcut.setContentHuggingPriority(.required, for: .horizontal)
      shortcut.setContentCompressionResistancePriority(.required, for: .horizontal)
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
        symbol.widthAnchor.constraint(equalToConstant: 24),
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        line.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
      ])
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self],
        action: #selector(applyText))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ entry: PaletteEntry, highlighted: (title: AttributedString, detail: AttributedString),
      activate: @escaping () -> Bool
    ) {
      self.activate = activate
      self.entry = entry
      self.styledText = highlighted
      symbol.image = UIImage(
        systemName: entry.symbol,
        withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout))
      shortcut.text = entry.shortcut
      shortcut.isHidden = entry.shortcut.isEmpty
      breadcrumb.isHidden = entry.breadcrumb == nil
      contentView.alpha = entry.isEnabled ? 1 : 0.45
      accessibilityIdentifier = "palette-result-\(entry.id)"
      var label = [entry.title]
      if let crumb = entry.breadcrumb {
        if let project = crumb.project { label.append(String(localized: "Project: \(project)")) }
        label.append(String(localized: "Nested under: \(crumb.parent)"))
      }
      label += [entry.detail, entry.shortcut].filter { !$0.isEmpty }
      accessibilityLabel = label.joined(separator: ", ")
      accessibilityTraits = entry.isEnabled ? [.button] : [.button, .notEnabled]
      applyText()
    }

    func mark(_ selected: Bool, color: UIColor) {
      backgroundColor = selected ? color : .clear
      if selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
    }

    override func accessibilityActivate() -> Bool { activate?() ?? false }

    @objc private func applyText() {
      guard let highlighted = styledText, let entry else { return }
      let label = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      title.attributedText = Self.styled(highlighted.title, size: label.pointSize, weight: .medium)
      detail.attributedText = Self.styled(
        highlighted.detail, size: caption.pointSize, weight: .regular)
      shortcut.font = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
      if let crumb = entry.breadcrumb {
        breadcrumb.attributedText = Self.breadcrumb(crumb, font: caption)
      }
    }

    private static func styled(_ text: AttributedString, size: CGFloat, weight: UIFont.Weight)
      -> NSAttributedString
    {
      let result = NSMutableAttributedString()
      for run in text.runs {
        let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        result.append(
          NSAttributedString(
            string: String(text[run.range].characters),
            attributes: [
              .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : weight)
            ]))
      }
      return result
    }

    private static func breadcrumb(_ crumb: PaletteBreadcrumb, font: UIFont) -> NSAttributedString {
      let result = NSMutableAttributedString()
      func symbol(_ name: String) {
        guard
          let image = UIImage(
            systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))
        else { return }
        let attachment = NSTextAttachment()
        attachment.image = image.imageFlippedForRightToLeftLayoutDirection()
        result.append(NSAttributedString(attachment: attachment))
      }
      func append(_ text: String) {
        result.append(NSAttributedString(string: text, attributes: [.font: font]))
      }
      if let project = crumb.project {
        symbol("folder")
        append(" \(project) ")
        symbol("chevron.forward")
        append(" ")
      }
      symbol("arrow.turn.down.forward")
      append(" \(crumb.parent)")
      return result
    }
  }
#endif
