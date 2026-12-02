#if os(iOS)
  import UIKit

  /// Keeps pane controls reachable in short windows and with accessibility text sizes.
  final class MobilePaneEditorContent: UIView {
    let scroll = UIScrollView()
    let map = PanePreviewView(frame: .zero)
    let partner = MobilePanePartnerMenu.makeButton()
    let partnerRow = UIStackView()
    let heading = UILabel()
    let selected = UILabel()
    let instruction = UILabel()
    let presets = UIStackView()
    let selection = UIStackView()
    let operations = UIStackView()
    let moving = UIStackView()
    let splitting = UIStackView()
    let splitActions = UIStackView()
    let header = UIStackView()
    private let stack = UIStackView()
    private var accessibilityOrderChanged = true
    private var measuredWidth: CGFloat?
    private var category: UIContentSizeCategory?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .systemBackground
      heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
        for: .systemFont(ofSize: 22, weight: .bold))
      heading.accessibilityTraits.insert(.header)
      selected.font = .preferredFont(forTextStyle: .headline)
      selected.accessibilityTraits.insert(.header)
      instruction.font = .preferredFont(forTextStyle: .callout)
      for label in [heading, selected, instruction] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
      }
      assemble()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func assemble() {
      scroll.alwaysBounceVertical = false
      scroll.accessibilityIdentifier = "arrange-scroll"
      addSubview(scroll)
      scroll.addSubview(stack)
      for view in [scroll, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
      for group in [stack, selection, splitting, moving] {
        group.axis = .vertical
        group.spacing = 8
      }
      stack.spacing = 14
      for row in [header, operations, presets, splitActions] {
        row.spacing = 8
        row.alignment = .fill
        row.distribution = .fill
      }
      header.addArrangedSubview(heading)
      selection.addArrangedSubview(selected)
      selection.addArrangedSubview(operations)
      let targetHeight = partner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      targetHeight.priority = .defaultHigh
      targetHeight.isActive = true
      let spacer = UIView()
      spacer.isAccessibilityElement = false
      partner.setContentHuggingPriority(.required, for: .horizontal)
      partnerRow.addArrangedSubview(partner)
      partnerRow.addArrangedSubview(spacer)
      splitting.addArrangedSubview(partnerRow)
      splitting.addArrangedSubview(splitActions)
      for item in [header, presets, map, moving, selection, splitting] {
        stack.addArrangedSubview(item)
      }
      let content = scroll.contentLayoutGuide
      let frame = scroll.frameLayoutGuide
      let fill = stack.heightAnchor.constraint(
        greaterThanOrEqualTo: frame.heightAnchor, constant: -40)
      fill.priority = .defaultHigh
      let mapHeight = map.heightAnchor.constraint(equalToConstant: 156)
      mapHeight.priority = UILayoutPriority(45)
      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
        scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40),
        map.heightAnchor.constraint(greaterThanOrEqualToConstant: 110), mapHeight, fill,
      ])
    }

    func updateAccessibilityOrder() {
      guard accessibilityOrderChanged else { return }
      accessibilityOrderChanged = false
      var elements: [UIView] = header.arrangedSubviews
      if !presets.isHidden { elements += presets.arrangedSubviews.filter { !$0.isHidden } }
      elements.append(map)
      if !moving.isHidden { elements += moving.arrangedSubviews }
      if !selection.isHidden {
        elements.append(selected)
        elements += operations.arrangedSubviews.filter { !$0.isHidden }
      }
      if !splitting.isHidden {
        if !partnerRow.isHidden { elements.append(partner) }
        elements += splitActions.arrangedSubviews
      }
      stack.accessibilityElements = elements
    }

    func updateControlWidths() {
      accessibilityOrderChanged = true
      measuredWidth = nil
      setNeedsLayout()
    }

    override func layoutSubviews() {
      let width = max(0, bounds.width - 40)
      let size = traitCollection.preferredContentSizeCategory
      if width > 0 && (width != measuredWidth || size != category) {
        measuredWidth = width
        category = size
        for row in [header, operations, presets, splitActions] {
          let shown = row.arrangedSubviews.filter { !$0.isHidden }
          let needed =
            shown.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width }
            + CGFloat(max(0, shown.count - 1)) * row.spacing
          row.axis = size.isAccessibilityCategory || needed > width ? .vertical : .horizontal
        }
      }
      super.layoutSubviews()
    }
  }
#endif
