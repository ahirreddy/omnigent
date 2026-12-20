#if os(iOS)
  import OmnigentBrowser
  import OmnigentCoreFFI
  import UIKit

  /// Safari's page menu, including the remote driver's control and viewport actions.
  struct RemotePageMenu {
    let store: RemoteBrowserStore
    let showSessions: (@MainActor () -> Void)?
    let editCustomSize: @MainActor () -> Void
    let showVideoSettings: @MainActor () -> Void

    struct State: Equatable {
      let status: RemoteControlStatus
      let hasLink: Bool
      let zoom: Int?
      let mode: RemoteViewportMode
      let canControl: Bool
      let profile: String
      let chrome: ChromeBrowserState?

      init(store: RemoteBrowserStore) {
        status = store.controlStatus
        hasLink = !RemoteAddressDisplay(url: store.navigation.url).isEmpty
        zoom = store.zoomPercent
        mode = store.viewportMode
        canControl = store.canSendInput
        profile = store.profile
        chrome = store.snapshot.chrome
      }
    }

    func makeMenu() -> UIMenu {
      let state = State(store: store)
      var groups: [UIMenuElement] = []
      if let showSessions {
        groups.append(
          action("Sessions", icon: "sidebar.leading", id: "menu.sessions", perform: showSessions))
      }
      if store.isChrome {
        if let chrome = state.chrome {
          groups.append(chromeMenu(chrome, canControl: state.canControl))
        }
      } else {
        groups.append(control(state.status))
      }
      groups.append(linkMenu(state))
      if store.isChrome {
        if state.canControl {
          groups.append(
            action("Paste in Page", icon: "doc.on.clipboard", id: "chrome.paste") { [store] in
              store.paste()
            })
        }
        return UIMenu(children: groups)
      }
      groups.append(
        UIMenu(
          options: .displayInline,
          children: [
            viewport(state),
            siteButton(state.mode),
            action(
              "Video Settings", icon: "slider.horizontal.3", id: "video", perform: showVideoSettings
            ),
          ]))
      groups.append(
        UIMenu(
          options: .displayInline,
          children: [
            action("Profile: \(state.profile)", icon: "server.rack", id: "profile", enabled: false)
            {}
          ]))
      return UIMenu(children: groups)
    }

    private func linkMenu(_ state: State) -> UIMenu {
      var links = [
        action("Copy Link", icon: "link", id: "copyLink", enabled: state.hasLink) { [store] in
          store.pasteboard.write(store.navigation.url)
        }
      ]
      if let percent = state.zoom {
        links.append(
          action(
            "Reset Zoom (\(percent)%)", icon: "arrow.down.right.and.arrow.up.left", id: "resetZoom"
          ) { [store] in
            store.resetZoom()
          })
      }
      return UIMenu(options: .displayInline, children: links)
    }

    private func chromeMenu(_ chrome: ChromeBrowserState, canControl: Bool) -> UIMenu {
      let commands = ChromePageCommand.menu(chrome).enumerated().map { index, command in
        let item = action(
          command.title, icon: command.symbol, id: "chrome.\(index)", enabled: canControl
        ) { [store] in store.chromeTab(command.action) }
        if command.selected { item.state = .on }
        if case .close = command.action { item.attributes.insert(.destructive) }
        return item
      }
      return UIMenu(title: "Chrome Tabs", options: .displayInline, children: commands)
    }

    private func control(_ status: RemoteControlStatus) -> UIMenuElement {
      let button: UIAction
      if status.kind == .inControl {
        button = action("Hand Back to Agent", icon: "hand.point.up.left.fill", id: "menu.handBack")
        { [store] in
          store.releaseControl()
        }
      } else if status.canTakeOver {
        button = action("Take Over", icon: "hand.point.up.left", id: "menu.takeOver") { [store] in
          store.takeControl()
        }
      } else {
        return action(status.message, icon: "eye", id: "menu.control", enabled: false) {}
      }
      return UIMenu(title: status.message, options: .displayInline, children: [button])
    }

    private func siteButton(_ mode: RemoteViewportMode) -> UIAction {
      let site = mode.requestsMobileSite
      return action(
        site ? "Request Desktop Website" : "Request Mobile Website",
        icon: site ? "desktopcomputer" : "iphone",
        id: "viewport.mobileSite", enabled: mode.isMobile
      ) { [store] in store.requestMobileWebsite(!site) }
    }

    private func viewport(_ state: State) -> UIMenu {
      let current = state.mode
      func choice(_ mode: RemoteViewportMode, id: String, icon: String? = nil) -> UIAction {
        let item = action(mode.title, icon: icon, id: "viewport.\(id)") { [store] in
          store.viewportMode = mode
        }
        item.state = current == mode ? .on : .off
        return item
      }
      var presets = RemoteViewportMode.presets.map {
        choice(.fixed($0), id: "preset.\($0.width)x\($0.height)")
      }
      presets.append(
        action("Custom Size…", icon: "pencil", id: "viewport.custom", perform: editCustomSize))
      let fixed = UIMenu(
        title: current.fixedTitle, image: UIImage(systemName: "ruler"),
        identifier: .init("remote-browser.viewport.fixed"), children: presets)
      let mobile = RemoteViewportMode.mobile(site: current.requestsMobileSite)
      var items: [UIMenuElement] = [
        choice(.keep, id: "keep", icon: RemoteViewportMode.keep.icon),
        choice(.fitWindow, id: "fit", icon: RemoteViewportMode.fitWindow.icon),
        fixed, choice(mobile, id: "mobile", icon: mobile.icon),
      ]
      if !state.canControl {
        items.append(
          action("Applies while you are in control", id: "viewport.note", enabled: false) {})
      }
      return UIMenu(
        title: "Viewport: \(current.title)", image: UIImage(systemName: "aspectratio"),
        identifier: .init("remote-browser.viewport"), children: items)
    }

    private func action(
      _ title: String, icon: String? = nil, id: String, enabled: Bool = true,
      perform: @escaping @MainActor () -> Void
    ) -> UIAction {
      let identifier = "remote-browser.\(id)"
      let action = UIAction(
        title: title, image: icon.flatMap { UIImage(systemName: $0) },
        identifier: UIAction.Identifier(identifier), attributes: enabled ? [] : .disabled
      ) { _ in perform() }
      action.accessibilityIdentifier = identifier
      return action
    }
  }

  final class RemoteCustomSizeSheet: UITableViewController {
    private let widthField = UITextField()
    private let heightField = UITextField()
    private let sharp = UISwitch()
    private let apply: (RemoteViewportSize) -> Void

    init(initial: RemoteViewportSize, apply: @escaping (RemoteViewportSize) -> Void) {
      self.apply = apply
      super.init(style: .insetGrouped)
      title = "Custom Size"
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        })
      let save = UIBarButtonItem(
        title: "Apply", style: .prominent, target: self, action: #selector(save))
      save.accessibilityIdentifier = "remote-browser.viewport.custom.apply"
      navigationItem.rightBarButtonItem = save
      configure(widthField, title: "Width", value: initial.width)
      configure(heightField, title: "Height", value: initial.height)
      sharp.accessibilityLabel = "Sharp Text (2× pixels)"
      sharp.accessibilityIdentifier = "remote-browser.viewport.custom.sharp"
      sharp.isOn = initial.dpr > 1
      validateFields()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure(_ field: UITextField, title: String, value: Int) {
      field.text = value.formatted()
      field.textAlignment = .right
      field.accessibilityLabel = title
      field.accessibilityIdentifier = "remote-browser.viewport.custom.\(title.lowercased())"
      field.keyboardType = .numberPad
      field.clearsOnBeginEditing = false
      field.placeholder = title
      field.frame.size = CGSize(width: 125, height: 44)
      field.addTarget(self, action: #selector(validateFields), for: .editingChanged)
    }

    private var size: RemoteViewportSize? {
      RemoteSizeForm.parse(
        width: widthField.text ?? "", height: heightField.text ?? "", sharp: sharp.isOn)
    }

    @objc private func validateFields() {
      navigationItem.rightBarButtonItem?.isEnabled = size != nil
    }

    @objc private func save() {
      guard let size else { return }
      apply(size)
      dismiss(animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      section == 0 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      section == 0 ? "Remote size in CSS pixels" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int)
      -> String?
    {
      section == 0 ? "200 to 3840 pixels on each side." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
      -> UITableViewCell
    {
      let cell = UITableViewCell()
      cell.selectionStyle = .none
      let control: UIControl =
        indexPath.section == 1 ? sharp : (indexPath.row == 0 ? widthField : heightField)
      var content = cell.defaultContentConfiguration()
      content.text = control.accessibilityLabel
      cell.contentConfiguration = content
      cell.accessoryView = control
      return cell
    }
  }
#endif
