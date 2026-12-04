#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacTerminalStatusView: NSView {
    private enum Presentation: Equatable {
      case quiet, connecting
      case reconnecting(wasAttached: Bool)
      case card(TerminalStatusCard)

      init(_ state: TerminalConnectionState, wasAttached: Bool) {
        switch state {
        case .idle, .attached: self = .quiet
        case .connecting: self = .connecting
        case .reconnecting: self = .reconnecting(wasAttached: wasAttached)
        case .closed, .failed: self = TerminalStatusCard(state).map(Self.card) ?? .quiet
        }
      }
    }

    private var presentation = Presentation.quiet
    private var grace: Task<Void, Never>?
    private var panel: NSVisualEffectView?
    private var retryAction: (() -> Void)?
    private weak var retryButton: NSButton?
    var isRetryEnabled = true {
      didSet {
        if isRetryEnabled != oldValue { retryButton?.isEnabled = isRetryEnabled }
      }
    }

    func show(_ state: TerminalConnectionState, wasAttached: Bool, retry: @escaping () -> Void) {
      retryAction = retry
      let next = Presentation(state, wasAttached: wasAttached)
      guard next != presentation else { return }
      presentation = next
      updatePresentation()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if case .reconnecting(wasAttached: true) = presentation { updatePresentation() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point), hit is NSButton else { return nil }
      return hit
    }

    private func updatePresentation() {
      grace?.cancel()
      grace = nil
      panel?.removeFromSuperview()
      panel = nil
      retryButton = nil
      switch presentation {
      case .quiet: break
      case .connecting:
        let label = NSTextField(labelWithString: String(localized: "Connecting…"))
        install([spinner(small: false), label], spacing: 8, padding: 14, radius: 12)
      case .reconnecting(wasAttached: false):
        showReconnect()
      case .reconnecting(wasAttached: true):
        guard unsafe window != nil else { return }
        grace = Task { [weak self] in
          do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
          self?.showReconnect()
        }
      case .card(let card):
        showCard(card)
      }
    }

    private func showReconnect() {
      let label = NSTextField(
        wrappingLabelWithString: String(localized: "Reconnecting to the host…"))
      label.font = .preferredFont(forTextStyle: .callout)
      let retry = button(String(localized: "Retry"))
      install(
        [spinner(small: true), label, retry], spacing: 8, padding: 8, radius: 18, atBottom: true)
    }

    private func showCard(_ card: TerminalStatusCard) {
      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: card.symbol, accessibilityDescription: nil)
      icon.symbolConfiguration = NSImage.SymbolConfiguration(textStyle: .title2)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      let title = NSTextField(wrappingLabelWithString: card.title)
      title.font = .preferredFont(forTextStyle: .headline)
      title.alignment = .center
      let detail = NSTextField(wrappingLabelWithString: card.detail)
      detail.font = .preferredFont(forTextStyle: .callout)
      detail.textColor = .secondaryLabelColor
      detail.alignment = .center
      var elements: [NSView] = [icon, title, detail]
      if card.canRetry {
        let retry = button(String(localized: "Reattach"))
        retry.bezelColor = .controlAccentColor
        retry.setAccessibilityIdentifier("terminal-reattach")
        retry.cell?.setAccessibilityIdentifier("terminal-reattach")
        elements.append(retry)
      }
      install(elements, spacing: 10, padding: 20, radius: 14, isCard: true)
    }

    private func install(
      _ elements: [NSView], spacing: CGFloat, padding: CGFloat, radius: CGFloat,
      atBottom: Bool = false, isCard: Bool = false
    ) {
      let backdrop = NSVisualEffectView()
      backdrop.material = .popover
      backdrop.blendingMode = .withinWindow
      backdrop.wantsLayer = true
      backdrop.layer?.cornerRadius = radius
      backdrop.layer?.masksToBounds = true
      backdrop.setAccessibilityElement(true)
      backdrop.setAccessibilityRole(.group)
      if isCard { backdrop.setAccessibilityIdentifier("terminal-status-card") }
      backdrop.translatesAutoresizingMaskIntoConstraints = false
      addSubview(backdrop)

      let stack = NSStackView(views: elements)
      stack.orientation = atBottom ? .horizontal : .vertical
      stack.alignment = atBottom ? .centerY : .centerX
      stack.detachesHiddenViews = false
      stack.spacing = spacing
      stack.edgeInsets = NSEdgeInsets(top: padding, left: padding, bottom: padding, right: padding)
      stack.translatesAutoresizingMaskIntoConstraints = false
      backdrop.addSubview(stack)

      var constraints = [
        stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
        stack.topAnchor.constraint(equalTo: backdrop.topAnchor),
        stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        backdrop.centerXAnchor.constraint(equalTo: centerXAnchor),
        backdrop.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
        atBottom
          ? backdrop.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
          : backdrop.centerYAnchor.constraint(equalTo: centerYAnchor),
      ]
      if isCard {
        let ideal = backdrop.widthAnchor.constraint(equalToConstant: 360)
        ideal.priority = .defaultHigh
        constraints.append(ideal)
        for label in elements.compactMap({ $0 as? NSTextField }) {
          constraints.append(
            label.widthAnchor.constraint(
              lessThanOrEqualTo: backdrop.widthAnchor, constant: -2 * padding))
        }
      }
      NSLayoutConstraint.activate(constraints)
      panel = backdrop
    }

    private func spinner(small: Bool) -> NSProgressIndicator {
      let indicator = NSProgressIndicator()
      indicator.style = .spinning
      indicator.controlSize = small ? .small : .regular
      indicator.setAccessibilityElement(false)
      indicator.startAnimation(nil)
      return indicator
    }

    private func button(_ title: String) -> NSButton {
      let button = NSButton(title: title, target: self, action: #selector(retry(_:)))
      button.bezelStyle = .push
      button.isEnabled = isRetryEnabled
      retryButton = button
      return button
    }

    @objc private func retry(_ sender: NSButton) {
      guard isRetryEnabled, sender === retryButton else { return }
      retryAction?()
    }
  }
#endif
