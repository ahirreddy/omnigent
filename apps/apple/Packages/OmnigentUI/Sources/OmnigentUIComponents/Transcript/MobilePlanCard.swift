#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Chat pins the card in a safe-area bar. CLI places the same view inside its transcript header.
  struct MobilePlanCard: NativeControlConfiguration {
    let section: EventSection
    let expanded: Bool
    let choose: (Bool) -> Void

    typealias Coordinator = Void
    typealias Control = MobilePlanCardView
    func makeControl(context: Context) -> MobilePlanCardView { MobilePlanCardView(frame: .zero) }

    func refresh(_ view: MobilePlanCardView, context: Context) {
      view.update(section, expanded: expanded, environment: context.environment, choose: choose)
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: MobilePlanCardView, context: Context)
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }

  final class MobilePlanCardView: UIView {
    private struct Style: Equatable {
      let rows: PlanChecklistStyle
      let surface: UIColor
      let border: UIColor
      let borderWidth: CGFloat
      let accent: UIColor
      let locale: Locale
      let enabled: Bool

      init(_ values: NativeViewContext) {
        rows = PlanChecklistStyle(values)
        surface = ThemeColor.surface.resolve(in: values)
        border = ThemeColor.border.resolve(in: values)
        borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        accent = values.controlAccent
        locale = values.locale
        enabled = values.isEnabled
      }
    }

    private let button = TouchPrimaryActionButton(type: .system)
    private let indicator = UIImageView()
    private var scroll: PlanChecklistScroll?
    private var section: EventSection?
    private var todos: [SectionReading.Todo] = []
    private var style: Style?
    private var measuredHeader: (width: CGFloat, height: CGFloat)?
    private var choose: ((Bool) -> Void)?
    private(set) var expanded = false
    private let horizontal = Theme.Spacing.medium
    private let vertical = Theme.Spacing.small

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = Theme.Radius.large
      layer.cornerCurve = .continuous
      accessibilityIdentifier = "plan-card"
      accessibilityContainerType = .semanticGroup
      shouldGroupAccessibilityChildren = true
      button.isPointerInteractionEnabled = true
      button.contentHorizontalAlignment = .leading
      button.accessibilityIdentifier = "plan-card-toggle"
      button.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      addSubview(button)
      indicator.isAccessibilityElement = false
      indicator.contentMode = .scaleAspectFit
      addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ next: EventSection, expanded: Bool, environment: NativeViewContext,
      choose: @escaping (Bool) -> Void
    ) {
      self.choose = choose
      let appearance = Style(environment)
      let changed = section != next
      guard changed || self.expanded != expanded || style != appearance else { return }
      if changed {
        if section?.id != next.id { scroll?.contentOffset = .zero }
        section = next
        todos = SectionReading.todos(next)
      }
      self.expanded = expanded
      style = appearance
      showHeader(appearance)
      if expanded {
        let list = scroll ?? PlanChecklistScroll(frame: .zero)
        list.update(
          PlanChecklist(todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: vertical),
          style: appearance.rows)
        if list.superview == nil { addSubview(list) }
        scroll = list
        accessibilityElements = [button, list]
      } else {
        scroll?.contentOffset = .zero
        scroll?.removeFromSuperview()
        accessibilityElements = [button]
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private func showHeader(_ style: Style) {
      backgroundColor = style.surface
      layer.borderColor = style.border.cgColor
      layer.borderWidth = style.borderWidth
      let rtl = style.rows.rtl
      let font = style.rows.activeFont
      let direction = rtl ? "chevron.left" : "chevron.right"
      indicator.image = UIImage(
        systemName: expanded ? "chevron.down" : direction,
        withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      indicator.tintColor = style.enabled ? style.accent : style.rows.tertiary
      let done = todos.count { $0.state == .completed }
      let title = String(localized: "Plan (\(done)/\(todos.count))", locale: style.locale)
      var text = AttributedString(title)
      text.font = font
      var configuration = UIButton.Configuration.plain()
      configuration.attributedTitle = text
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.image = UIImage(systemName: "checklist")
      configuration.imagePadding = Theme.Spacing.small
      configuration.preferredSymbolConfigurationForImage = .init(font: font)
      configuration.baseForegroundColor = style.rows.primary
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: vertical, leading: horizontal, bottom: vertical,
        trailing: horizontal + indicatorSize + Theme.Spacing.small)
      button.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      button.configuration = configuration
      button.titleLabel?.numberOfLines = 0
      measuredHeader = nil
      button.accessibilityLabel = title
      button.accessibilityExpandedStatus = expanded ? .expanded : .collapsed
      button.isEnabled = style.enabled
    }

    @objc private func toggle() {
      guard button.isEnabled else { return }
      choose?(!expanded)
    }

    private var indicatorSize: CGFloat { ceil(style?.rows.activeFont.pointSize ?? 0) }

    private func headerHeight(at width: CGFloat) -> CGFloat {
      if let measuredHeader, measuredHeader.width == width { return measuredHeader.height }
      let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let height = max(Theme.Control.target, ceil(size.height))
      measuredHeader = (width, height)
      return height
    }

    func size(at proposedWidth: CGFloat?) -> CGSize {
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(
          ceil(button.intrinsicContentSize.width),
          expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      let steps = expanded ? (scroll?.size(at: inner).height ?? 0) + vertical : 0
      return CGSize(width: width, height: headerHeight(at: width) + steps)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let height = headerHeight(at: bounds.width)
      button.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
      let width = max(0, bounds.width - 2 * horizontal)
      let side = min(indicatorSize, width)
      let left = style?.rows.rtl == true ? horizontal : bounds.width - horizontal - side
      indicator.frame = CGRect(x: left, y: floor((height - side) / 2), width: side, height: side)
      if expanded, let scroll {
        scroll.frame = CGRect(
          x: horizontal, y: height, width: width, height: scroll.size(at: width).height)
      }
    }
  }
#endif
