#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileProjectMoreCell: UITableViewCell {
    private let action = MobileProjectActivityButton()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      action.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(action)
      NSLayoutConstraint.activate([
        action.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 28),
        action.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -28),
        action.topAnchor.constraint(equalTo: contentView.topAnchor),
        action.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        action.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
      ])
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      action.clear()
    }

    func show(_ more: SidebarProjectMore, environment: NativeViewContext) {
      action.show(
        .init(projectID: more.projectID, hidden: more.marker, more: more), environment: environment)
    }
  }

  extension UITableViewCell {
    func showProjectBox(_ part: SidebarBoxPart, selected: Bool) {
      var fill = UIBackgroundConfiguration.clear()
      fill.backgroundInsets = NSDirectionalEdgeInsets(
        top: part.opens ? SidebarBoxMetrics.gap : 0, leading: 12,
        bottom: part.closes ? SidebarBoxMetrics.gap : 0, trailing: 12)
      let box = backgroundConfiguration?.customView ?? UIView()
      box.backgroundColor = selected ? .tertiarySystemFill : .quaternarySystemFill
      var corners: CACornerMask = []
      if part.opens { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
      if part.closes { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
      box.layer.cornerRadius = SidebarBoxMetrics.radius
      box.layer.cornerCurve = .continuous
      box.layer.maskedCorners = corners
      fill.customView = box
      fill.edgesAddingLayoutMarginsToBackgroundInsets = []
      if backgroundConfiguration != fill { backgroundConfiguration = fill }
      if selected {
        accessibilityTraits.insert(.selected)
      } else {
        accessibilityTraits.remove(.selected)
      }
    }

    func showProjectNote(title: String?, composing: String? = nil) {
      var note = UIListContentConfiguration.cell()
      note.text = title
      note.directionalLayoutMargins = .init(
        top: 12, leading: 28 + SessionFamilyMetrics.folderNoteIndent, bottom: 12, trailing: 28)
      if let composing {
        note.image = UIImage(systemName: "plus.bubble")
        note.textProperties.font = .italicSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
        accessibilityIdentifier = "sidebar-project-new-session-\(composing)"
        accessibilityTraits = .button
      } else {
        accessibilityIdentifier = nil
        note.textProperties.color = .secondaryLabel
        accessibilityTraits = .staticText
      }
      if let title {
        accessoryView = nil
        accessibilityLabel = title
      } else {
        let spinner =
          (accessoryView as? UIActivityIndicatorView) ?? UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        accessoryView = spinner
        accessibilityLabel = String(localized: "Loading sessions")
      }
      if contentConfiguration as? UIListContentConfiguration != note { contentConfiguration = note }
    }
  }
#endif
