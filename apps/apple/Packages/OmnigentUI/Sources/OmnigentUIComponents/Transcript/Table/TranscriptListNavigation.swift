#if os(macOS) || os(iOS)
  import OmnigentPlatform
#endif

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS)
  /// The table's transient navigation buttons share their reveal and follow rules with the stack.
  struct MacTranscriptNavigation {
    let rail: TurnRail
    let model: TranscriptTablePill
    let feed: TranscriptScrollFeed
    let keys: TranscriptTableKeys
    let step: (TranscriptNavigation.Direction) -> Void
    let hasMoreHistory: Bool
    let isLoading: Bool
    let first: () -> Void
    let latest: () -> Void
    let tracker: ScrollTopTracker

    func apply(_ view: Buttons, in environment: NativeViewContext) {
      view.turns.mount(rail, in: view, environment: environment)
      feed.offsetChanged = tracker.scrolled
      feed.scrollPhaseChanged = tracker.phaseChanged
      view.hover = tracker.hover
      view.step = keys.hasUserMessages && environment.isEnabled ? step : nil
      view.first = first
      view.latest = latest
      view.show(
        top: tracker.isShown(hasMoreHistory: hasMoreHistory), loading: isLoading, pill: model.pill,
        environment: environment)
    }

    final class Buttons: NSView {
      let turns = TurnRailSurface(frame: .zero)
      var hover: ((Bool) -> Void)?
      var step: ((TranscriptNavigation.Direction) -> Void)?
      var first: (() -> Void)?
      var latest: (() -> Void)?
      private var band: NSTrackingArea?
      private var topButton: NSButton?
      private var latestButton: NSButton?
      private var progress: NSProgressIndicator?
      private var displayed: TranscriptFollow.Pill?
      private var language: Locale?
      private var tint: NSColor?
      private var showsTop = false
      override var isFlipped: Bool { true }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let step, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty,
          event.modifierFlags.intersection([.command, .option, .control, .shift]) == [
            .command, .option,
          ]
        {
          switch event.specialKey {
          case .upArrow:
            step(.previous)
            return true
          case .downArrow:
            step(.next)
            return true
          default: break
          }
        }
        return super.performKeyEquivalent(with: event)
      }

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let rect = NSRect(
          x: 0, y: 0, width: bounds.width, height: min(bounds.height, ScrollTopReveal.band))
        guard band?.rect != rect else { return }
        if let band { removeTrackingArea(band) }
        let area = NSTrackingArea(
          rect: rect, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        band = area
      }

      override func mouseEntered(with event: NSEvent) { hover?(true) }
      override func mouseExited(with event: NSEvent) { hover?(false) }

      func show(
        top: Bool, loading: Bool, pill: TranscriptFollow.Pill, environment: NativeViewContext
      ) {
        showFirst(top, loading: loading, environment: environment)
        showLatest(pill, environment: environment)
        language = environment.locale
        displayed = pill
      }

      private func showFirst(_ top: Bool, loading: Bool, environment: NativeViewContext) {
        let locale = environment.locale
        // Prepare the glass bezel before the first scroll through a multi-message chat.
        if topButton == nil, top || (step != nil && !environment.isTabContentHidden) {
          let button = makeButton(
            "transcript-jump-top", symbol: "arrow.up", action: #selector(goFirst))
          button.imagePosition = .imageOnly
          button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .semibold)
          button.alphaValue = 0
          button.cell?.setAccessibilityElement(top)
          topButton = button
        }
        if let button = topButton {
          if language != locale || button.toolTip == nil {
            let title = String(localized: "Jump to the first message", locale: locale)
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.cell?.setAccessibilityLabel(title)
          }
          showProgress(loading && top, on: button)
          if top != showsTop {
            showsTop = top
            button.isEnabled = top
            button.cell?.setAccessibilityElement(top)
            if top { button.isHidden = false }
            NSAnimationContext.runAnimationGroup { animation in
              animation.duration =
                Theme.Motion.isEnabled && !environment.accessibilityReduceMotion ? 0.15 : 0
              button.animator().alphaValue = top ? 1 : 0
            } completionHandler: { [weak self, weak button] in
              MainActor.assumeIsolated {
                if self?.showsTop == false { button?.isHidden = true }
              }
            }
          }
        }
      }

      private func showProgress(_ spins: Bool, on button: NSButton) {
        if spins, progress == nil {
          let spinner = NSProgressIndicator()
          spinner.style = .spinning
          spinner.controlSize = .small
          spinner.isDisplayedWhenStopped = false
          spinner.isHidden = true
          spinner.setAccessibilityElement(false)
          spinner.sizeToFit()
          button.addSubview(spinner)
          progress = spinner
        }
        if let progress, progress.isHidden == spins {
          if spins { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        }
        button.imagePosition = spins ? .noImage : .imageOnly
      }

      private func showLatest(_ pill: TranscriptFollow.Pill, environment: NativeViewContext) {
        let locale = environment.locale
        if pill.isShown, latestButton == nil {
          latestButton = makeButton(
            "jump-to-latest", symbol: "arrow.down", action: #selector(goLatest))
        }
        if let button = latestButton {
          let color = Theme.running.resolve(in: environment)
          if displayed != pill || language != locale || color != tint {
            let label = String(localized: "Jump to latest message", locale: locale)
            let value = pill.hasUnseenOutput ? String(localized: "New output", locale: locale) : ""
            button.setAccessibilityLabel(label)
            button.cell?.setAccessibilityLabel(label)
            button.setAccessibilityValue(value)
            button.cell?.setAccessibilityValue(value)
            let title = NSMutableAttributedString()
            if pill.hasUnseenOutput {
              title.append(NSAttributedString(string: "● ", attributes: [.foregroundColor: color]))
            }
            title.append(NSAttributedString(string: pill.title))
            button.attributedTitle = title
            button.isHidden = !pill.isShown
            tint = color
            needsLayout = true
          }
        }
      }

      private func makeButton(_ id: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: "", target: self, action: action)
        button.bezelStyle = .glass
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
        button.setAccessibilityIdentifier(id)
        button.cell?.setAccessibilityIdentifier(id)
        button.isHidden = true
        addSubview(button)
        needsLayout = true
        return button
      }

      override func layout() {
        super.layout()
        turns.frame = bounds
        if let topButton {
          topButton.frame = NSRect(
            x: (bounds.width - 28) / 2, y: Theme.Spacing.small, width: 28, height: 28)
          if let progress {
            progress.setFrameOrigin(
              NSPoint(x: (28 - progress.frame.width) / 2, y: (28 - progress.frame.height) / 2))
          }
        }
        if let latestButton {
          let width = min(bounds.width, latestButton.intrinsicContentSize.width)
          let height = Theme.Control.target
          latestButton.frame = NSRect(
            x: (bounds.width - width) / 2, y: bounds.height - Theme.Spacing.medium - height,
            width: width, height: height)
        }
      }

      override func hitTest(_ point: NSPoint) -> NSView? {
        let point = convert(point, from: unsafe superview)
        if showsTop, let topButton, topButton.frame.contains(point) { return topButton }
        if let latestButton, !latestButton.isHidden, latestButton.frame.contains(point) {
          return latestButton
        }
        return turns.hitTest(point)
      }

      @objc private func goFirst() { first?() }
      @objc private func goLatest() { latest?() }
    }
  }
#endif

// MARK: - MobileTranscriptNavigation

#if os(iOS)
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

// MARK: - TranscriptAccessibleHistory

#if os(macOS)
  /// The table's historical accessibility children. Only mounted cells contribute native controls.
  /// A stand-in's label is formatted when requested and retained for its row's current version.
  struct TranscriptAccessibleHistory<Element> {
    private var order: [String] = []
    private var byID: [String: Element] = [:]
    private var proxies: [Element?] = []
    private var labels: [String: (version: Int, text: String?)] = [:]

    mutating func children(
      ids: [String], mounted: [Int: [Element]], makeProxy: (String) -> Element
    ) -> [Element] {
      if ids != order {
        var retained: [String: Element] = [:]
        retained.reserveCapacity(ids.count)
        proxies = ids.map { id in
          guard id != TranscriptTableRow.headerID, id != TranscriptTableRow.footerID else {
            return nil
          }
          let child = byID[id] ?? makeProxy(id)
          retained[id] = child
          return child
        }
        byID = retained
        order = ids
      }
      var children: [Element] = []
      children.reserveCapacity(ids.count)
      for index in proxies.indices {
        if let controls = mounted[index] {
          children.append(contentsOf: controls)
        } else if let child = proxies[index] {
          children.append(child)
        }
      }
      return children
    }

    mutating func label(for id: String, version: Int, read: () -> String?) -> String? {
      if let previous = labels[id], previous.version == version { return previous.text }
      let text = read()
      labels[id] = (version, text)
      return text
    }

    /// A later insertion can reuse a removed ID with version zero.
    mutating func removed(_ id: String) {
      labels[id] = nil
    }
  }
#endif
