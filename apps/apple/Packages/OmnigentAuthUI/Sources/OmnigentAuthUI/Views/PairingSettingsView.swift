#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Server selection and phone pairing codes in Mac Settings.
public struct PairingSettingsView: AuthContent {
  private let sharingServer: String?
  private let isStarting: Bool
  private let sharing: ((String?) -> AuthPlatformView)?
  private let servers: [String]

  private final class Selection {
    var showDirectCode = false
    var selected: String?
  }

  /// Creates the pane with the most relevant servers first.
  public init(servers: [String]) {
    self.servers = servers
    sharingServer = nil
    isStarting = false
    sharing = nil
  }

  /// Creates the pane with app-owned Mac sharing controls for the selected server.
  public init(
    servers: [String], sharingServer: String?, isStarting: Bool,
    sharing: @escaping (String?) -> AuthPlatformView
  ) {
    self.servers = servers
    self.sharingServer = sharingServer
    self.isStarting = isStarting
    self.sharing = sharing
  }

  private var choices: [String] {
    guard let sharingServer, !servers.contains(sharingServer) else { return servers }
    return [sharingServer] + servers
  }

  /// Keeps the picked URL while it is available, locking the picker during sharing.
  public func render(in view: AuthView) {
    view.identify("pairing.settings")
    let state = view.state(Selection())
    let urls = choices
    if let sharingServer { state.selected = sharingServer }
    if state.selected.map({ !urls.contains($0) }) != false { state.selected = urls.first }
    if let selected = state.selected, let index = urls.firstIndex(of: selected) {
      view.label("pair-title", "Pair your iPhone", style: .headline)
      view.label("pair-server", "Server")
      view.picker(
        "pairing.server-picker", label: "Server", choices: urls.map(ServerIdentity.hostLabel),
        selected: index, enabled: !isStarting && sharingServer == nil
      ) { [weak view] index in
        state.selected = urls[index]
        view?.refresh()
      }
      if !isStarting && sharingServer == nil {
        if sharing != nil {
          view.action(
            AuthButton(
              title: "Connect directly with a separate sign-in", kind: .link,
              icon: state.showDirectCode ? "chevron.down" : "chevron.forward",
              identifier: "pairing.direct"
            ) { [weak view] in
              state.showDirectCode.toggle()
              view?.refresh()
            })
        }
        if sharing == nil || state.showDirectCode { showCode(for: selected, in: view) }
        if sharing == nil {
          view.label(
            "pair-footer", "Scan the direct code with your iPhone to sign in to this server.",
            style: .caption1, secondary: true)
        }
      }
    } else {
      view.label(
        "no-server", "Connect to a server first. Its pairing code shows here.",
        secondary: true
      ).identify("pairing.no-servers")
    }
    if let sharing {
      let controls = sharing(sharingServer ?? state.selected)
      view.embed(controls, key: "pairing.sharing")
    }
  }

  private func showCode(for url: String, in view: AuthView) {
    PairingQRCodeView(code: PairingCode(serverURL: url)).add(to: view, limit: 200)
    view.label("address", "Address")
    view.selectable("pairing.address", url, font: view.authFont(.body))
    if PairingCode.isLoopback(url) {
      view.label(
        "loopback",
        """
        This server is only reachable from this Mac. To use it from your phone, connect to it \
        through an address your phone can reach, such as a tunnel or your network name.
        """, secondary: true
      ).identify("pairing.loopback-warning")
    }
  }
}

extension AuthView {
  func embed(_ content: AuthPlatformView, key: String) {
    let slot = row(
      key, make: { AuthSurface(frame: .zero) },
      height: { _, width in
        if let inner = content as? AuthView { return inner.sizeThatFits(width: width).height }
        #if os(macOS)
          return max(content.fittingSize.height, content.intrinsicContentSize.height, 0)
        #else
          let size = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
          return content.systemLayoutSizeFitting(
            size, withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
          ).height
        #endif
      })
    if slot.subviews.first !== content {
      for subview in slot.subviews { subview.removeFromSuperview() }
      slot.addSubview(content)
      content.frame = slot.bounds
      #if os(macOS)
        content.autoresizingMask = [.width, .height]
      #else
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      #endif
    }
  }
}
