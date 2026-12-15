import AppKit
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentPlatform
import OmnigentServices

/// The pairing code stays in this pane. The app owns the listener across Settings presentations.
final class MacPhoneSharingSettings: NativeLayoutView {
  private let relay: MacPhoneRelay
  private let observation = NativeObservation()
  private let pairing = AuthView()
  private let controls = NativeStack(spacing: 10)
  private var servers: [String]
  private var startError: String?
  private var selected: URL?

  init(servers: [String], relay: MacPhoneRelay, in context: NativeViewContext = .init()) {
    self.servers = servers
    self.relay = relay
    super.init(frame: .zero)
    addSubview(pairing)
    update(servers: servers, in: context)
  }

  func update(servers: [String], in context: NativeViewContext) {
    self.servers = servers
    var options = AuthViewOptions()
    options.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
    options.locale = context.locale
    options.isEnabled = context.isEnabled
    options.openURL = context.openURL
    pairing.options = options
    observation.observe { [weak self] in self?.refresh() }
  }

  private func refresh() {
    PairingSettingsView(
      servers: servers, sharingServer: relay.link?.serverURL.absoluteString,
      isStarting: relay.isStarting
    ) { [weak self] selected in
      guard let self else { return NSView() }
      configure(selected)
      return controls
    }.update(pairing)
  }

  private func configure(_ server: String?) {
    selected = server.flatMap(URL.init(string:))
    controls.reset()
    guard server != nil || relay.link != nil || relay.isStarting else { return }
    let title = NSTextField(labelWithString: "Connect through this Mac")
    title.font = .preferredFont(forTextStyle: .headline)
    title.setAccessibilityRole(.init(rawValue: "AXHeading"))
    controls.append(title)
    if let link = relay.link {
      active(link)
    } else if relay.isStarting {
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      controls.append(
        NativeStack(
          .horizontal, spacing: 8,
          views: [spinner, NSTextField(labelWithString: "Starting sharing…")]))
      stopButton()
    } else {
      let supported = selected.map(PhoneRelayLink.supportsUpstream) ?? false
      detail(
        "Share this Mac’s signed-in account so a paired iPhone can read and reply to its sessions.")
      button(
        "Start Sharing", action: #selector(start), id: "pairing.start-sharing", enabled: supported)
      if !supported { detail(ServerURLRejection.unsupportedForMacSharing.message) }
    }
    if let error = relay.errorMessage ?? startError {
      let label = NSTextField(wrappingLabelWithString: error)
      label.setAccessibilityIdentifier("pairing.sharing-error")
      let symbol = NSImageView(
        image: NSImage(
          systemSymbolName: "exclamationmark.circle",
          accessibilityDescription: "Error") ?? NSImage())
      let row = NativeStack(.horizontal, spacing: 6)
      row.append(symbol)
      row.append(label, share: 1)
      controls.append(row)
    }
  }

  private func active(_ link: PhoneRelayLink) {
    for (title, value) in [
      ("Mac", link.host),
      ("Server", PhoneRelayLink.origin(for: link.serverURL) ?? link.serverURL.absoluteString),
    ] {
      let row = NativeStack(.horizontal, spacing: 8)
      row.append(NSTextField(labelWithString: title))
      let text = NSTextField(wrappingLabelWithString: value)
      text.alignment = .right
      row.append(text, share: 1)
      controls.append(row)
    }
    let code = QRCodeTile(text: link.qrText, label: "In-app Mac pairing code").makeView()
    code.setAccessibilityIdentifier("pairing.relay-qr")
    let center = NativeStack(.horizontal, alignment: .fill)
    center.appendSpace()
    center.append(code, fixed: 220)
    center.appendSpace()
    controls.append(center, fixed: 220)
    detail(
      """
      Anyone who scans this code can read and reply to sessions as you while sharing is on. \
      On your iPhone, scan it in Omnigent and tap Connect.
      """)
    stopButton()
  }

  private func stopButton() {
    button("Stop Sharing", action: #selector(stop), id: "pairing.stop-sharing")
  }

  private func detail(_ value: String) {
    let label = NSTextField(wrappingLabelWithString: value)
    label.textColor = .secondaryLabelColor
    controls.append(label)
  }

  private func button(_ title: String, action: Selector, id: String, enabled: Bool = true) {
    let button = NSButton(title: title, target: self, action: action)
    button.setAccessibilityIdentifier(id)
    button.isEnabled = enabled && pairing.options.isEnabled
    controls.append(NativeStack(.horizontal, views: [button]))
  }

  @objc private func start() {
    guard let url = selected else { return }
    startError = nil
    do {
      guard let workspace = SupervisionConnections.shared.phoneWorkspace(for: url) else {
        startError = "Open this workspace and sign in on this Mac first."
        refresh()
        return
      }
      try relay.start(serverURL: url, workspace: workspace)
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
