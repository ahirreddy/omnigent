#if os(iOS)
  import SwiftUI
  import UIKit

  /// The native transcript's navigation actions, with the same global shortcuts as the other renderer.
  struct MobileTranscriptNavigation: View {
    let pill: TranscriptTablePill
    let keys: TranscriptTableKeys
    let previous: () -> Void
    let next: () -> Void
    let latest: () -> Void

    var body: some View {
      NavigationButtons(
        pill: pill.pill, showsSteps: keys.hasUserMessages, previous: previous, next: next,
        latest: latest
      )
      .modifier(
        MessageNavigationKeys(isEnabled: keys.hasUserMessages, previous: previous, next: next))
    }
  }

  private struct NavigationButtons: UIViewRepresentable {
    let pill: TranscriptFollow.Pill
    let showsSteps: Bool
    let previous: () -> Void
    let next: () -> Void
    let latest: () -> Void

    func makeUIView(context: Context) -> Buttons { Buttons(frame: .zero) }

    func updateUIView(_ view: Buttons, context: Context) {
      view.previousAction = previous
      view.nextAction = next
      view.latestAction = latest
      view.show(pill: pill, steps: showsSteps, environment: context.environment)
    }

    final class Buttons: UIView {
      var previousAction: () -> Void = {}
      var nextAction: () -> Void = {}
      var latestAction: () -> Void = {}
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

      func show(pill: TranscriptFollow.Pill, steps: Bool, environment: EnvironmentValues) {
        earlier.accessibilityLabel = String(
          localized: "Previous user message", locale: environment.locale)
        later.accessibilityLabel = String(
          localized: "Next user message", locale: environment.locale)
        newest.accessibilityLabel = String(
          localized: "Jump to latest message", locale: environment.locale)
        newest.accessibilityValue =
          pill.hasUnseenOutput ? String(localized: "New output", locale: environment.locale) : ""
        unread.backgroundColor = UIColor(Theme.running.resolve(in: environment))
        if stepper.isHidden == steps || displayed?.isShown != pill.isShown {
          stepper.isHidden = !steps
          accessibilityElements = (steps ? [earlier, later] : []) + (pill.isShown ? [newest] : [])
        }
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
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

      override func layoutSubviews() {
        super.layoutSubviews()
        // The standard glass surrounds its 44-point label with a seven-point inset.
        let width = Theme.Control.target + 14
        let inset = Theme.Spacing.medium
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
