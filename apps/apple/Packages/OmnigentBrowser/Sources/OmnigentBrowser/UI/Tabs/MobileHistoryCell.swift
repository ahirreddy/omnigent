#if os(iOS)
  import UIKit

  enum HistoryVisitAction: CaseIterable {
    case open, newTab, remove

    func title(locale: Locale) -> String {
      switch self {
      case .open: String(localized: "Open", locale: locale)
      case .newTab: String(localized: "Open in New Tab", locale: locale)
      case .remove: String(localized: "Remove from History", locale: locale)
      }
    }
  }

  final class MobileHistoryCell: UITableViewCell {
    static let reuseID = "HistoryVisit"
    var performVisitAction: ((HistoryVisitAction) -> Bool)?
    private var actionLocale: Locale?
    private let clock = UILabel()
    private let page = UILabel()
    private let address = UILabel()
    private let line = UIStackView()
    private lazy var clockWidth = clock.widthAnchor.constraint(equalToConstant: 64)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      clock.textColor = .secondaryLabel
      address.textColor = .secondaryLabel
      page.textColor = .label
      for label in [clock, page, address] {
        label.lineBreakMode = .byTruncatingTail
        label.isAccessibilityElement = false
        label.adjustsFontForContentSizeCategory = true
      }
      let names = UIStackView(arrangedSubviews: [page, address])
      names.axis = .vertical
      names.spacing = 1
      names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      line.addArrangedSubview(clock)
      line.addArrangedSubview(names)
      line.spacing = 8
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      let margins = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14.5),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14.5),
      ])
      updateFonts()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateFonts))
    }

    private func updateActions(locale: Locale) {
      guard actionLocale != locale else { return }
      actionLocale = locale
      accessibilityCustomActions = HistoryVisitAction.allCases.map { action in
        UIAccessibilityCustomAction(name: action.title(locale: locale)) { [weak self] _ in
          self?.performVisitAction?(action) ?? false
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func updateFonts() {
      page.font = .preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      address.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      clock.font = .monospacedDigitSystemFont(ofSize: address.font.pointSize, weight: .regular)
      let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      clockWidth.constant = max(64, ceil(clock.intrinsicContentSize.width))
      clockWidth.isActive = !large
      line.axis = large ? .vertical : .horizontal
      line.alignment = large ? .fill : .center
      page.numberOfLines = large ? 0 : 1
      address.numberOfLines = large ? 0 : 1
    }

    func configure(_ visit: BrowserHistoryVisit, locale: Locale, timeZone: TimeZone) {
      updateActions(locale: locale)
      let url = BrowserHistoryStore.displayAddress(visit.url)
      var format = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
      format.timeZone = timeZone
      let time = visit.date.formatted(format)
      clock.text = time
      clockWidth.constant = max(64, ceil(clock.intrinsicContentSize.width))
      page.text = visit.title.isEmpty ? url : visit.title
      address.text = url
      accessibilityLabel = [
        time, visit.title.isEmpty || visit.title == url ? nil : visit.title, url,
      ]
      .compactMap { $0 }.joined(separator: ", ")
    }
  }
#endif
