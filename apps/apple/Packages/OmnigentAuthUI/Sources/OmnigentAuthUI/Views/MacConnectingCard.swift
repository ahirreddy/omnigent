#if os(macOS)
  import AppKit
  import SwiftUI

  /// The discovery and account-confirmation surface shares the connection flow's title, host and cancellation.
  struct MacConnectingCard: NSViewRepresentable {
    let title: String
    let host: String
    let cancel: @MainActor () -> Void

    func makeNSView(context: Context) -> Card { Card(frame: .zero) }

    func updateNSView(_ view: Card, context: Context) {
      view.update(title: title, host: host, environment: context.environment, cancel: cancel)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Card, context: Context) -> CGSize? {
      let width = min(AuthMetrics.cardWidth, max(0, proposal.width ?? AuthMetrics.cardWidth))
      return CGSize(width: width, height: nsView.height(for: width))
    }

    final class Card: NSView {
      private let progress = NSProgressIndicator()
      private let heading = NSTextField(wrappingLabelWithString: "")
      private let hostname = NSTextField(wrappingLabelWithString: "")
      private let button = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
      private var stacked = false
      private var cancel: (@MainActor () -> Void)?

      override var isFlipped: Bool { true }

      override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("auth.connecting")
        progress.style = .spinning
        progress.controlSize = .large
        progress.isIndeterminate = true
        heading.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        heading.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
        hostname.font = .preferredFont(forTextStyle: .callout)
        hostname.textColor = .secondaryLabelColor
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.target = self
        button.action = #selector(cancelConnection)
        button.keyEquivalent = "\u{1b}"
        button.keyEquivalentModifierMask = []
        button.setAccessibilityIdentifier("auth.cancel")
        button.cell?.setAccessibilityIdentifier("auth.cancel")
        for child in [progress, heading, hostname, button] as [NSView] {
          addSubview(child)
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if unsafe window == nil {
          progress.stopAnimation(nil)
        } else {
          progress.startAnimation(nil)
        }
      }

      func update(
        title: String, host: String, environment: EnvironmentValues,
        cancel: @escaping @MainActor () -> Void
      ) {
        self.cancel = cancel
        button.isEnabled = environment.isEnabled
        let direction: NSUserInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let compact = environment.horizontalSizeClass == .compact
        guard
          heading.stringValue != title || hostname.stringValue != host
            || userInterfaceLayoutDirection != direction || stacked != compact
        else { return }
        heading.stringValue = title
        progress.setAccessibilityLabel(title)
        hostname.stringValue = host
        userInterfaceLayoutDirection = direction
        heading.alignment = direction == .rightToLeft ? .right : .left
        hostname.alignment = heading.alignment
        stacked = compact
        needsLayout = true
      }

      private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        let space = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
        return ceil(
          label.cell?.cellSize(forBounds: space).height ?? label.intrinsicContentSize.height)
      }

      func height(for width: CGFloat) -> CGFloat {
        36 + 10 + height(of: heading, width: width) + 10 + height(of: hostname, width: width)
          + AuthMetrics.sectionSpacing + button.intrinsicContentSize.height
      }

      override func layout() {
        super.layout()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let width = bounds.width
        let indicator = progress.intrinsicContentSize
        progress.frame = CGRect(
          x: rtl ? width - indicator.width : 0, y: (36 - indicator.height) / 2,
          width: indicator.width, height: indicator.height)
        heading.frame = CGRect(x: 0, y: 46, width: width, height: height(of: heading, width: width))
        hostname.frame = CGRect(
          x: 0, y: heading.frame.maxY + 10, width: width, height: height(of: hostname, width: width)
        )
        let size = button.intrinsicContentSize
        let buttonWidth = stacked ? width : min(width, size.width + 12)
        button.frame = CGRect(
          x: rtl ? 0 : width - buttonWidth, y: hostname.frame.maxY + AuthMetrics.sectionSpacing,
          width: buttonWidth, height: size.height)
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if button.isEnabled, event.charactersIgnoringModifiers == ".",
          event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        {
          button.performClick(nil)
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      @objc private func cancelConnection() { cancel?() }
    }
  }
#endif
