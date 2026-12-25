import AppKit
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform

@MainActor struct TrustedSSHHostsView {
  let hosts: TrustedSSHHosts
  let browser: BrowserEnvironment
  var server: URL?

  var section: DesktopSettingsSection {
    let records = server.map(hosts.records(for:)) ?? hosts.records
    return DesktopSettingsSection(
      "Trusted Remote Hosts",
      footer:
        "Trust permits opening a loopback web address that you have already forwarded for this host.",
      rows: records.isEmpty ? [empty] : records.map(row))
  }
  func makeView(in context: NativeViewContext = .init()) -> NSView {
    DesktopSettingsSection.form(in: context) { _ in [section] }
  }
  private var empty: NativeSettingsContent {
    NativeSettingsContent(
      reuseID: "settings.trusted-hosts.empty",
      makeView: { NSTextField.make(wrapping: true, color: .secondaryLabelColor) },
      update: { label, environment in
        label.stringValue = String(
          localized: "Connect a machine over SSH from Host Manager to verify its identity.",
          locale: environment.locale)
        label.font = .preferredFont(forTextStyle: .body)
        label.alignment = environment.isRightToLeft ? .right : .left
      },
      height: { label, width in
        label.preferredMaxLayoutWidth = width
        return ceil(label.intrinsicContentSize.height)
      })
  }
  private func row(_ record: SSHHostRecord) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { TrustedSSHHostRow() },
      update: { $0.apply(record, hosts: hosts, browser: browser, environment: $1) },
      height: { $0.height(at: $1) })
  }
}

final class TrustedSSHHostRow: NSView {
  private let destination = NSTextField.make()
  private let server = NSTextField.make(color: .secondaryLabelColor)
  private let hostID = NSTextField.make()
  private let trust = NSButton()
  private let open = NSButton()
  private let revoke = NSButton()
  private let forget = NSButton()
  private var hosts: TrustedSSHHosts?
  private var browser: BrowserEnvironment?
  private var record: SSHHostRecord?
  private var locale = Locale.current
  private weak var sheet: NSWindow?
  private var fields: [NSTextField] { [destination, server, hostID] }
  private var buttons: [NSButton] { [trust, open, revoke, forget] }

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityRole(.group)
    for field in fields {
      field.lineBreakMode = .byTruncatingMiddle
      addSubview(field)
    }
    (hostID.isSelectable, forget.hasDestructiveAction) = (true, true)
    for (button, selector, id) in [
      (trust, #selector(confirmTrust), "trust"), (open, #selector(openPreview), "preview"),
      (revoke, #selector(revokeTrust), "revoke"), (forget, #selector(forgetHost), "forget"),
    ] {
      (button.target, button.action, button.bezelStyle) = (self, selector, .rounded)
      button.setAccessibilityIdentifier("settings.trusted-hosts." + id)
      addSubview(button)
    }
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }
  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { dismissSheet() }
    super.viewWillMove(toWindow: newWindow)
  }
  func apply(
    _ next: SSHHostRecord, hosts: TrustedSSHHosts, browser: BrowserEnvironment,
    environment: NativeViewContext
  ) {
    if record != next || self.hosts !== hosts || self.browser !== browser {
      dismissSheet()
      (self.hosts, self.browser, record) = (hosts, browser, next)
      for (field, value) in [
        (destination, next.destination), (server, next.server), (hostID, next.hostID),
      ] where field.stringValue != value { (field.stringValue, field.toolTip) = (value, value) }
      setAccessibilityLabel(next.destination)
    }
    locale = environment.locale
    userInterfaceLayoutDirection = environment.isRightToLeft ? .rightToLeft : .leftToRight
    let caption = NSFont.preferredFont(forTextStyle: .caption1)
    (destination.font, server.font) = (.preferredFont(forTextStyle: .body), caption)
    hostID.font = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
    let align: NSTextAlignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
    for field in fields { field.alignment = align }
    (trust.isHidden, open.isHidden, revoke.isHidden) = (next.trusted, !next.trusted, !next.trusted)
    for (button, title) in [
      (trust, String(localized: "Trust…", locale: locale)),
      (open, String(localized: "Open Preview…", locale: locale)),
      (revoke, String(localized: "Revoke", locale: locale)),
      (forget, String(localized: "Forget", locale: locale)),
    ] {
      (button.title, button.isEnabled) = (title, environment.isEnabled)
      button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
    }
    setAccessibilityChildren(subviews.filter { !$0.isHidden })
    needsLayout = true
  }
  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let visible = buttons.filter { !$0.isHidden }
    let gap: CGFloat = 8
    let textHeight = fields.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.height) } + 4
    let controls = visible.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + gap } - gap
    let inline = controls + gap + hostID.intrinsicContentSize.width <= width
    let textWidth = inline ? width - controls - gap : width
    func frame(_ view: NSView, leading: CGFloat, top: CGFloat, extent: CGFloat) {
      guard place else { return }
      let left = userInterfaceLayoutDirection == .rightToLeft ? width - leading - extent : leading
      view.frame = CGRect(
        x: left, y: floor(top), width: extent, height: ceil(view.intrinsicContentSize.height))
    }
    var top: CGFloat = 0
    for label in fields {
      frame(label, leading: 0, top: top, extent: textWidth)
      top += ceil(label.intrinsicContentSize.height) + 2
    }
    var (leading, height) = (inline ? width - controls : 0, textHeight)
    top = inline ? 0 : textHeight + gap
    for button in visible {
      let size = button.intrinsicContentSize
      if leading > 0 && leading + size.width > width { (leading, top) = (0, height + gap) }
      let origin = inline ? (textHeight - size.height) / 2 : top
      frame(button, leading: leading, top: origin, extent: min(size.width, width))
      height = max(height, origin + ceil(size.height))
      leading += size.width + gap
    }
    return height
  }
  private func dismissSheet() {
    if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    sheet = nil
  }
  @objc private func revokeTrust() { if let record { hosts?.setTrusted(false, for: record) } }
  @objc private func forgetHost() { if let record { hosts?.forget(record) } }
  @objc private func confirmTrust() {
    guard let record, !record.trusted, let window = unsafe window else { return }
    let alert = NSAlert.make(
      String(localized: "Trust remote host?", locale: locale),
      message: String(
        localized: "Allow forwarded previews for \(record.destination) on \(record.server)?",
        locale: locale),
      buttons: [
        String(localized: "Trust Host", locale: locale),
        String(localized: "Cancel", locale: locale),
      ])
    sheet = alert.window
    alert.beginSheetModal(for: window) { [weak self] result in
      guard let self, self.record == record, result == .alertFirstButtonReturn else { return }
      self.hosts?.setTrusted(true, for: record)
    }
  }
  @objc private func openPreview() {
    guard let record, record.trusted, let hosts, let browser, let window = unsafe window else {
      return
    }
    sheet = ForwardedPreviewController(hosts: hosts, record: record, locale: locale) { url in
      let model = browser.makeTab(url: url)
      return (BrowserTabController(model: model, environment: browser), { model.close() })
    }.present(in: window)
  }
}

final class ForwardedPreviewController: NSViewController {
  typealias Preview = (controller: NSViewController, close: () -> Void)
  private let address = NSTextField()
  private let problem = NSTextField.make(wrapping: true, color: .secondaryLabelColor)
  private let hosts: TrustedSSHHosts
  private let record: SSHHostRecord
  private let locale: Locale
  private let makePreview: (URL) -> Preview
  private var preview: Preview?

  init(
    hosts: TrustedSSHHosts, record: SSHHostRecord, locale: Locale,
    makePreview: @escaping (URL) -> Preview
  ) {
    (self.hosts, self.record, self.locale, self.makePreview) = (hosts, record, locale, makePreview)
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }
  func present(in window: NSWindow) -> NSPanel {
    let panel = NSPanel(contentViewController: self)
    (panel.appearance, panel.initialFirstResponder) = (window.appearance, address)
    window.beginSheet(panel) { [self] _ in
      preview?.close()
      preview = nil
    }
    return panel
  }
  private func stack(
    _ views: [NSView], alignment: NSLayoutConstraint.Attribute, spacing: CGFloat = 0,
    insets: NSEdgeInsets = .init()
  ) -> NSStackView {
    let box = NSStackView(views: views)
    (box.orientation, box.alignment, box.spacing) = (.vertical, alignment, spacing)
    box.edgeInsets = insets
    return box
  }
  override func loadView() {
    let heading = NSTextField.make(
      String(localized: "Open Forwarded Preview", locale: locale),
      font: .preferredFont(forTextStyle: .headline))
    address.placeholderString = "http://localhost:3000"
    (address.target, address.action) = (self, #selector(openAddress))
    address.setAccessibilityLabel(heading.stringValue)
    address.setAccessibilityIdentifier("settings.trusted-hosts.address")
    problem.isHidden = true
    let actions = NSStackView(views: [
      NSView(),
      NSButton.make(
        String(localized: "Cancel", locale: locale), target: self, action: #selector(done(_:)),
        key: "\u{1B}"),
      NSButton.make(
        String(localized: "Open", locale: locale), target: self, action: #selector(openAddress),
        key: "\r"),
    ])
    let form = stack(
      [heading, address, problem, actions], alignment: .leading, spacing: 12,
      insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
    for field in [address, problem, actions] as [NSView] {
      field.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -32).isActive = true
    }
    form.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
    view = form
    form.setFrameSize(form.fittingSize)
  }
  @objc private func openAddress() {
    guard preview == nil, let panel = unsafe view.window else { return }
    let raw = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: raw), hosts.permits(url, for: record) else {
      problem.stringValue = String(
        localized: "Enter an HTTP or HTTPS loopback address for this trusted host.", locale: locale)
      (problem.preferredMaxLayoutWidth, problem.isHidden) = (address.bounds.width, false)
      panel.setContentSize(view.fittingSize)
      address.selectText(nil)
      return
    }
    let page = makePreview(url)
    preview = page
    let content = page.controller
    addChild(content)
    let bar = NSStackView(views: [
      NSButton.make(
        String(localized: "Done", locale: locale), target: self, action: #selector(done(_:)))
    ])
    bar.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    let container = stack(
      [bar, content.view], alignment: .trailing,
      insets: NSEdgeInsets(top: 12, left: 0, bottom: 0, right: 0))
    content.view.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    content.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    (view, panel.contentView) = (container, container)
    panel.contentMinSize = NSSize(width: 640, height: 420)
    panel.setContentSize(panel.contentMinSize)
  }
  @objc private func done(_ sender: NSButton) {
    if let panel = unsafe sender.window { panel.sheetParent?.endSheet(panel) }
  }
}
