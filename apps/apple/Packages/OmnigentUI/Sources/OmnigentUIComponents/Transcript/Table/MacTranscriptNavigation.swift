import OmnigentPlatform

#if os(macOS)
  import AppKit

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
