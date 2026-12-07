#if os(iOS)
  import SwiftUI
  import UIKit

  enum MobileSessionIndicator: Equatable {
    struct Badge: Equatable {
      let title: String
      let count: String?
      let text: Color.Resolved
      let fill: Color.Resolved
      let surface: Color.Resolved
    }

    case badge(Badge)
    case working(animates: Bool)
    case symbol(String, tint: Color.Resolved?)
    case unread(Color.Resolved)
    case age(String)
    case none

    init(_ row: SessionRow, now: Date, in values: EnvironmentValues) {
      if let marker = row.activityMarker {
        self.init(marker: marker, in: values)
        return
      }
      switch row.quietIndicator {
      case .unread: self.init(marker: .unread, in: values)
      case .disconnected: self.init(marker: row.info.disconnectedMarker, in: values)
      case .draft: self = .symbol("pencil", tint: nil)
      case .muted: self = .symbol("bell.slash", tint: nil)
      case .age: self = .age(RelativeTime.short(row.session.updatedDate, now: now))
      case .none: self = .none
      }
    }

    init(marker: SidebarMarker, in values: EnvironmentValues) {
      func resolve(_ color: ThemeColor) -> Color.Resolved {
        color.resolve(in: values).resolve(in: values)
      }
      switch marker {
      case .needsYou(let requests):
        var title = NeedsYouCapsule.title
        title.locale = values.locale
        self = .badge(
          .init(
            title: String(localized: title),
            count: requests > 1 ? requests.formatted(.number.locale(values.locale)) : nil,
            text: resolve(Theme.attention), fill: resolve(.attentionFill),
            surface: resolve(.surface)))
      case .working:
        self = .working(
          animates: !values.accessibilityReduceMotion && values.appearsActive
            && values.windowIsActive && values.scenePhase == .active)
      case .background: self = .symbol("terminal", tint: nil)
      case .failed: self = .symbol("exclamationmark.circle", tint: resolve(Theme.failure))
      case .unread: self = .unread(resolve(Theme.unread))
      case .disconnected: self = .symbol(SidebarMarker.disconnectedSymbol, tint: nil)
      case .sandboxOff:
        self = .symbol(
          SidebarMarker.disconnectedSymbol,
          tint: marker.disconnectedTint(contrast: values.colorSchemeContrast).resolve(in: values))
      }
    }
  }

  final class MobileSessionIndicatorView: UIStackView {
    let symbol = UIImageView()
    let ageLabel = UILabel()
    private let unread = UIView()
    private var badge: MobileSessionRequestBadge?
    private(set) var spinner: UIActivityIndicatorView?
    private var indicator = MobileSessionIndicator.none

    override init(frame: CGRect) {
      super.init(frame: frame)
      alignment = .center
      setContentHuggingPriority(.required, for: .horizontal)
      setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      symbol.contentMode = .scaleAspectFit
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
      ageLabel.textColor = .secondaryLabel
      unread.layer.cornerRadius = 3
      let width = unread.widthAnchor.constraint(equalToConstant: 6)
      width.priority = .defaultHigh
      NSLayoutConstraint.activate([width, unread.heightAnchor.constraint(equalToConstant: 6)])

    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MobileSessionIndicator, caption: UIFont, small: UIFont, bold: Bool) {
      indicator = next
      var image: String?
      var tint: UIColor = .secondaryLabel
      var dot: UIColor?
      var age: String?
      var needsYou: MobileSessionIndicator.Badge?
      switch next {
      case .symbol(let name, let color):
        attach(symbol)
        image = name
        if let color { tint = UIColor(Color(color)) }
      case .working:
        attach(symbol)
        image = "progress.indicator"
      case .unread(let color):
        attach(unread)
        dot = UIColor(Color(color))
      case .age(let text):
        attach(ageLabel)
        age = text
      case .badge(let value): needsYou = value
      case .none: break
      }
      symbol.image = image.flatMap {
        UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: caption))
      }
      symbol.tintColor = tint
      symbol.isHidden = image == nil
      unread.backgroundColor = dot
      unread.isHidden = dot == nil
      ageLabel.font = .monospacedDigitSystemFont(
        ofSize: caption.pointSize, weight: bold ? .semibold : .regular)
      ageLabel.text = age
      ageLabel.isHidden = age == nil
      if let needsYou {
        let capsule = badge ?? MobileSessionRequestBadge()
        if badge == nil {
          badge = capsule
          addArrangedSubview(capsule)
        }
        capsule.show(needsYou, size: small.pointSize, bold: bold)
      }
      badge?.isHidden = needsYou == nil
      isHidden = next == .none
      refreshMotion()
    }

    private func attach(_ view: UIView) {
      if view.superview == nil { addArrangedSubview(view) }
    }

    var measuredSize: CGSize {
      switch indicator {
      case .age: ageLabel.intrinsicContentSize
      case .symbol, .working: symbol.intrinsicContentSize
      case .unread: CGSize(width: 6, height: 6)
      case .badge: badge?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize) ?? .zero
      case .none: .zero
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      refreshMotion()
    }

    private func refreshMotion() {
      if case .working(true) = indicator, window != nil {
        let busy = spinner ?? UIActivityIndicatorView(style: .medium)
        if spinner == nil {
          spinner = busy
          busy.isAccessibilityElement = false
          busy.color = .secondaryLabel
          busy.sizeToFit()
          symbol.addSubview(busy)
          busy.startAnimating()
          setNeedsLayout()
        }
        symbol.tintColor = .clear
      } else {
        spinner?.stopAnimating()
        spinner?.removeFromSuperview()
        spinner = nil
        if case .working = indicator { symbol.tintColor = .secondaryLabel }
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let spinner, symbol.bounds.height > 0 else { return }
      let scale = symbol.bounds.height / max(1, spinner.bounds.height)
      spinner.transform = CGAffineTransform(scaleX: scale, y: scale)
      spinner.center = CGPoint(x: symbol.bounds.midX, y: symbol.bounds.midY)
    }
  }

  private final class MobileSessionRequestBadge: UIStackView {
    private let fill = UIView()
    private let title = UILabel()
    private let count = UILabel()

    override init(frame: CGRect) {
      super.init(frame: frame)
      spacing = Theme.Spacing.tiny
      alignment = .center
      clipsToBounds = true
      isLayoutMarginsRelativeArrangement = true
      directionalLayoutMargins = .init(
        top: NeedsYouCapsule.verticalPadding, leading: Theme.Spacing.small,
        bottom: NeedsYouCapsule.verticalPadding, trailing: Theme.Spacing.small)
      addArrangedSubview(title)
      addArrangedSubview(count)
      fill.isUserInteractionEnabled = false
      insertSubview(fill, at: 0)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ badge: MobileSessionIndicator.Badge, size: CGFloat, bold: Bool) {
      let weight: UIFont.Weight = bold ? .bold : .semibold
      title.font = .systemFont(ofSize: size, weight: weight)
      count.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
      title.text = badge.title
      count.text = badge.count
      count.isHidden = badge.count == nil
      title.textColor = UIColor(Color(badge.text))
      count.textColor = title.textColor
      fill.backgroundColor = UIColor(Color(badge.fill))
      backgroundColor = UIColor(Color(badge.surface))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      fill.frame = bounds
      layer.cornerRadius = bounds.height / 2
    }
  }
#endif
