#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacAuthBanner: NSViewRepresentable {
    let banner: AuthBanner
    let title: String?
    let retry: (@MainActor () -> Void)?

    func makeNSView(context: Context) -> Banner { Banner(frame: .zero) }

    func updateNSView(_ view: Banner, context: Context) {
      view.update(banner, title: title, retry: retry, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Banner, context: Context) -> CGSize? {
      let width = max(0, proposal.width ?? AuthMetrics.cardWidth)
      return CGSize(width: width, height: nsView.height(for: width))
    }

    final class Banner: NSView {
      private let icon = NSImageView()
      private let headline = NSTextField(wrappingLabelWithString: "")
      private let detail = NSTextField(wrappingLabelWithString: "")
      private let reasonCaption = NSTextField(
        wrappingLabelWithString: String(localized: "The server said:"))
      private let reasonBox = NSView()
      private let reason = NSTextField(wrappingLabelWithString: "")
      private let button = NSButton(title: String(localized: "Retry"), target: nil, action: nil)
      private var retry: (@MainActor () -> Void)?
      private var banner: AuthBanner?
      private var title: String?
      private var isError = false

      override var isFlipped: Bool { true }

      override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = AuthMetrics.radius
        layer?.borderWidth = 0.5
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        icon.setAccessibilityElement(false)
        detail.font = .preferredFont(forTextStyle: .callout)
        detail.textColor = .secondaryLabelColor
        reasonCaption.font = .preferredFont(forTextStyle: .caption1)
        reasonCaption.textColor = .secondaryLabelColor
        reason.font = .monospacedSystemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        reason.isSelectable = true
        reason.setAccessibilityIdentifier("auth.server-reason")
        reason.cell?.setAccessibilityIdentifier("auth.server-reason")
        reasonBox.wantsLayer = true
        reasonBox.layer?.cornerRadius = 6
        reasonBox.addSubview(reason)
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(performRetry)
        button.setAccessibilityIdentifier("auth.retry")
        button.cell?.setAccessibilityIdentifier("auth.retry")
        for child in [icon, headline, detail, reasonCaption, reasonBox, button] as [NSView] {
          addSubview(child)
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func update(
        _ value: AuthBanner, title override: String?, retry action: (@MainActor () -> Void)?,
        environment: EnvironmentValues
      ) {
        let direction: NSUserInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        let directionChanged = direction != userInterfaceLayoutDirection
        let retryChanged = (retry == nil) != (action == nil)
        retry = action
        button.isEnabled = environment.isEnabled
        guard banner != value || title != override || retryChanged || directionChanged else {
          return
        }
        banner = value
        title = override
        userInterfaceLayoutDirection = direction
        for label in [headline, detail, reasonCaption, reason] {
          label.alignment = direction == .rightToLeft ? .right : .left
        }
        let symbol: String
        switch value {
        case .notice(let text):
          isError = false
          symbol = "info.circle.fill"
          headline.stringValue = ServerText.escaped(text)
          detail.isHidden = true
          reasonBox.isHidden = true
          button.isHidden = true
          setAccessibilityLabel(headline.stringValue)
          setAccessibilityChildren([])
          setAccessibilityIdentifier("auth.notice")
        case .error(let error):
          isError = true
          symbol = error.symbol
          headline.stringValue = override ?? error.title
          detail.stringValue = error.detail.map { ServerText.escaped($0) } ?? ""
          detail.isHidden = detail.stringValue.isEmpty
          let reasonText = error.refusalReason.map { ServerText.escaped($0) } ?? ""
          if reason.stringValue != reasonText { reason.stringValue = reasonText }
          reasonBox.isHidden = reasonText.isEmpty
          button.isHidden = !error.isRetryable || action == nil
          setAccessibilityLabel(nil)
          updateErrorAccessibility()
          setAccessibilityIdentifier("auth.error")
        }
        reasonCaption.isHidden = reasonBox.isHidden
        headline.font = .systemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
          weight: isError ? .semibold : .regular)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = isError ? .systemRed : .secondaryLabelColor
        updateColors()
        needsLayout = true
      }

      private func updateErrorAccessibility() {
        var children = [headline]
        if !detail.isHidden { children.append(detail) }
        if !reasonBox.isHidden { children.append(contentsOf: [reasonCaption, reason]) }
        setAccessibilityChildren(children as [NSView] + (button.isHidden ? [] : [button]))
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
      }

      private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          layer?.backgroundColor =
            (isError ? NSColor.systemRed.withAlphaComponent(0.08) : .controlBackgroundColor).cgColor
          layer?.borderColor =
            (isError ? NSColor.systemRed.withAlphaComponent(0.25) : .separatorColor).cgColor
          reasonBox.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
      }

      @objc private func performRetry() { retry?() }

      func height(for width: CGFloat) -> CGFloat { arrange(width: width, place: false) }

      override func layout() {
        super.layout()
        _ = arrange(width: bounds.width, place: true)
      }

      private func arrange(width: CGFloat, place: Bool) -> CGFloat {
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let inner = max(0, width - 24)
        let column = max(0, inner - 24)
        let textOrigin: CGFloat = rtl ? 12 : 36
        let headHeight = headline.authHeight(at: column)
        var top: CGFloat = 12
        if place {
          icon.frame = NSRect(x: rtl ? width - 28 : 12, y: top, width: 16, height: 16)
          headline.frame = NSRect(x: textOrigin, y: top, width: column, height: headHeight)
        }
        top += headHeight
        if !detail.isHidden {
          let height = detail.authHeight(at: column)
          if place {
            detail.frame = NSRect(x: textOrigin, y: top + 4, width: column, height: height)
          }
          top += 4 + height
        }
        top = max(top, 28)
        if !reasonBox.isHidden {
          let captionHeight = reasonCaption.authHeight(at: inner)
          let textWidth = max(0, inner - 16)
          let textHeight = reason.authHeight(at: textWidth)
          if place {
            reasonCaption.frame = NSRect(x: 12, y: top + 8, width: inner, height: captionHeight)
            reasonBox.frame = NSRect(
              x: 12, y: top + 12 + captionHeight, width: inner, height: textHeight + 16)
            reason.frame = NSRect(x: 8, y: 8, width: textWidth, height: textHeight)
          }
          top += 28 + captionHeight + textHeight
        }
        if !button.isHidden {
          let size = button.fittingSize
          let buttonWidth = min(inner, size.width)
          if place {
            button.frame = NSRect(
              x: rtl ? 12 : width - 12 - buttonWidth, y: top + 8, width: buttonWidth,
              height: size.height)
          }
          top += 8 + size.height
        }
        return top + 12
      }
    }
  }

  extension NSTextField {
    func authHeight(at width: CGFloat) -> CGFloat {
      let space = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return ceil(cell?.cellSize(forBounds: space).height ?? intrinsicContentSize.height)
    }
  }
#endif
