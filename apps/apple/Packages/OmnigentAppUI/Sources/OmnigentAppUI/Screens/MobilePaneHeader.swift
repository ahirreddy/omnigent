#if os(iOS)
  import OmnigentUIComponents
  import OmnigentPlatform
  import UIKit

  extension PaneHeaderControls {
    func makeView(in context: NativeViewContext) -> PaneHeaderBar {
      let bar = PaneHeaderBar(frame: .zero)
      update(bar, in: context)
      return bar
    }

    func update(_ view: PaneHeaderBar, in context: NativeViewContext) {
      view.isUserInteractionEnabled = context.isEnabled
      view.show(self)
    }

    func tabActions() -> [UIAction] {
      tabChoices().map { choice in
        UIAction(
          title: choice.title, image: UIImage(systemName: choice.symbol),
          state: choice.isCurrent ? .on : .off
        ) { _ in store.showTab(choice.id, inPane: state.id) }
      }
    }
  }

  final class PaneHeaderBar: UIView {
    private var controls: PaneHeaderControls?
    private let badge = UILabel()
    private let picker = UIButton(type: .system)
    private let right = UIButton(type: .system)
    private let down = UIButton(type: .system)
    private let hide = UIButton(type: .system)
    private let more = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private let rule = UIView()
    private var visibleButtons: [UIButton] = []

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .secondarySystemBackground
      badge.textAlignment = .center
      badge.adjustsFontForContentSizeCategory = true
      badge.backgroundColor = .quaternarySystemFill
      badge.layer.cornerRadius = 3
      badge.clipsToBounds = true
      badge.isAccessibilityElement = true
      rule.isUserInteractionEnabled = false
      for view in [badge, picker, right, down, hide, more, close, rule] { addSubview(view) }
      picker.showsMenuAsPrimaryAction = true
      picker.contentHorizontalAlignment = .leading
      picker.titleLabel?.lineBreakMode = .byTruncatingTail
      picker.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] completion in
          completion(self?.controls?.tabActions() ?? [])
        }
      ])
      install(right, .splitRight)
      install(down, .splitDown)
      install(hide, .hide)
      install(close, .close)
      more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      more.accessibilityLabel = String(localized: "Pane Actions")
      more.showsMenuAsPrimaryAction = true
      updateFonts()
      let traits = [UITraitPreferredContentSizeCategory.self]
      registerForTraitChanges(traits) { (view: Self, _) in
        view.updateFonts()
        view.setNeedsLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func install(_ button: UIButton, _ action: PaneHeaderAction) {
      let image = UIImage(systemName: action.symbol)
      button.setImage(image, for: .normal)
      button.accessibilityLabel = action.title
      button.addAction(
        UIAction(title: action.title, image: image) { [weak self] _ in
          self?.controls?.perform(action)
        }, for: .primaryActionTriggered)
    }

    private func updateFonts() {
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
      picker.titleLabel?.font = .preferredFont(
        forTextStyle: .subheadline, compatibleWith: traitCollection)
      let symbols = UIImage.SymbolConfiguration(font: font)
      for button in [picker, right, down, hide, more, close] {
        button.setPreferredSymbolConfiguration(symbols, forImageIn: .normal)
      }
    }

    func show(_ next: PaneHeaderControls) {
      let previous = controls?.state
      controls = next
      let state = next.state
      guard state != previous else { return }
      if previous?.id != state.id || previous?.canClose != state.canClose {
        let available = state.canClose ? [right, down, hide] : [right, down]
        let commands = available.map { button in
          let action: UIActionHandler = { [weak button] _ in
            button?.sendActions(for: .primaryActionTriggered)
          }
          return UIAction(
            title: button.accessibilityLabel ?? "", image: button.image(for: .normal),
            handler: action)
        }
        more.menu = UIMenu(children: commands)
        picker.accessibilityIdentifier = "workspace-pane-tab-\(state.id)"
        more.accessibilityIdentifier = "workspace-pane-actions-\(state.id)"
        hide.accessibilityIdentifier = "workspace-pane-hide-\(state.id)"
        close.accessibilityIdentifier = "workspace-pane-close-\(state.id)"
      }
      if previous?.focused != state.focused {
        rule.backgroundColor = state.focused ? tintColor : .separator
        if state.focused {
          picker.accessibilityTraits.insert(.selected)
        } else {
          picker.accessibilityTraits.remove(.selected)
        }
      }
      if previous?.title != state.title { picker.setTitle(" \(state.title)", for: .normal) }
      if previous?.symbol != state.symbol {
        picker.setImage(UIImage(systemName: state.symbol), for: .normal)
      }
      picker.accessibilityLabel = String(localized: "Pane \(state.number), \(state.title)")
      picker.accessibilityHint = String(localized: "Choose a tab for pane \(state.number)")
      badge.text = String(state.number)
      badge.accessibilityLabel = String(localized: "Pane \(state.number)")
      more.accessibilityHint = String(localized: "Actions for pane \(state.number)")
      close.accessibilityLabel = state.closeLabel
      close.accessibilityHint =
        state.canClose ? nil : String(localized: "Close this pane and keep the session tab open")
      hide.accessibilityHint = String(localized: "Hide pane \(state.number) and keep its tab open")
      setNeedsLayout()
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      if controls?.state.focused == true { rule.backgroundColor = tintColor }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let state = controls?.state else { return }
      let collapsed =
        bounds.width < 280 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      let buttons =
        collapsed
        ? [more, close] : (state.canClose ? [right, down, hide, close] : [right, down, close])
      if buttons != visibleButtons {
        visibleButtons = buttons
        for button in [right, down, hide, more, close] {
          button.isHidden = !buttons.contains(button)
        }
        accessibilityElements = [badge, picker] + buttons
      }
      let frames = PaneHeaderFrames(
        bounds: bounds, badgeSize: badge.intrinsicContentSize, actionCount: buttons.count,
        mirrored: effectiveUserInterfaceLayoutDirection == .rightToLeft)
      badge.frame = frames.badge
      picker.frame = frames.picker
      for (index, button) in buttons.enumerated() { button.frame = frames.action(at: index) }
      rule.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
    }
  }
#endif
