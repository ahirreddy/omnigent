#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobilePullRequestOutlineCell: UITableViewCell {
    struct Style: Equatable {
      let fileFont: UIFont
      let folderFont: UIFont
      let statFont: UIFont
      let added: UIColor
      let removed: UIColor
      let selection: UIColor

      init(_ environment: EnvironmentValues) {
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        fileFont = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        folderFont = .systemFont(ofSize: fileFont.pointSize, weight: .medium)
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        statFont = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
        added = UIColor(ThemeColor.diffAdded.resolve(in: environment))
        removed = UIColor(ThemeColor.diffRemoved.resolve(in: environment))
        selection = UIColor(Theme.selection.resolve(in: environment))
      }
    }

    private enum Content: Equatable {
      case folder(String, path: String, expanded: Bool)
      case file(String, PullRequestTreeFile, viewed: Bool, active: Bool, canJump: Bool)
    }

    private let mark = UIImageView()
    private let glyph = UIImageView()
    private let name = UILabel()
    private let added = UILabel()
    private let removed = UILabel()
    private let tooltip = UIToolTipInteraction()
    private var leading: NSLayoutConstraint?
    private var shown: Content?
    private var style: Style?
    var press: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      selectionStyle = .none
      backgroundColor = .clear
      addInteraction(tooltip)
      let stack = UIStackView(arrangedSubviews: [mark, glyph, name, added, removed])
      stack.alignment = .center
      stack.spacing = Theme.Spacing.extraSmall
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let indent = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
      indent.priority = .defaultHigh
      leading = indent
      NSLayoutConstraint.activate([
        indent,
        stack.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.small),
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.tiny),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.tiny),
        mark.widthAnchor.constraint(equalToConstant: 12),
      ])
      for image in [mark, glyph] {
        image.contentMode = .scaleAspectFit
        image.setContentHuggingPriority(.required, for: .horizontal)
      }
      name.setContentHuggingPriority(.defaultLow, for: .horizontal)
      name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      for label in [added, removed] {
        label.setContentHuggingPriority(.required, for: .horizontal)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: PullRequestOutlineRows.Row, source: PullRequestFileOutline, collapsed: Set<String>,
      style: Style
    ) {
      let indent = CGFloat(row.depth) * 10 + 8
      if leading?.constant != indent { leading?.constant = indent }
      let content: Content
      switch row.node {
      case .folder(let title, let path, _):
        content = .folder(title, path: path, expanded: !collapsed.contains(path))
      case .file(let title, let file):
        content = .file(
          title, file, viewed: source.viewedPaths.contains(file.path),
          active: source.activePath == file.path,
          canJump: source.jump != nil)
      }
      guard shown != content || self.style != style else { return }
      shown = content
      self.style = style
      for label in [added, removed] { label.font = style.statFont }
      added.textColor = style.added
      removed.textColor = style.removed
      mark.tintColor = .secondaryLabel
      glyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: style.fileFont)
      mark.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: style.statFont)
      apply(content, style: style)
    }

    private func apply(_ content: Content, style: Style) {
      accessibilityTraits = .button
      var background = UIBackgroundConfiguration.clear()
      switch content {
      case .folder(let title, let path, let expanded):
        tooltip.defaultToolTip = path
        mark.image = UIImage(systemName: expanded ? "chevron.down" : "chevron.forward")
        glyph.image = UIImage(systemName: "folder")
        glyph.tintColor = .secondaryLabel
        name.text = title
        name.font = style.folderFont
        name.textColor = .label
        name.lineBreakMode = .byTruncatingHead
        added.isHidden = true
        removed.isHidden = true
        accessibilityIdentifier = "pr-tree-folder-\(path)"
        accessibilityLabel = title
        accessibilityValue = expanded ? "Expanded" : "Collapsed"
      case .file(let title, let file, let viewed, let active, let canJump):
        tooltip.defaultToolTip = file.path
        mark.image = viewed ? UIImage(systemName: "checkmark") : nil
        glyph.image = UIImage(systemName: PullRequestFileGlyph.symbol(file.kind))
        glyph.tintColor = UIColor(PullRequestFileGlyph.color(file.kind))
        name.text = title
        name.font = style.fileFont
        name.textColor = viewed ? .secondaryLabel : .label
        name.lineBreakMode = .byTruncatingMiddle
        added.text = file.added.map { "+\($0)" }
        removed.text = file.removed.map { "−\($0)" }
        added.isHidden = added.text == nil
        removed.isHidden = removed.text == nil
        accessibilityIdentifier = "pr-tree-file-\(file.path)"
        accessibilityLabel = viewed ? "Viewed, \(file.path)" : file.path
        accessibilityValue = [added.text, removed.text].compactMap { $0 }.joined(separator: " ")
        if !canJump { accessibilityTraits.insert(.notEnabled) }
        if active {
          accessibilityTraits.insert(.selected)
          background.backgroundColor = style.selection
          background.cornerRadius = Theme.Radius.small / 2
        }
      }
      backgroundConfiguration = background
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
