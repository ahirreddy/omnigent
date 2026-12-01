#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileTabIcon: UIView {
    private let image = UIImageView()
    private let pinned = UIView()
    private let profile = UIView()
    private let agent = UIImageView()
    private var favicon: Data?
    private var kind: TabKind?
    private var control: TabAgentControl?

    override init(frame: CGRect) {
      super.init(frame: frame)
      image.contentMode = .scaleAspectFit
      for child in [pinned, profile] { child.layer.cornerRadius = 3 }
      profile.layer.borderWidth = 1
      agent.contentMode = .center
      agent.layer.cornerRadius = 5.5
      agent.layer.borderWidth = 0.5
      for child in [image, pinned, profile, agent] { addSubview(child) }
      setContentCompressionResistancePriority(.required, for: .horizontal)
      isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: CGSize {
      CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
    }

    func apply(_ tab: TabItemState, selected: Bool, environment: EnvironmentValues) {
      if favicon != tab.favicon || kind != tab.kind {
        kind = tab.kind
        favicon = tab.favicon
        image.image =
          favicon.flatMap { UIImage(data: $0)?.withRenderingMode(.alwaysOriginal) }
          ?? UIImage(
            systemName: tab.kind.systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
      }
      image.tintColor = selected ? .label : .secondaryLabel
      let surface = ThemeColor.surface.resolve(in: environment).resolve(in: environment).cgColor
      let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
      pinned.isHidden = dot == nil
      pinned.layer.backgroundColor = dot?.resolve(in: environment).resolve(in: environment).cgColor
      profile.isHidden = tab.profileColor == nil
      profile.layer.backgroundColor = tab.profileColor?.resolve(in: environment).cgColor
      profile.layer.borderColor = surface
      agent.isHidden = tab.agentControl == nil
      if let next = tab.agentControl {
        if control != next {
          agent.image = UIImage(
            systemName: next.badgeSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 7, weight: .bold))
        }
        agent.tintColor = next == .active ? .white : .secondaryLabel
        agent.layer.backgroundColor = next == .active ? tintColor.cgColor : surface
        agent.layer.borderColor = UIColor.separator.cgColor
      }
      control = tab.agentControl
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      image.frame = bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      pinned.frame = CGRect(x: rtl ? -3 : bounds.maxX - 3, y: -2, width: 6, height: 6)
      profile.frame = CGRect(x: rtl ? -3 : bounds.maxX - 3, y: bounds.maxY - 4, width: 6, height: 6)
      agent.frame = CGRect(x: rtl ? bounds.maxX - 7 : -4, y: -3, width: 11, height: 11)
    }
  }
#endif
