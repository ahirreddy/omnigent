#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// Navigation buttons and the address field retain identity while the stream changes.
  final class RemoteBrowserToolbar: NativeLayoutView {
    private let store: RemoteBrowserStore
    private let back: NativeButton
    private let forward: NativeButton
    private let load: NativeButton
    private let address: RemoteAddressField
    private let viewport: RemoteViewportMenu
    private let video: NativeButton
    private let profile = NativeLabel(
      font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
    private let server = NativeIcon(symbol: "server.rack")
    private let observation = NativeObservation()
    private let popover = NativePopover()

    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let loading: Bool
      let ended: Bool
      let profile: String
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      back = NativeButton(
        "Back", symbol: "chevron.backward", id: "remote-browser.back", iconOnly: true)
      forward = NativeButton(
        "Forward", symbol: "chevron.forward", id: "remote-browser.forward", iconOnly: true)
      load = NativeButton(
        "Reload", symbol: "arrow.clockwise", id: "remote-browser.reload", iconOnly: true)
      video =
        store.isChrome
        ? NativeButton(
          "Chrome Tabs", symbol: "square.on.square", id: "remote-browser.chromeTabs",
          iconOnly: true)
        : NativeButton(
          "Video Settings", symbol: "slider.horizontal.3", id: "remote-browser.video",
          iconOnly: true)
      address = RemoteAddressField(store: store)
      viewport = RemoteViewportMenu(store: store)
      super.init(frame: .zero)
      viewport.isHidden = store.isChrome
      back.onPress = { [store] in store.navigate(.back) }
      forward.onPress = { [store] in store.navigate(.forward) }
      load.onPress = { [store] in store.navigate(store.loadAction) }
      video.onPress = { [weak self] in
        guard let self else { return }
        if self.store.isChrome { self.showChromeTabs() } else { self.videoSettings() }
      }
      profile.identify("remote-browser.profile")
      for child in [back, forward, load, address, viewport, video, server, profile] as [NativeView] {
        addSubview(child)
      }
      attachmentDidChange = { [weak self] attached in
        if !attached { self?.popover.close(animated: false) }
      }
      observation.bind {
        let nav = store.navigation
        return State(
          back: nav.canGoBack, forward: nav.canGoForward, loading: store.loadAction == .stop,
          ended: store.navigationDisabled, profile: store.isChrome ? "Chrome" : store.profile)
      } update: { [weak self] in
        self?.show($0)
      }
    }

    private func show(_ state: State) {
      back.isEnabled = state.back && !state.ended
      forward.isEnabled = state.forward && !state.ended
      load.isEnabled = !state.ended
      let title = state.loading ? "Stop" : "Reload"
      load.setTitle(title)
      load.setHelp(title)
      load.setSymbol(state.loading ? "xmark" : "arrow.clockwise")
      load.identify(state.loading ? "remote-browser.stop" : "remote-browser.reload")
      profile.value = state.profile
      profile.setToolTip(
        store.isChrome ? "Chrome on the session’s host" : "Remote browser profile: \(state.profile)"
      )
      video.isEnabled = !store.isChrome || !state.ended
      requestLayout()
    }

    private func showChromeTabs() {
      guard let chrome = store.snapshot.chrome else { return }
      let items = ChromePageCommand.menu(chrome).map { command in
        NativeMenuItem(
          title: command.title, symbol: command.symbol, isSelected: command.selected,
          separatorBefore: command.action == .new
        ) { [store] in
          store.chromeTab(command.action)
        }
      }
      let menu = NativeMenu.makeNSMenu(items)
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: video.bounds.maxY), in: video)
    }

    private func videoSettings() {
      if popover.isPresented {
        popover.close()
        return
      }
      let settings = RemoteStreamSettingsView(store: store)
      settings.done = { [weak self] in self?.popover.close() }
      popover.present(settings, size: CGSize(width: 340, height: 354), from: video)
    }

    override func arrange(in rect: CGRect) {
      let slot = min(32, max(1, rect.width / 8))
      let available = max(0, rect.width - slot * (store.isChrome ? 4 : 5) - 16)
      let name = min(156, max(0, available - 216), profile.lineWidth + 24)
      let rtl = isLayoutRightToLeft
      var offset: CGFloat = 8
      func place(_ view: NativeView, _ width: CGFloat, _ height: CGFloat, gap: CGFloat = 0) {
        let left = rtl ? rect.width - offset - width : offset
        view.place(
          x: left, y: floor((rect.height - height) / 2), width: width, height: height)
        offset += width + gap
      }
      for button in [back, forward, load] { place(button, slot, 28) }
      place(address, max(0, available - name), 30)
      if !store.isChrome { place(viewport, slot, 28) }
      place(video, slot, 28)
      profile.isHidden = name < 32
      server.isHidden = profile.isHidden
      if !profile.isHidden {
        place(server, 16, 16, gap: 4)
        place(profile, name - 20, 16)
      }
    }
  }

  final class RemoteAddressField: NativeLayoutView, NSTextFieldDelegate {
    private let store: RemoteBrowserStore
    private let input = NSTextField()
    private let icon = NativeIcon()
    private let observation = NativeObservation()
    private struct State: Equatable {
      let url: String
      let ended: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      input.delegate = self
      input.isBordered = false
      input.drawsBackground = false
      input.focusRingType = .none
      input.lineBreakMode = .byTruncatingMiddle
      input.placeholderString = "Search or enter address"
      input.identify("remote-browser.address", label: "Search or enter address")
      addSubview(icon)
      addSubview(input)
      observation.bind {
        State(url: store.navigation.url, ended: store.navigationDisabled)
      } update: { [weak self] in
        self?.show($0)
      }
    }

    private func show(_ state: State) {
      let secure = state.url.hasPrefix("https:")
      icon.show(symbol: secure ? "lock.fill" : "globe")
      icon.configureAccessibility(label: secure ? "Secure" : "Page")
      input.isEnabled = !state.ended
      revert()
    }

    private func revert() {
      let url = store.navigation.url
      input.stringValue = url == "about:blank" ? "" : url
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      icon.place(x: rtl ? rect.width - 26 : 10, y: rect.midY - 8, width: 16, height: 16)
      let height = ceil(input.intrinsicContentSize.height)
      input.place(
        x: rtl ? 10 : 32, y: floor(rect.midY - height / 2), width: max(0, rect.width - 42),
        height: height)
      updateBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBorder()
    }

    private func updateBorder() {
      let focused = input.currentEditor() != nil
      setSurface(
        background: NSColor.primaryLabel.withAlphaComponent(focused ? 0.11 : 0.07),
        border: NSColor.controlAccent.withAlphaComponent(0.6), borderWidth: focused ? 1.5 : 0,
        cornerRadius: bounds.height / 2, continuous: false)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      if let editor = input.currentEditor() as? NSTextView {
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
      }
      updateBorder()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      revert()
      updateBorder()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      if selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() {
        guard store.submitAddress(input.stringValue) else { return true }
      } else if selector != #selector(NSResponder.cancelOperation(_:)) {
        return false
      }
      unsafe window?.makeFirstResponder(nil)
      revert()
      return true
    }
  }

  final class RemoteBrowserControlStrip: NativeLayoutView {
    private let store: RemoteBrowserStore
    private let icon = NativeIcon()
    private let caption = NativeLabel(
      font: .preferredFont(forTextStyle: .callout), secondary: true, lines: 1)
    private let button = NativeButton("")
    private let rule = NativeRule()
    private let observation = NativeObservation()

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      configureAccessibility(id: "remote-browser.control", role: .group, isElement: true)
      button.controlSize = .small
      button.onPress = { [weak self] in self?.changeControl() }
      for child in [icon, caption, button, rule] as [NativeView] { addSubview(child) }
      applyBackground()
      observation.bind {
        RemoteControlStatus(connection: store.snapshot.connection, control: store.snapshot.control)
      } update: { [weak self] in
        self?.show($0)
      }
    }

    private func applyBackground() { setSurface(background: .windowBackgroundColor) }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBackground()
    }

    private func show(_ state: RemoteControlStatus) {
      isHidden = state.kind == .unavailable
      let owner = state.kind == .inControl
      icon.show(symbol: owner ? "hand.point.up.left" : "eye")
      caption.value = state.message
      caption.setToolTip(state.message)
      button.setTitle(owner ? "Hand Back to Agent" : "Take Over")
      button.isHidden = !owner && !state.canTakeOver
      button.identify(owner ? "remote-browser.handBack" : "remote-browser.takeOver")
      requestLayout()
    }

    private func changeControl() {
      let state = RemoteControlStatus(
        connection: store.snapshot.connection, control: store.snapshot.control)
      if state.kind == .inControl {
        store.releaseControl()
      } else if state.canTakeOver {
        store.takeControl()
      }
    }

    override func arrange(in rect: CGRect) {
      let rtl = isLayoutRightToLeft
      let width = button.isHidden ? 0 : ceil(button.contentSizeThatFits().width)
      icon.place(x: rtl ? rect.width - 28 : 12, y: rect.midY - 8, width: 16, height: 16)
      caption.place(
        x: rtl ? width + 20 : 36, y: rect.midY - 9, width: max(0, rect.width - width - 56),
        height: 18)
      button.place(
        x: rtl ? 12 : rect.width - width - 12, y: rect.midY - 12, width: width, height: 24)
      rule.place(x: 0, y: rect.height - 1, width: rect.width, height: 1)
    }
  }
#endif
