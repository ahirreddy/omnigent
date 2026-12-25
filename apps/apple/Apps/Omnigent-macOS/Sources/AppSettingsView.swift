import AppKit
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform
import OmnigentServices
import OmnigentTerminalUI
import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

extension Locale {
  fileprivate func loc(_ key: String.LocalizationValue) -> String {
    String(localized: key, locale: self)
  }
}

@MainActor struct AppSettingsView {
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    var updater: SparkleUpdater?
  #endif
  let navigator: SettingsNavigator
  func makeView(in context: NativeViewContext = .init()) -> NSView { page.makeView(in: context) }
  func update(_ view: NSView, in context: NativeViewContext) { page.update(view, in: context) }
  private var page: SettingsPage {
    let sel = NativeValue.constant(navigator).tab
    let app = AppearanceSettingsView(preferences: services.theme, includesData: true)
    let srvs = ServerSettingsContainer(navigator: navigator, openSession: services.openSession)
    let withPicker: (NativeViewContext) -> NativeViewContext = { base in
      var ctx = base
      ctx.pickerVisibilitySource = PickerVisibilityAdapter.source()
      return ctx
    }
    let tabs = OmnigentSettingsView(
      desktop: services.desktop, recentServers: services.recentServers.urls,
      extraTabs: [
        SettingsTabItem(
          SettingsNavigator.appearanceTab, systemImage: "paintpalette",
          content: { app.makeView(in: withPicker($0)) },
          update: { app.update($0, in: withPicker($1)) }),
        SettingsTabItem(
          SettingsNavigator.terminalTab, systemImage: "apple.terminal",
          content: {
            let pane = TerminalSettingsView()
            pane.update(in: $0)
            return pane
          }, update: { ($0 as? TerminalSettingsView)?.update(in: $1) }),
        SettingsTabItem(
          "Phone", systemImage: "iphone",
          content: {
            MacPhoneSharingSettings(
              servers: services.pairingServers(), relay: services.phoneRelay, in: $0)
          },
          update: {
            ($0 as? MacPhoneSharingSettings)?.update(servers: services.pairingServers(), in: $1)
          }),
        SettingsTabItem(
          SettingsNavigator.serversTab, systemImage: "network", isWide: true,
          content: srvs.makeView, update: srvs.update),
      ], selection: sel, browserSettings: generalSections
    ).tabs
    return SettingsPage(
      categories: tabs.map {
        SettingsPageCategory(
          $0.title, systemImage: $0.systemImage, isWide: $0.isWide, make: $0.makeView,
          update: $0.update)
      }, selection: sel,
      search: SettingsSearchConfiguration(
        entries: SettingsSearchIndex.entries(
          SettingsSearchScope(
            categories: tabs.map(\.title),
            serverPanes: ServerSettingsContainer.searchablePanes(navigator: navigator),
            serversCategory: SettingsNavigator.serversTab, isMac: true)),
        focusRequest: NativeValue.constant(navigator).focusesSearch,
        loadServerPanes: { await ServerSettingsContainer.loadSearchPanes(navigator: navigator) },
        openServerPane: { pane in
          if let srv = ServerSettingsContainer.searchServerURL(navigator: navigator) {
            navigator.show(.server(url: srv, pane: pane))
          }
        }), back: { navigator.close() })
  }
  private func generalSections() -> [DesktopSettingsSection] {
    typealias Sec = DesktopSettingsSection
    typealias BUI = BrowserSettingsSections
    let (brw, prefs) = (services.browser, services.browserPreferences)
    var secs = [
      Sec(content: MacGeneralPreferenceSections().content),
      Sec(
        "Browser", footer: "\(BUI.engineFooter(preferences: prefs))",
        rows: [BUI.engine(preferences: prefs, provider: services.browserProvider)]),
      Sec(content: BUI.browsing(environment: brw)),
    ]
    if services.desktop.localServer.capability.isAvailable {
      secs.append(TrustedSSHHostsView(hosts: .shared, browser: brw).section)
    }
    if brw.extensions != nil {
      secs.append(Sec("Extensions", rows: [BUI.extensions(environment: brw)]))
    }
    secs.append(
      Sec(
        "Downloads", rows: [BUI.downloads(settings: BrowserPromptPresenter.shared.downloadSettings)]
      ))
    #if OMNIGENT_CHROMIUM
      if let updater {
        let body = NativeSettingsContent(
          makeView: { UpdateSettingsSection(updater: updater, issue: services.updaterIssue) },
          update: { $0.isEnabled = $1.isEnabled }, height: { $0.height(at: $1) })
        secs.append(Sec(content: body))
      }
    #endif
    return secs
  }
}

final class MacPhoneSharingSettings: NativeLayoutView {
  private let relay: MacPhoneRelay
  private let (observation, pairing, controls) = (
    NativeObservation(), AuthView(), NativeStack(spacing: 10)
  )
  private var servers: [String] = []
  private var (startError, selected): (String?, URL?) = (nil, nil)
  init(servers: [String], relay: MacPhoneRelay, in context: NativeViewContext = .init()) {
    (self.servers, self.relay) = (servers, relay)
    super.init(frame: .zero)
    addSubview(pairing)
    update(servers: servers, in: context)
  }
  func update(servers: [String], in context: NativeViewContext) {
    self.servers = servers
    var opt = AuthViewOptions()
    (opt.direction, opt.locale, opt.isEnabled, opt.openURL) = (
      context.isRightToLeft ? .rightToLeft : .leftToRight, context.locale, context.isEnabled,
      context.openURL
    )
    pairing.options = opt
    observation.observe { [weak self] in self?.refresh() }
  }
  private func refresh() {
    PairingSettingsView(
      servers: servers, sharingServer: relay.link?.serverURL.absoluteString,
      isStarting: relay.isStarting
    ) { [weak self] sel in
      guard let self else { return NSView() }
      configure(sel)
      return controls
    }.update(pairing)
  }
  private func configure(_ server: String?) {
    selected = server.flatMap(URL.init(string:))
    controls.reset()
    guard server != nil || relay.link != nil || relay.isStarting else { return }
    let title = NSTextField.make(
      "Connect through this Mac", font: .preferredFont(forTextStyle: .headline))
    title.setAccessibilityRole(.init(rawValue: "AXHeading"))
    controls.append(title)
    if relay.link != nil || relay.isStarting {
      if let lnk = relay.link {
        for (lbl, val) in [
          ("Mac", lnk.host),
          ("Server", PhoneRelayLink.origin(for: lnk.serverURL) ?? lnk.serverURL.absoluteString),
        ] {
          let row = NativeStack(.horizontal, spacing: 8)
          row.append(NSTextField.make(lbl))
          row.append(NSTextField.make(val, wrapping: true, align: .right), share: 1)
          controls.append(row)
        }
        let code = QRCodeTile(text: lnk.qrText, label: "In-app Mac pairing code").makeView()
        code.setAccessibilityIdentifier("pairing.relay-qr")
        let ctr = NativeStack(.horizontal, alignment: .fill)
        ctr.appendSpace()
        ctr.append(code, fixed: 220)
        ctr.appendSpace()
        controls.append(ctr, fixed: 220)
        detail(
          "Anyone who scans this code can read and reply to sessions as you while sharing is on. "
            + "On your iPhone, scan it in Omnigent and tap Connect.")
      } else {
        controls.append(
          NativeStack(
            .horizontal, spacing: 8,
            views: [
              NSProgressIndicator.smallSpinner(animating: true),
              NSTextField.make("Starting sharing…"),
            ]))
      }
      button("Stop Sharing", action: #selector(stop), id: "pairing.stop-sharing")
    } else {
      let ok = selected.map(PhoneRelayLink.supportsUpstream) ?? false
      detail(
        "Share this Mac’s signed-in account so a paired iPhone can read and reply to its sessions.")
      button("Start Sharing", action: #selector(start), id: "pairing.start-sharing", enabled: ok)
      if !ok { detail(ServerURLRejection.unsupportedForMacSharing.message) }
    }
    if let err = relay.errorMessage ?? startError {
      let row = NativeStack(.horizontal, spacing: 6)
      let icon = NSImage(
        systemSymbolName: "exclamationmark.circle", accessibilityDescription: "Error")
      row.append(NSImageView(image: icon ?? NSImage()))
      row.append(NSTextField.make(err, wrapping: true, id: "pairing.sharing-error"), share: 1)
      controls.append(row)
    }
  }
  private func detail(_ val: String) {
    controls.append(NSTextField.make(val, wrapping: true, color: .secondaryLabelColor))
  }
  private func button(_ title: String, action: Selector, id: String, enabled: Bool = true) {
    let ctl = NSButton.make(title, target: self, action: action, id: id)
    ctl.isEnabled = enabled && pairing.options.isEnabled
    controls.append(NativeStack(.horizontal, views: [ctl]))
  }
  @objc private func start() {
    guard let url = selected else { return }
    startError = nil
    do {
      guard let space = SupervisionConnections.shared.phoneWorkspace(for: url) else {
        startError = "Open this workspace and sign in on this Mac first."
        refresh()
        return
      }
      try relay.start(serverURL: url, workspace: space)
    } catch {
      startError = error.localizedDescription
      refresh()
    }
  }
  @objc private func stop() {
    relay.stop()
    startError = nil
  }
}

@MainActor struct TrustedSSHHostsView {
  let (hosts, browser): (TrustedSSHHosts, BrowserEnvironment)
  var server: URL?
  var section: DesktopSettingsSection {
    let recs = server.map(hosts.records(for:)) ?? hosts.records
    let rows =
      recs.isEmpty
      ? [
        NativeSettingsContent(
          reuseID: "settings.trusted-hosts.empty",
          makeView: { NSTextField.make(wrapping: true, color: .secondaryLabelColor) },
          update: { lbl, env in
            (lbl.stringValue, lbl.font, lbl.alignment) = (
              env.locale.loc(
                "Connect a machine over SSH from Host Manager to verify its identity."),
              .preferredFont(forTextStyle: .body), env.isRightToLeft ? .right : .left
            )
          },
          height: { lbl, wid in
            lbl.preferredMaxLayoutWidth = wid
            return ceil(lbl.intrinsicContentSize.height)
          })
      ]
      : recs.map { rec in
        NativeSettingsContent(
          makeView: { TrustedSSHHostRow() },
          update: { $0.apply(rec, hosts: hosts, browser: browser, environment: $1) },
          height: { $0.height(at: $1) })
      }
    return DesktopSettingsSection(
      "Trusted Remote Hosts",
      footer:
        "Trust permits opening a loopback web address that you have already forwarded for this host.",
      rows: rows)
  }
  func makeView(in context: NativeViewContext = .init()) -> NSView {
    DesktopSettingsSection.form(in: context) { _ in [section] }
  }
}

final class TrustedSSHHostRow: NSView {
  private let (destination, server, hostID) = (
    NSTextField.make(), NSTextField.make(color: .secondaryLabelColor), NSTextField.make()
  )
  private let (trust, open, revoke, forget) = (NSButton(), NSButton(), NSButton(), NSButton())
  private var (hosts, browser): (TrustedSSHHosts?, BrowserEnvironment?) = (nil, nil)
  private var (record, locale): (SSHHostRecord?, Locale) = (nil, .current)
  private weak var sheet: NSWindow?
  private var fields: [NSTextField] { [destination, server, hostID] }
  private var buttons: [NSButton] { [trust, open, revoke, forget] }
  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityRole(.group)
    for fld in fields {
      fld.lineBreakMode = .byTruncatingMiddle
      addSubview(fld)
    }
    (hostID.isSelectable, forget.hasDestructiveAction) = (true, true)
    for (btn, sel, id) in [
      (trust, #selector(confirmTrust), "trust"), (open, #selector(openPreview), "preview"),
      (revoke, #selector(revokeTrust), "revoke"), (forget, #selector(forgetHost), "forget"),
    ] {
      (btn.target, btn.action, btn.bezelStyle) = (self, sel, .rounded)
      btn.setAccessibilityIdentifier("settings.trusted-hosts." + id)
      addSubview(btn)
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
      for (fld, val) in [
        (destination, next.destination), (server, next.server), (hostID, next.hostID),
      ] where fld.stringValue != val { (fld.stringValue, fld.toolTip) = (val, val) }
      setAccessibilityLabel(next.destination)
    }
    (locale, userInterfaceLayoutDirection) = (
      environment.locale, environment.isRightToLeft ? .rightToLeft : .leftToRight
    )
    let cap = NSFont.preferredFont(forTextStyle: .caption1)
    (destination.font, server.font, hostID.font) = (
      .preferredFont(forTextStyle: .body), cap,
      .monospacedSystemFont(ofSize: cap.pointSize, weight: .regular)
    )
    for fld in fields { fld.alignment = environment.isRightToLeft ? .right : .left }
    (trust.isHidden, open.isHidden, revoke.isHidden) = (next.trusted, !next.trusted, !next.trusted)
    for (btn, title) in [
      (trust, locale.loc("Trust…")), (open, locale.loc("Open Preview…")),
      (revoke, locale.loc("Revoke")), (forget, locale.loc("Forget")),
    ] {
      (btn.title, btn.isEnabled, btn.userInterfaceLayoutDirection) = (
        title, environment.isEnabled, userInterfaceLayoutDirection
      )
    }
    setAccessibilityChildren(subviews.filter { !$0.isHidden })
    needsLayout = true
  }
  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    let (visible, gap) = (buttons.filter { !$0.isHidden }, CGFloat(8))
    let txtH = fields.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.height) } + 4
    let ctls = visible.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + gap } - gap
    let inline = ctls + gap + hostID.intrinsicContentSize.width <= width
    let txtW = inline ? width - ctls - gap : width
    func frame(_ view: NSView, leading: CGFloat, top: CGFloat, extent: CGFloat) {
      guard place else { return }
      let left = userInterfaceLayoutDirection == .rightToLeft ? width - leading - extent : leading
      view.frame = CGRect(
        x: left, y: floor(top), width: extent, height: ceil(view.intrinsicContentSize.height))
    }
    var top: CGFloat = 0
    for lbl in fields {
      frame(lbl, leading: 0, top: top, extent: txtW)
      top += ceil(lbl.intrinsicContentSize.height) + 2
    }
    var (leading, total) = (inline ? width - ctls : 0, txtH)
    top = inline ? 0 : txtH + gap
    for btn in visible {
      let size = btn.intrinsicContentSize
      if leading > 0 && leading + size.width > width { (leading, top) = (0, total + gap) }
      let org = inline ? (txtH - size.height) / 2 : top
      frame(btn, leading: leading, top: org, extent: min(size.width, width))
      total = max(total, org + ceil(size.height))
      leading += size.width + gap
    }
    return total
  }
  private func dismissSheet() {
    if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    sheet = nil
  }
  @objc private func revokeTrust() { if let record { hosts?.setTrusted(false, for: record) } }
  @objc private func forgetHost() { if let record { hosts?.forget(record) } }
  @objc private func confirmTrust() {
    guard let record, !record.trusted, let win = unsafe window else { return }
    let alert = NSAlert.make(
      locale.loc("Trust remote host?"),
      message: locale.loc(
        "Allow forwarded previews for \(record.destination) on \(record.server)?"),
      buttons: [locale.loc("Trust Host"), locale.loc("Cancel")])
    sheet = alert.window
    alert.beginSheetModal(for: win) { [weak self] res in
      if let self, self.record == record, res == .alertFirstButtonReturn {
        self.hosts?.setTrusted(true, for: record)
      }
    }
  }
  @objc private func openPreview() {
    guard let record, record.trusted, let hosts, let browser, let win = unsafe window else {
      return
    }
    sheet = ForwardedPreviewController(hosts: hosts, record: record, locale: locale) { url in
      let mdl = browser.makeTab(url: url)
      return (BrowserTabController(model: mdl, environment: browser), { mdl.close() })
    }.present(in: win)
  }
}

final class ForwardedPreviewController: NSViewController {
  typealias Preview = (controller: NSViewController, close: () -> Void)
  private let (address, problem) = (
    NSTextField(), NSTextField.make(wrapping: true, color: .secondaryLabelColor)
  )
  private let (hosts, record): (TrustedSSHHosts, SSHHostRecord)
  private let locale: Locale
  private let makePreview: (URL) -> Preview
  private var preview: Preview?
  init(
    hosts: TrustedSSHHosts, record: SSHHostRecord, locale: Locale,
    makePreview: @escaping (URL) -> Preview
  ) {
    (self.hosts, self.record, self.locale) = (hosts, record, locale)
    self.makePreview = makePreview
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }
  func present(in window: NSWindow) -> NSPanel {
    let pan = NSPanel(contentViewController: self)
    (pan.appearance, pan.initialFirstResponder) = (window.appearance, address)
    window.beginSheet(pan) { [self] _ in
      preview?.close()
      preview = nil
    }
    return pan
  }
  private func stack(
    _ views: [NSView], alignment: NSLayoutConstraint.Attribute, spacing: CGFloat = 0,
    insets: NSEdgeInsets = .init()
  ) -> NSStackView {
    let box = NSStackView(views: views)
    (box.orientation, box.alignment, box.spacing, box.edgeInsets) = (
      .vertical, alignment, spacing, insets
    )
    return box
  }
  override func loadView() {
    let hdr = NSTextField.make(
      locale.loc("Open Forwarded Preview"), font: .preferredFont(forTextStyle: .headline))
    (address.placeholderString, address.target, address.action, problem.isHidden) = (
      "http://localhost:3000", self, #selector(openAddress), true
    )
    address.setAccessibilityLabel(hdr.stringValue)
    address.setAccessibilityIdentifier("settings.trusted-hosts.address")
    let acts = NSStackView(views: [
      NSView(),
      NSButton.make(locale.loc("Cancel"), target: self, action: #selector(done(_:)), key: "\u{1B}"),
      NSButton.make(locale.loc("Open"), target: self, action: #selector(openAddress), key: "\r"),
    ])
    let form = stack(
      [hdr, address, problem, acts], alignment: .leading, spacing: 12,
      insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
    for fld in [address, problem, acts] as [NSView] {
      fld.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -32).isActive = true
    }
    form.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
    view = form
    form.setFrameSize(form.fittingSize)
  }
  @objc private func openAddress() {
    guard preview == nil, let pan = unsafe view.window else { return }
    let raw = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: raw), hosts.permits(url, for: record) else {
      problem.stringValue = locale.loc(
        "Enter an HTTP or HTTPS loopback address for this trusted host.")
      (problem.preferredMaxLayoutWidth, problem.isHidden) = (address.bounds.width, false)
      pan.setContentSize(view.fittingSize)
      address.selectText(nil)
      return
    }
    let page = makePreview(url)
    preview = page
    let body = page.controller
    addChild(body)
    let bar = NSStackView(views: [
      NSButton.make(locale.loc("Done"), target: self, action: #selector(done(_:)))
    ])
    bar.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
    let box = stack(
      [bar, body.view], alignment: .trailing,
      insets: NSEdgeInsets(top: 12, left: 0, bottom: 0, right: 0))
    body.view.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
    body.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    (view, pan.contentView, pan.contentMinSize) = (box, box, NSSize(width: 640, height: 420))
    pan.setContentSize(pan.contentMinSize)
  }
  @objc private func done(_ sender: NSButton) {
    if let pan = unsafe sender.window { pan.sheetParent?.endSheet(pan) }
  }
}
