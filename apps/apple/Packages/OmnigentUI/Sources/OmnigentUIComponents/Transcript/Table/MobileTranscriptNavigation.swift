import OmnigentPlatform

#if os(iOS)

  import UIKit

  struct MobileTranscriptNavigation {
    let rail: TurnRail
    let tracker: ScrollTopTracker
    let hasMoreHistory: Bool
    let isLoading: Bool
    let first: () -> Void
    let pill: TranscriptTablePill
    let keys: TranscriptTableKeys
    let previous: () -> Void
    let next: () -> Void
    let latest: () -> Void

    func apply(_ view: Buttons, in environment: NativeViewContext) {
      view.turns.mount(rail, in: view, environment: environment)
      view.firstAction = first
      view.previousAction = previous
      view.nextAction = next
      view.latestAction = latest
      view.show(
        top: tracker.isShown(hasMoreHistory: hasMoreHistory), loading: isLoading, pill: pill.pill,
        steps: keys.hasUserMessages, environment: environment)
    }

    final class Buttons: UIView {
      let turns = TurnRailSurface(frame: .zero)
      var firstAction: () -> Void = {}
      var previousAction: () -> Void = {}
      var nextAction: () -> Void = {}
      var latestAction: () -> Void = {}
      private let oldest = UIButton(type: .system)
      private let stepper = UIView()
      private let earlier = UIButton(type: .system)
      private let later = UIButton(type: .system)
      private let newest = UIButton(type: .system)
      private let unread = UIView()
      private var displayed: TranscriptFollow.Pill?
      private var titleFont: UIFont?

      override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        accessibilityContainerType = .semanticGroup
        shouldGroupAccessibilityChildren = true
        stepper.isAccessibilityElement = false
        stepper.shouldGroupAccessibilityChildren = true
        stepper.accessibilityContainerType = .semanticGroup
        stepper.accessibilityIdentifier = "transcript-message-stepper"
        configure(oldest, symbol: "arrow.up")
        oldest.accessibilityIdentifier = "transcript-jump-top"
        oldest.layer.opacity = 0
        oldest.isHidden = true
        oldest.isUserInteractionEnabled = false
        oldest.addAction(
          UIAction { [weak self] _ in self?.firstAction() }, for: .primaryActionTriggered)
        addSubview(oldest)
        addSubview(stepper)
        configure(earlier, symbol: "chevron.up")
        configure(later, symbol: "chevron.down")
        configure(newest, symbol: "arrow.down")
        stepper.addSubview(earlier)
        stepper.addSubview(later)
        stepper.accessibilityElements = [earlier, later]
        insertSubview(newest, belowSubview: stepper)
        newest.accessibilityIdentifier = "jump-to-latest"
        earlier.addAction(
          UIAction { [weak self] _ in self?.previousAction() }, for: .primaryActionTriggered)
        later.addAction(
          UIAction { [weak self] _ in self?.nextAction() }, for: .primaryActionTriggered)
        newest.addAction(
          UIAction { [weak self] _ in self?.latestAction() }, for: .primaryActionTriggered)
        unread.isUserInteractionEnabled = false
        unread.isAccessibilityElement = false
        unread.layer.cornerRadius = 3
        newest.addSubview(unread)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      private func configure(_ button: UIButton, symbol: String) {
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: symbol)
        config.imagePadding = Theme.Spacing.small
        config.contentInsets = .zero
        config.baseForegroundColor = .label
        config.preferredSymbolConfigurationForImage = .init(textStyle: .body, scale: .medium)
        button.configuration = config
      }

      func show(
        top: Bool, loading: Bool, pill: TranscriptFollow.Pill, steps: Bool,
        environment: NativeViewContext
      ) {
        oldest.accessibilityLabel = String(
          localized: "Jump to the first message", locale: environment.locale)
        if oldest.configuration?.showsActivityIndicator != (top && loading) {
          oldest.configuration?.showsActivityIndicator = top && loading
        }
        earlier.accessibilityLabel = String(
          localized: "Previous user message", locale: environment.locale)
        later.accessibilityLabel = String(
          localized: "Next user message", locale: environment.locale)
        newest.accessibilityLabel = String(
          localized: "Jump to latest message", locale: environment.locale)
        newest.accessibilityValue =
          pill.hasUnseenOutput ? String(localized: "New output", locale: environment.locale) : ""
        unread.backgroundColor = Theme.running.resolve(in: environment)
        if oldest.isUserInteractionEnabled != top || stepper.isHidden == steps
          || displayed?.isShown != pill.isShown
        {
          stepper.isHidden = !steps
          if oldest.isUserInteractionEnabled != top {
            showTop(top, animated: Theme.Motion.isEnabled && !environment.accessibilityReduceMotion)
          }
          var order = top ? [oldest] : []
          if steps { order.append(contentsOf: [earlier, later]) }
          if pill.isShown { order.append(newest) }
          accessibilityElements = order
        }
        showLatest(pill, environment: environment)
      }

      private func showLatest(_ pill: TranscriptFollow.Pill, environment: NativeViewContext) {
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        let font = UIFont.systemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .medium)
        guard displayed != pill || titleFont != font else { return }
        titleFont = font
        displayed = pill
        newest.isHidden = !pill.isShown
        unread.isHidden = !pill.hasUnseenOutput
        var configuration = newest.configuration
        configuration?.preferredSymbolConfigurationForImage = .init(
          textStyle: .callout, scale: .small)
        let titleAttributes = UIConfigurationTextAttributesTransformer { attributes in
          var attributes = attributes
          attributes.font = font
          return attributes
        }
        configuration?.titleTextAttributesTransformer = titleAttributes
        configuration?.title = pill.title
        configuration?.contentInsets = .init(
          top: Theme.Spacing.small, leading: Theme.Spacing.medium + (pill.hasUnseenOutput ? 10 : 0),
          bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
        newest.configuration = configuration
        setNeedsLayout()
      }

      private func showTop(_ visible: Bool, animated: Bool) {
        // Changing a glass button's enabled state rebuilds its appearance on the first scroll.
        let layer = oldest.layer
        let start = oldest.isHidden ? 0 : layer.presentation()?.opacity ?? layer.opacity
        let end: Float = visible ? 1 : 0
        oldest.isUserInteractionEnabled = visible
        layer.removeAnimation(forKey: "jumpToTop")
        // Unhide while transparent so UIKit can defer preparing the glass until display.
        if visible { oldest.isHidden = false }
        layer.opacity = end
        guard animated, UIView.areAnimationsEnabled, start != end else {
          if !visible { oldest.isHidden = true }
          return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = start
        fade.toValue = end
        fade.duration = Theme.Motion.feedback
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        if !visible {
          CATransaction.setCompletionBlock { [weak oldest] in
            MainActor.assumeIsolated {
              if let oldest, !oldest.isUserInteractionEnabled { oldest.isHidden = true }
            }
          }
        }
        layer.add(fade, forKey: "jumpToTop")
        CATransaction.commit()
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        turns.frame = bounds
        // The standard glass surrounds its 44-point label with a seven-point inset.
        let width = Theme.Control.target + 14
        let inset = Theme.Spacing.medium
        let target = Theme.Control.target
        oldest.frame = CGRect(
          x: (bounds.width - target) / 2, y: Theme.Spacing.small, width: target, height: target)
        let trailing =
          effectiveUserInterfaceLayoutDirection == .rightToLeft
          ? inset : bounds.width - inset - width
        let lower = bounds.height - inset - width
        stepper.frame = CGRect(
          x: trailing, y: lower - width - Theme.Spacing.small,
          width: width, height: 2 * width + Theme.Spacing.small)
        earlier.frame = CGRect(origin: .zero, size: CGSize(width: width, height: width))
        later.frame = earlier.frame.offsetBy(dx: 0, dy: width + Theme.Spacing.small)
        let fit = newest.sizeThatFits(bounds.size)
        let size = CGSize(
          width: min(bounds.width, fit.width), height: max(Theme.Control.target, fit.height))
        newest.frame = CGRect(
          x: (bounds.width - size.width) / 2, y: bounds.height - inset - size.height,
          width: size.width, height: size.height)
        unread.frame = CGRect(
          x: effectiveUserInterfaceLayoutDirection == .rightToLeft ? size.width - inset - 6 : inset,
          y: (size.height - 6) / 2, width: 6, height: 6)
      }

      override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === stepper ? nil : hit
      }
    }
  }
#endif
