import AppKit
import OmnigentPlatform

struct AdvancedSettingsTab {
  let managed: ManagedPreferences

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    let snapshot = Result { () throws(ManagedPreferencesError) in try managed.servers() }
    let internalFeatures: String
    do {
      internalFeatures = try managed.internalFeaturesEnabled() ? "On" : "Off"
    } catch {
      internalFeatures = "Off (\(error.localizedSummary))"
    }
    return MacGeneralSettingsForm(in: context) { context in
      let locale = context.locale
      var rows: [NativeSettingsContent] = []
      switch snapshot {
      case .success(let snapshot) where snapshot.servers.isEmpty:
        rows.append(
          SettingsValueRow.content(
            String(localized: "No organization servers are configured.", locale: locale)))
      case .success(let snapshot):
        for server in snapshot.servers {
          rows.append(
            SettingsValueRow.content(server.displayName, value: server.url.absoluteString))
        }
        if let domain = snapshot.serversDomain {
          rows.append(
            SettingsValueRow.content(
              String(localized: "Source", locale: locale),
              value: snapshot.serversAreForced ? "\(domain) (profile)" : domain))
        }
      case .failure(let error):
        rows.append(
          SettingsValueRow.content(
            String(localized: "Ignored: \(error.localizedSummary)", locale: locale), error: true))
      }
      rows.append(
        SettingsValueRow.content(
          String(localized: "Internal features", locale: locale), value: internalFeatures))
      let reset = NativeSettingsContent(
        makeView: { ResetPositionRow() },
        update: { row, environment in row.apply(environment) },
        height: { row, _ in row.fittingSize.height })
      return [
        DesktopSettingsSection(
          "Managed by your organization", footer: "\(domainsFootnote)", rows: rows),
        DesktopSettingsSection("Troubleshooting", rows: [reset]),
      ]
    }
  }

  private var domainsFootnote: String {
    switch managed.domains.count {
    case 0: "No managed preference domain is read."
    case 1: "Read from the \(managed.domains[0]) preference domain."
    default: "Read from the \(managed.domains.formatted(.list(type: .and))) preference domains."
    }
  }
}

/// Long server names and URLs stack at narrow widths without dropping either value.
final class SettingsValueRow: NSView {
  static func content(
    _ title: String, value: String? = nil, error: Bool = false, selectable: Bool = false,
    lineBreakMode: NSLineBreakMode = .byWordWrapping
  ) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { SettingsValueRow() },
      update: { row, environment in
        row.apply(title, value: value, error: error, selectable: selectable, in: environment)
        row.value.lineBreakMode = lineBreakMode
        row.value.maximumNumberOfLines = lineBreakMode == .byTruncatingMiddle ? 1 : 0
      },
      height: { row, width in row.height(at: width) }
    )
  }

  private let title = NSTextField(wrappingLabelWithString: "")
  private let value = NSTextField(wrappingLabelWithString: "")
  private var rtl = false
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: .zero)
    addSubview(title)
    addSubview(value)
    title.setAccessibilityElement(false)
    value.setAccessibilityElement(false)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }

  required init?(coder: NSCoder) { nil }

  func apply(
    _ name: String, value content: String?, error: Bool, selectable: Bool,
    in environment: NativeViewContext
  ) {
    rtl = environment.isRightToLeft
    title.stringValue = name
    title.alignment = rtl ? .right : .left
    title.font = .preferredFont(forTextStyle: .body)
    title.textColor = content == nil ? .secondaryLabelColor : .labelColor
    if error && content == nil { title.textColor = .systemRed }
    value.font = title.font
    value.textColor = selectable ? .labelColor : .secondaryLabelColor
    if error { value.textColor = .systemRed }
    value.isSelectable = selectable
    if value.stringValue != content ?? "" { value.stringValue = content ?? "" }
    value.setAccessibilityElement(selectable)
    setAccessibilityRole(selectable ? .group : .staticText)
    value.isHidden = content == nil
    setAccessibilityLabel(name)
    setAccessibilityValue(content)
    needsLayout = true
  }

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    func height(_ field: NSTextField) -> CGFloat {
      let rect = CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
      return ceil(field.cell?.cellSize(forBounds: rect).height ?? 0)
    }
    let labelHeight = height(title)
    let labelWidth = ceil(title.intrinsicContentSize.width)
    let stacked = !value.isHidden && labelWidth + 12 + value.intrinsicContentSize.width > width
    let valueHeight = value.isHidden ? 0 : height(value)
    let total = stacked ? labelHeight + 4 + valueHeight : max(labelHeight, valueHeight)
    if place {
      let firstWidth = stacked || value.isHidden ? width : labelWidth
      title.frame = CGRect(
        x: rtl ? width - firstWidth : 0, y: 0, width: firstWidth, height: labelHeight)
      if !value.isHidden {
        let remaining = stacked ? width : width - firstWidth - 12
        value.alignment = stacked ? title.alignment : (rtl ? .left : .right)
        value.frame = CGRect(
          x: rtl ? 0 : width - remaining, y: stacked ? labelHeight + 4 : 0,
          width: remaining, height: valueHeight)
      }
    }
    return total
  }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
  }
}

private final class ResetPositionRow: NSStackView {
  private let button = NSButton(title: "", target: nil, action: nil)

  init() {
    super.init(frame: .zero)
    orientation = .vertical
    button.target = self
    button.action = #selector(resetPosition)
    addArrangedSubview(button)
  }

  required init?(coder: NSCoder) { nil }

  func apply(_ environment: NativeViewContext) {
    alignment = environment.isRightToLeft ? .trailing : .leading
    button.title = String(localized: "Reset Window Position", locale: environment.locale)
    button.isEnabled = environment.isEnabled
  }

  @objc private func resetPosition() {
    NSWindow.removeFrame(usingName: ServerWindowMetrics.frameAutosaveName)
  }
}
