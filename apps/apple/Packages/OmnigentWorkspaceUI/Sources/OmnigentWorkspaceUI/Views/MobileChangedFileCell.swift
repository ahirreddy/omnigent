#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileChangedFileCell: UITableViewCell {
    private let badge = UILabel()
    private let name = UILabel()
    private let folder = UILabel()
    private let counts = UILabel()
    private var file: ChangedFile?
    var menu: ((ChangedFile) -> PathMenu?)?
    var press: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      for label in [badge, name, folder, counts] {
        label.adjustsFontForContentSizeCategory = true
        label.isAccessibilityElement = false
        contentView.addSubview(label)
      }
      badge.textAlignment = .center
      badge.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 10, weight: .bold))
      badge.clipsToBounds = true
      badge.layer.cornerRadius = 4
      name.font = .preferredFont(forTextStyle: .caption1)
      folder.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10))
      folder.textColor = .secondaryLabel
      folder.lineBreakMode = .byTruncatingHead
      counts.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .monospacedSystemFont(ofSize: 11, weight: .regular))
      isAccessibilityElement = true
      accessibilityCustomActionsBlock = { [weak self] in
        guard let self, let file else { return [] }
        return menu?(file)?.mobileAccessibilityActions ?? []
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: ChangedFile) {
      guard file != next else { return }
      file = next
      let color = UIColor(WorkspaceTheme.statusColor(next.status))
      badge.text = next.status.badge
      badge.textColor = color
      badge.backgroundColor = color.withAlphaComponent(0.14)
      let attributes: [NSAttributedString.Key: Any] =
        next.status == .deleted
        ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue] : [:]
      name.attributedText = NSAttributedString(
        string: WorkspacePaths.name(of: next.path), attributes: attributes)
      folder.text = WorkspacePaths.directory(of: next.path)
      folder.isHidden = folder.text?.isEmpty ?? true
      let changes = NSMutableAttributedString()
      if let added = next.linesAdded {
        changes.append(
          NSAttributedString(
            string: "+\(added)", attributes: [.foregroundColor: UIColor.systemGreen]))
      }
      if let removed = next.linesRemoved {
        if changes.length > 0 { changes.append(NSAttributedString(string: " ")) }
        changes.append(
          NSAttributedString(
            string: "-\(removed)", attributes: [.foregroundColor: UIColor.systemRed]))
      }
      counts.attributedText = changes
      accessibilityLabel = "\(next.status.label) \(next.path)"
      accessibilityValue = changes.length > 0 ? changes.string : nil
      accessibilityIdentifier = "workspace.changes.row." + next.path
      updateTraits()
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let leading = contentView.directionalLayoutMargins.leading
      let trailing = contentView.directionalLayoutMargins.trailing
      let badgeWidth = max(16, ceil(badge.font.lineHeight) + 3)
      let start = leading + badgeWidth + 8
      let available = max(0, bounds.width - start - trailing)
      let countWidth = min(available * 0.5, max(0, ceil(counts.intrinsicContentSize.width)))
      let textWidth = max(0, available - countWidth - (countWidth > 0 ? 8 : 0))
      let nameHeight = ceil(name.font.lineHeight)
      let folderHeight = folder.isHidden ? 0 : ceil(folder.font.lineHeight)
      let top = floor((bounds.height - nameHeight - folderHeight) / 2)
      func place(
        _ label: UILabel, at leadingEdge: CGFloat, y verticalOffset: CGFloat, width: CGFloat,
        height: CGFloat
      ) {
        let origin =
          effectiveUserInterfaceLayoutDirection == .rightToLeft
          ? bounds.width - leadingEdge - width : leadingEdge
        label.frame = CGRect(x: origin, y: verticalOffset, width: width, height: height)
      }
      place(
        badge, at: leading, y: floor((bounds.height - badgeWidth) / 2), width: badgeWidth,
        height: badgeWidth)
      place(name, at: start, y: top, width: textWidth, height: nameHeight)
      place(folder, at: start, y: top + nameHeight, width: textWidth, height: folderHeight)
      place(
        counts, at: bounds.width - trailing - countWidth, y: 0, width: countWidth,
        height: bounds.height)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
      super.setSelected(selected, animated: animated)
      updateTraits()
    }

    private func updateTraits() {
      accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    override func accessibilityActivate() -> Bool { press?() ?? false }
  }
#endif
