#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The server name, address, version and authentication method above a form.
final class ServerSummary: AuthSurface {
  private let name = AuthLabel.authText()
  private let detail = AuthLabel.authText()
  private let symbol = AuthImageView()
  private var rtl = false
  private var nameHeight: CGFloat { ceil(name.intrinsicContentSize.height) }
  private var detailHeight: CGFloat { ceil(detail.intrinsicContentSize.height) }
  var height: CGFloat { max(32, nameHeight + 2 + detailHeight) + 24 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [name, detail, symbol] as [AuthPlatformView] { addSubview(view) }
    identify("auth.server-summary")
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = AuthMetrics.radius
      layer?.borderWidth = 0.5
      for field in [name, detail] {
        field.maximumNumberOfLines = 1
        field.setAccessibilityElement(false)
      }
      symbol.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
      symbol.contentTintColor = .secondaryLabelColor
      symbol.symbolConfiguration = .init(pointSize: 18, weight: .regular)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      applyColors()
    #else
      layer.cornerRadius = AuthMetrics.radius
      layer.borderWidth = 0.5
      backgroundColor = .secondarySystemBackground
      symbol.image = UIImage(systemName: "server.rack")
      symbol.contentMode = .scaleAspectFit
      symbol.tintColor = .secondaryLabel
      name.numberOfLines = 1
      detail.numberOfLines = 1
      isAccessibilityElement = true
    #endif
    name.lineBreakMode = .byTruncatingTail
    detail.lineBreakMode = .byTruncatingMiddle
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(_ server: ServerIdentity, in host: AuthView) {
    rtl = host.context.rtl
    var parts: [String] = []
    if server.displayName != server.hostLabel { parts.append(server.hostLabel) }
    if let version = server.serverVersion, !version.isEmpty {
      parts.append("v\(ServerText.escaped(version, limit: 32))")
    }
    if let mode = server.mode { parts.append(mode.displayName) }
    let description = parts.isEmpty ? server.hostLabel : parts.joined(separator: " · ")
    name.authConfigure(server.displayName, font: host.authFont(.headline), rtl: rtl)
    detail.authConfigure(description, font: host.authFont(.caption1), secondary: true, rtl: rtl)
    let label = "Server \(server.displayName), \(description)"
    #if os(macOS)
      setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
    requestLayout()
  }

  #if os(macOS)
    private func applyColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColors()
    }
    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      position()
    }
  #endif

  private func position() {
    let width = max(0, bounds.width - 68)
    let left: CGFloat = rtl ? 12 : 56
    symbol.frame = CGRect(
      x: rtl ? bounds.width - 44 : 12, y: (height - 32) / 2, width: 32, height: 32)
    name.frame = CGRect(x: left, y: 12, width: width, height: nameHeight)
    detail.frame = CGRect(x: left, y: 14 + nameHeight, width: width, height: detailHeight)
  }
}
