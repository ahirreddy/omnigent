#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileSearchMatchCell: UITableViewCell {
    let preview = UILabel()
    private let number = UILabel()
    private var path = ""
    var pathMenu: ((String) -> PathMenu?)?
    var open: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
      accessibilityTraits = .button
      backgroundColor = .clear
      let highlight = UIView()
      highlight.backgroundColor = tintColor.withAlphaComponent(0.22)
      selectedBackgroundView = highlight
      number.textColor = .tertiaryLabel
      preview.lineBreakMode = .byTruncatingTail
      contentView.addSubview(number)
      contentView.addSubview(preview)
    }
    required init?(coder: NSCoder) { nil }

    func show(_ match: ContentMatch, body: UIFont, gutter: UIFont, scheme: InterfaceScheme) {
      path = match.path
      number.font = gutter
      number.text = String(match.line)
      let text = NSMutableAttributedString(
        string: match.text, attributes: [.font: body, .foregroundColor: UIColor.label])
      if let range = match.match.utf16Range(in: match.text) {
        let bold = body.fontDescriptor.withSymbolicTraits(
          body.fontDescriptor.symbolicTraits.union(.traitBold))
        text.addAttributes(
          [
            .font: bold.map { UIFont(descriptor: $0, size: body.pointSize) } ?? body,
            .backgroundColor: WorkspaceTheme.matchBackground(scheme),
          ], range: NSRange(range, in: match.text))
      }
      preview.attributedText = text
      accessibilityLabel = "Line \(match.line): \(match.text)"
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      selectedBackgroundView?.backgroundColor = tintColor.withAlphaComponent(0.22)
    }
    override func accessibilityActivate() -> Bool { open?() ?? false }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let gutter = max(28, ceil(number.intrinsicContentSize.width))
      number.textAlignment = rtl ? .left : .right
      number.frame = CGRect(
        x: rtl ? bounds.width - gutter - 10 : 10, y: 0, width: gutter, height: bounds.height)
      preview.frame = CGRect(
        x: rtl ? 10 : 18 + gutter, y: 0, width: max(0, bounds.width - gutter - 28),
        height: bounds.height)
    }
  }

  final class MobileSearchFileHeader: UITableViewHeaderFooterView, UIContextMenuInteractionDelegate
  {
    private let icon = UIImageView()
    private let name = UILabel()
    private let directory = UILabel()
    private let count = UILabel()
    private var path = ""
    var pathMenu: ((String) -> PathMenu?)?

    override init(reuseIdentifier: String?) {
      super.init(reuseIdentifier: reuseIdentifier)
      backgroundConfiguration = .listHeader()
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self else { return [] }
        return pathMenu?(path)?.mobileAccessibilityActions ?? []
      }
      accessibilityTraits = .header
      icon.tintColor = .secondaryLabel
      icon.contentMode = .scaleAspectFit
      name.font = .systemFont(ofSize: 12, weight: .semibold)
      directory.font = .systemFont(ofSize: 11)
      directory.textColor = .secondaryLabel
      directory.lineBreakMode = .byTruncatingHead
      count.font = .systemFont(ofSize: 10, weight: .semibold)
      count.textAlignment = .center
      count.backgroundColor = .quaternarySystemFill
      count.layer.cornerRadius = 7
      count.clipsToBounds = true
      for view in [icon, name, directory, count] { contentView.addSubview(view) }
      addInteraction(UIContextMenuInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { nil }

    func show(_ file: ContentSearchFile) {
      path = file.path
      name.text = WorkspacePaths.name(of: path)
      directory.text = WorkspacePaths.directory(of: path)
      icon.image = UIImage(systemName: FileIcons.symbol(forName: name.text ?? ""))
      count.text = String(file.matches.count)
      accessibilityLabel = path
      accessibilityValue = String(localized: "\(file.matches.count) results")
      setNeedsLayout()
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      pathMenu?(path)?.mobileConfiguration
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func place(_ view: UIView, _ leading: CGFloat, _ width: CGFloat, height: CGFloat) {
        view.frame = CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor((bounds.height - height) / 2),
          width: max(0, width), height: height)
      }
      let badge = count.intrinsicContentSize.width.rounded(.up) + 12
      let trailing = max(0, bounds.width - 10 - badge)
      let title = min(name.intrinsicContentSize.width.rounded(.up), max(0, trailing - 34))
      place(icon, 10, 13, height: 14)
      place(name, 29, title, height: 18)
      place(directory, 35 + title, trailing - title - 39, height: 16)
      place(count, trailing, badge, height: 15)
    }
  }
#endif
