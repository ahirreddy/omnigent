import AppKit
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform

/// Local preview grants are separate from OpenSSH's host keys.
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
      makeView: { NSTextField(wrappingLabelWithString: "") },
      update: { label, environment in
        label.stringValue = String(
          localized: "Connect a machine over SSH from Host Manager to verify its identity.",
          locale: environment.locale)
        label.textColor = .secondaryLabelColor
        label.alignment = environment.isRightToLeft ? .right : .left
        label.font = .preferredFont(forTextStyle: .body)
      },
      height: { label, width in
        label.preferredMaxLayoutWidth = width
        return ceil(label.intrinsicContentSize.height)
      })
  }

  private func row(_ record: SSHHostRecord) -> NativeSettingsContent {
    NativeSettingsContent(
      makeView: { TrustedSSHHostRow() },
      update: { row, environment in
        row.apply(record, hosts: hosts, browser: browser, environment: environment)
      },
      height: { row, width in row.height(at: width) })
  }
}

final class TrustedSSHHostRow: NSView {
  private let destination = NSTextField(labelWithString: "")
  private let server = NSTextField(labelWithString: "")
  private let hostID = NSTextField(labelWithString: "")
  private let trust = NSButton()
  private let open = NSButton()
  private let revoke = NSButton()
  private let forget = NSButton()
  private var hosts: TrustedSSHHosts?
  private var browser: BrowserEnvironment?
  private var record: SSHHostRecord?
  private var locale = Locale.current
  private weak var sheet: NSWindow?

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityRole(.group)
    for field in [destination, server, hostID] {
      field.lineBreakMode = .byTruncatingMiddle
      addSubview(field)
    }
    server.textColor = .secondaryLabelColor
    hostID.isSelectable = true
    for (button, selector, identifier) in [
      (trust, #selector(confirmTrust), "trust"), (open, #selector(openPreview), "preview"),
      (revoke, #selector(revokeTrust), "revoke"), (forget, #selector(forgetHost), "forget"),
    ] {
      button.target = self
      button.action = selector
      button.bezelStyle = .rounded
      button.setAccessibilityIdentifier("settings.trusted-hosts." + identifier)
      addSubview(button)
    }
    forget.hasDestructiveAction = true
  }

  required init?(coder: NSCoder) { nil }

  func apply(
    _ next: SSHHostRecord, hosts: TrustedSSHHosts, browser: BrowserEnvironment,
    environment: NativeViewContext
  ) {
    if record != next || self.hosts !== hosts || self.browser !== browser {
      dismissSheet()
      self.hosts = hosts
      self.browser = browser
      record = next
      for (field, value) in [
        (destination, next.destination), (server, next.server), (hostID, next.hostID),
      ] where field.stringValue != value {
        field.stringValue = value
        field.toolTip = value
      }
      setAccessibilityLabel(next.destination)
    }
    locale = environment.locale
    userInterfaceLayoutDirection =
      environment.isRightToLeft ? .rightToLeft : .leftToRight
    destination.font = .preferredFont(forTextStyle: .body)
    server.font = .preferredFont(forTextStyle: .caption1)
    hostID.font = .monospacedSystemFont(
      ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize,
      weight: .regular)
    for field in [destination, server, hostID] {
      field.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
    }
    trust.isHidden = next.trusted
    open.isHidden = !next.trusted
    revoke.isHidden = !next.trusted
    trust.title = String(localized: "Trust…", locale: locale)
    open.title = String(localized: "Open Preview…", locale: locale)
    revoke.title = String(localized: "Revoke", locale: locale)
    forget.title = String(localized: "Forget", locale: locale)
    for button in [trust, open, revoke, forget] {
      button.isEnabled = environment.isEnabled
      button.userInterfaceLayoutDirection = userInterfaceLayoutDirection
    }
    setAccessibilityChildren(subviews.filter { !$0.isHidden })
    needsLayout = true
  }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    _ = height(at: bounds.width, place: true)
  }

  /// Move actions under the identity when a narrow pane would hide it.
  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let labels = [destination, server, hostID]
    let buttons = [trust, open, revoke, forget].filter { !$0.isHidden }
    let gap: CGFloat = 8
    let textHeight = labels.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.height) } + 4
    let controls = buttons.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + gap } - gap
    let inline = controls + gap + hostID.intrinsicContentSize.width <= width
    let textWidth = inline ? width - controls - gap : width
    func frame(_ view: NSView, leading: CGFloat, top: CGFloat, extent: CGFloat) {
      guard place else { return }
      let left = userInterfaceLayoutDirection == .rightToLeft ? width - leading - extent : leading
      view.frame = CGRect(
        x: left, y: floor(top), width: extent, height: ceil(view.intrinsicContentSize.height))
    }
    var top: CGFloat = 0
    for label in labels {
      frame(label, leading: 0, top: top, extent: textWidth)
      top += ceil(label.intrinsicContentSize.height) + 2
    }
    var leading = inline ? width - controls : 0
    top = inline ? 0 : textHeight + gap
    var height = textHeight
    for button in buttons {
      let size = button.intrinsicContentSize
      if leading > 0 && leading + size.width > width {
        leading = 0
        top = height + gap
      }
      let origin = inline ? (textHeight - size.height) / 2 : top
      frame(button, leading: leading, top: origin, extent: min(size.width, width))
      height = max(height, origin + ceil(size.height))
      leading += size.width + gap
    }
    return height
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { dismissSheet() }
    super.viewWillMove(toWindow: newWindow)
  }

  private func dismissSheet() {
    if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    sheet = nil
  }

  @objc private func revokeTrust() {
    if let record { hosts?.setTrusted(false, for: record) }
  }

  @objc private func forgetHost() {
    if let record { hosts?.forget(record) }
  }

  @objc private func confirmTrust() {
    guard let record, !record.trusted, let window = unsafe window else { return }
    let alert = NSAlert()
    alert.messageText = String(localized: "Trust remote host?", locale: locale)
    alert.informativeText = String(
      localized: "Allow forwarded previews for \(record.destination) on \(record.server)?",
      locale: locale)
    alert.addButton(withTitle: String(localized: "Trust Host", locale: locale))
    alert.addButton(withTitle: String(localized: "Cancel", locale: locale))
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
    let preview = ForwardedPreviewController(
      hosts: hosts, record: record, locale: locale
    ) { url in
      let model = browser.makeTab(url: url)
      let content = BrowserTabController(model: model, environment: browser)
      return (content, { model.close() })
    }
    sheet = preview.present(in: window)
  }
}

/// Only an approved address creates a browser tab. The settings row owns the sheet's lifetime.
final class ForwardedPreviewController: NSViewController {
  typealias Preview = (controller: NSViewController, close: () -> Void)
  private let address = NSTextField()
  private let problem = NSTextField(wrappingLabelWithString: "")
  private let hosts: TrustedSSHHosts
  private let record: SSHHostRecord
  private let locale: Locale
  private let makePreview: (URL) -> Preview
  private var preview: Preview?

  init(
    hosts: TrustedSSHHosts, record: SSHHostRecord, locale: Locale,
    makePreview: @escaping (URL) -> Preview
  ) {
    self.hosts = hosts
    self.record = record
    self.locale = locale
    self.makePreview = makePreview
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  func present(in window: NSWindow) -> NSPanel {
    let panel = NSPanel(contentViewController: self)
    panel.appearance = window.appearance
    panel.initialFirstResponder = address
    window.beginSheet(panel) { [self] _ in
      preview?.close()
      preview = nil
    }
    return panel
  }

  override func loadView() {
    let heading = NSTextField(
      labelWithString: String(localized: "Open Forwarded Preview", locale: locale))
    heading.font = .preferredFont(forTextStyle: .headline)
    address.placeholderString = "http://localhost:3000"
    address.target = self
    address.action = #selector(openAddress)
    address.setAccessibilityLabel(heading.stringValue)
    address.setAccessibilityIdentifier("settings.trusted-hosts.address")
    problem.textColor = .secondaryLabelColor
    problem.isHidden = true
    let cancel = NSButton(
      title: String(localized: "Cancel", locale: locale), target: self, action: #selector(done(_:)))
    cancel.keyEquivalent = "\u{1B}"
    let open = NSButton(
      title: String(localized: "Open", locale: locale), target: self, action: #selector(openAddress)
    )
    open.keyEquivalent = "\r"
    let actions = NSStackView(views: [NSView(), cancel, open])
    let form = NSStackView(views: [heading, address, problem, actions])
    form.orientation = .vertical
    form.alignment = .leading
    form.spacing = 12
    form.edgeInsets = .init(top: 16, left: 16, bottom: 16, right: 16)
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
      problem.preferredMaxLayoutWidth = address.bounds.width
      problem.isHidden = false
      panel.setContentSize(view.fittingSize)
      address.selectText(nil)
      return
    }
    let page = makePreview(url)
    preview = page
    let content = page.controller
    addChild(content)
    let finish = NSButton(
      title: String(localized: "Done", locale: locale), target: self, action: #selector(done(_:)))
    let bar = NSStackView(views: [finish])
    bar.edgeInsets = .init(top: 0, left: 16, bottom: 0, right: 16)
    let stack = NSStackView(views: [bar, content.view])
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.edgeInsets = .init(top: 12, left: 0, bottom: 0, right: 0)
    content.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    content.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    view = stack
    panel.contentView = stack
    panel.contentMinSize = NSSize(width: 640, height: 420)
    panel.setContentSize(panel.contentMinSize)
  }

  @objc private func done(_ sender: NSButton) {
    if let panel = unsafe sender.window { panel.sheetParent?.endSheet(panel) }
  }

}
