#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The first server is the default action. A separate chevron offers every organization server.
final class OrganizationServerMenu: AuthSurface {
  private let preset = AuthPress(frame: .zero)
  private let chooser = AuthPress(frame: .zero)
  private var servers: [ManagedServerEntry] = []
  private var join: ((String) -> Void)?
  private var rtl = false

  func show(
    _ first: ManagedServerEntry, servers: [ManagedServerEntry],
    join: @escaping (String) -> Void, host: AuthView
  ) {
    self.servers = servers
    self.join = join
    rtl = host.context.rtl
    if subviews.isEmpty { addSubview(preset) }
    let title = "Join your team (\(ServerText.escaped(first.displayName, limit: 40)))"
    preset.configure(
      AuthButton(
        title: title, kind: .primary, icon: "person.2.fill",
        identifier: "auth.join-preset", action: { join(first.url) }), context: host.context)
    #if os(iOS)
      host.primaryKey = { join(first.url) }
    #endif
    if servers.count > 1 {
      if !subviews.contains(chooser) { addSubview(chooser) }
      chooser.configure(
        AuthButton(
          title: "", icon: "chevron.down", label: "Choose organization server",
          help: "Choose another organization server", identifier: "auth.choose-preset"
        ) { [weak self] in
          #if os(macOS)
            self?.openMenu()
          #endif
        }, context: host.context)
      #if os(macOS)
        chooser.bezelColor = host.context.accent
      #else
        chooser.showsMenuAsPrimaryAction = true
        chooser.menu = UIMenu(
          children: servers.map { server in
            UIAction(title: ServerText.escaped(server.displayName, limit: 80)) { [weak self] _ in
              self?.choose(server.url)
            }
          })
      #endif
    } else {
      chooser.removeFromSuperview()
    }
    requestLayout()
  }

  private func choose(_ url: String) {
    guard chooser.isEnabled, servers.contains(where: { $0.url == url }) else { return }
    join?(url)
  }

  func height(at width: CGFloat) -> CGFloat {
    preset.size(at: max(0, width - (servers.count > 1 ? 50 : 0))).height
  }

  #if os(macOS)
    private func openMenu() {
      let menu = NSMenu()
      for server in servers {
        let item = menu.addItem(
          withTitle: ServerText.escaped(server.displayName, limit: 80),
          action: #selector(selectServer(_:)), keyEquivalent: "")
        item.representedObject = server.url
        item.target = self
      }
      menu.popUp(positioning: nil, at: CGPoint(x: chooser.frame.minX, y: bounds.maxY + 4), in: self)
    }

    @objc private func selectServer(_ sender: NSMenuItem) {
      if let url = sender.representedObject as? String { choose(url) }
    }

    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      position()
    }
  #endif

  private func position() {
    let extra: CGFloat = servers.count > 1 ? 50 : 0
    preset.frame = CGRect(
      x: rtl ? extra : 0, y: 0, width: max(0, bounds.width - extra), height: bounds.height)
    chooser.frame = CGRect(x: rtl ? 0 : bounds.width - 44, y: 0, width: 44, height: bounds.height)
  }
}
