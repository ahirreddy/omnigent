#if os(iOS)
  import OmnigentBrowser
  import OmnigentCoreFFI
  import UIKit
  import OmnigentPlatform

  /// The interactive glass is confined to controls instead of covering the page's gestures.
  final class RemoteGlass: UIVisualEffectView {
    init(interactive: Bool = true) {
      let glass = UIGlassEffect(style: .regular)
      glass.isInteractive = interactive
      super.init(effect: glass)
      cornerConfiguration = .capsule()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  }

  extension UIButton {
    func remoteButton(_ title: String, icon: String, id: String, glass: Bool = false) {
      var style = glass ? Configuration.glass() : .plain()
      style.contentInsets = .zero
      style.image = UIImage(systemName: icon)
      style.preferredSymbolConfigurationForImage = .init(textStyle: .title3)
      style.baseForegroundColor = .label
      style.cornerStyle = .capsule
      configuration = style
      accessibilityLabel = title
      accessibilityIdentifier = "remote-browser.\(id)"
    }
  }

  /// Keeps the editing field mounted across page events so a redirect never disturbs the caret.
  final class RemoteAddressPill: UIView, UITextFieldDelegate {
    let menu = UIButton()
    var editingChanged: (() -> Void)?
    private(set) var editing = false
    private let store: RemoteBrowserStore
    private let glass = RemoteGlass()
    private let domain = UIButton()
    private let reload = UIButton()
    private let field = UITextField()
    private let clear = UIButton()
    private let search = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    private let progress = BrowserLoadingProgress(identifier: "remote-browser.progress")
    private let observation = NativeObservation()

    private struct State: Equatable {
      let url: String
      let loading: Bool
      let progress: Double
      let ended: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      addSubview(glass)
      for view in [menu, domain, reload, field, clear, search] as [UIView] {
        glass.contentView.addSubview(view)
      }
      addSubview(progress)
      menu.remoteButton("Page Menu", icon: "list.bullet.below.rectangle", id: "menu")
      menu.showsMenuAsPrimaryAction = true
      domain.accessibilityHint = "Edits the address"
      domain.accessibilityIdentifier = "remote-browser.address"
      domain.addTarget(self, action: #selector(beginEditing), for: .primaryActionTriggered)
      reload.addTarget(self, action: #selector(load), for: .primaryActionTriggered)
      setUpField()
      showControls()
      observation.bind {
        let navigation = store.navigation
        return State(
          url: navigation.url, loading: navigation.loading, progress: navigation.progress,
          ended: store.navigationDisabled)
      } update: { [weak self] in
        self?.update($0)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
      super.layoutSubviews()
      glass.frame = bounds
      let start = CGRect(x: 0, y: 2, width: 44, height: 44)
      let end = CGRect(x: bounds.width - 44, y: 2, width: 44, height: 44)
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      menu.frame = rtl ? end : start
      search.frame = menu.frame
      domain.frame = CGRect(x: 46, y: 2, width: max(0, bounds.width - 92), height: 44)
      reload.frame = rtl ? start : end
      clear.frame = reload.frame
      let extra: CGFloat = clear.isHidden ? 36 : 0
      field.frame = CGRect(
        x: rtl ? 44 - extra : 44, y: 2, width: max(0, bounds.width - 88 + extra), height: 44)
      progress.frame = CGRect(
        x: 20, y: bounds.height - 2.5, width: max(0, bounds.width - 40), height: 2.5)
    }

    private func setUpField() {
      search.contentMode = .center
      search.tintColor = .secondaryLabel
      search.isAccessibilityElement = false
      field.accessibilityIdentifier = "remote-browser.address"
      field.placeholder = "Search or enter website"
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.keyboardType = .webSearch
      field.returnKeyType = .go
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.delegate = self
      field.addTarget(self, action: #selector(updateClear), for: .editingChanged)
      clear.remoteButton("Clear", icon: "xmark.circle.fill", id: "address.clear")
      clear.configuration?.baseForegroundColor = .secondaryLabel
      clear.addTarget(self, action: #selector(clearText), for: .primaryActionTriggered)
    }

    private func update(_ state: State) {
      let address = RemoteAddressDisplay(url: state.url)
      domain.configuration = address.buttonConfiguration()
      domain.accessibilityLabel =
        address.isEmpty ? "Search or enter website" : "Address, \(address.domain)"
      domain.accessibilityValue = address.isSecure ? "Secure" : nil
      domain.isEnabled = !state.ended
      if state.loading && !store.isChrome {
        reload.remoteButton("Stop", icon: "xmark", id: "stop")
      } else {
        reload.remoteButton("Reload", icon: "arrow.clockwise", id: "reload")
      }
      reload.isEnabled = !state.ended
      progress.update(loading: state.loading, progress: state.progress)
    }

    @objc private func load() { store.navigate(store.loadAction) }

    @objc private func beginEditing() {
      let url = store.navigation.url
      field.text = url == "about:blank" ? "" : url
      editing = true
      showControls()
      editingChanged?()
      field.becomeFirstResponder()
      field.selectAll(nil)
    }

    @objc private func clearText() {
      field.text = ""
      updateClear()
    }

    @objc private func updateClear() {
      clear.isHidden = !editing || field.text?.isEmpty != false
      setNeedsLayout()
    }

    private func showControls() {
      for view in [menu, domain, reload] { view.isHidden = editing }
      field.isHidden = !editing
      search.isHidden = !editing
      updateClear()
    }

    @objc func cancelEditing() {
      guard editing else { return }
      editing = false
      field.resignFirstResponder()
      showControls()
      editingChanged?()
    }

    func textFieldDidEndEditing(_ textField: UITextField) { cancelEditing() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if store.submitAddress(textField.text ?? "") { cancelEditing() }
      return false
    }
  }

  /// The same buttons live in the phone toolbar or beside the address on iPad.
  final class RemoteTouchButtons {
    private let store: RemoteBrowserStore
    private let back = UIButton()
    private let forward = UIButton()
    private let share = UIButton()
    private let control = UIButton()
    private let observation = NativeObservation()
    private var glass = false
    var toggleKeyboard: (() -> Void)?
    var buttons: [UIButton] { [back, forward, share, control] }

    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let link: URL?
      let status: RemoteControlStatus

      init(store: RemoteBrowserStore) {
        let navigation = store.navigation
        back = navigation.canGoBack && !store.navigationDisabled
        forward = navigation.canGoForward && !store.navigationDisabled
        link = RemoteAddressDisplay(url: navigation.url).isEmpty ? nil : URL(string: navigation.url)
        status = store.controlStatus
      }
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      back.addAction(UIAction { _ in store.navigate(.back) }, for: .primaryActionTriggered)
      forward.addAction(UIAction { _ in store.navigate(.forward) }, for: .primaryActionTriggered)
      control.addAction(
        UIAction { [weak self] _ in
          if store.isChrome {
            self?.toggleKeyboard?()
          } else if store.controlStatus.kind == .inControl {
            store.releaseControl()
          } else if store.controlStatus.canTakeOver {
            store.takeControl()
          }
        }, for: .primaryActionTriggered)
      share.addAction(UIAction { [weak self] _ in self?.shareLink() }, for: .primaryActionTriggered)
      observation.bind {
        State(store: store)
      } update: { [weak self] state in
        self?.update(state)
      }
    }

    weak var presenter: UIViewController?

    private func shareLink() {
      guard let url = State(store: store).link else { return }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      sheet.popoverPresentationController?.sourceView = share
      sheet.popoverPresentationController?.sourceRect = share.bounds
      presenter?.present(sheet, animated: true)
    }

    func install(in parent: UIView, glass: Bool) {
      guard back.superview !== parent else { return }
      self.glass = glass
      for button in buttons { parent.addSubview(button) }
      back.remoteButton("Back", icon: "chevron.backward", id: "back", glass: glass)
      forward.remoteButton("Forward", icon: "chevron.forward", id: "forward", glass: glass)
      share.remoteButton("Share", icon: "square.and.arrow.up", id: "share", glass: glass)
      update(State(store: store))
    }

    private func update(_ state: State) {
      back.isEnabled = state.back
      forward.isEnabled = state.forward
      share.isEnabled = state.link != nil
      if store.isChrome {
        control.remoteButton(
          "Toggle Keyboard", icon: "keyboard", id: "keyboardToggle", glass: glass)
        control.isEnabled = store.canSendInput
        return
      }
      let status = state.status
      if status.kind == .inControl {
        control.remoteButton(
          "Hand Back to Agent", icon: "hand.point.up.left.fill", id: "handBack", glass: glass)
        control.configuration?.baseForegroundColor = .tintColor
        control.configuration?.background.backgroundColor = .tintColor.withAlphaComponent(0.18)
        control.configuration?.background.backgroundInsets = .init(
          top: 5, leading: 0, bottom: 5, trailing: 0)
      } else if status.canTakeOver {
        let icon = status.needsYou ? "hand.raised.fill" : "hand.point.up.left"
        control.remoteButton("Take Over", icon: icon, id: "takeOver", glass: glass)
        if status.needsYou { control.configuration?.baseForegroundColor = .systemPink }
      } else {
        let icon = status.kind == .viewing ? "eye" : "hand.point.up.left"
        control.remoteButton(status.message, icon: icon, id: "control", glass: glass)
      }
      control.accessibilityValue = status.message
      control.isEnabled = status.canTakeOver || status.kind == .inControl
    }
  }

  extension RemoteBrowserStore {
    var controlStatus: RemoteControlStatus {
      RemoteControlStatus(connection: snapshot.connection, control: snapshot.control)
    }
  }
#endif
