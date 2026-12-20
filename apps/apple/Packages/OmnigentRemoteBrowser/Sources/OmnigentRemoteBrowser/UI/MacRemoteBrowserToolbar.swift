#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// Navigation buttons and the address field retain identity while the stream changes.
  final class RemoteBrowserToolbar: NSView {
    private let store: RemoteBrowserStore
    private let back = NSButton()
    private let forward = NSButton()
    private let load = NSButton()
    private let address: RemoteAddressField
    private let viewport: RemoteViewportMenu
    private let video = NSButton()
    private let profile = NSTextField(labelWithString: "")
    private let server = NSImageView()
    private let observation = NativeObservation()
    private var popover: NSPopover?

    private struct State: Equatable {
      let back: Bool
      let forward: Bool
      let loading: Bool
      let ended: Bool
      let profile: String
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      address = RemoteAddressField(store: store)
      viewport = RemoteViewportMenu(store: store)
      super.init(frame: .zero)
      for button in [back, forward, load, video] {
        button.target = self
        button.action = #selector(pressed(_:))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
      }
      configure(back, name: "Back", symbol: "chevron.backward", key: "back")
      configure(forward, name: "Forward", symbol: "chevron.forward", key: "forward")
      if store.isChrome {
        viewport.isHidden = true
        configure(video, name: "Chrome Tabs", symbol: "square.on.square", key: "chromeTabs")
      } else {
        configure(video, name: "Video Settings", symbol: "slider.horizontal.3", key: "video")
      }
      profile.font = .preferredFont(forTextStyle: .caption1)
      profile.textColor = .secondaryLabelColor
      profile.lineBreakMode = .byTruncatingTail
      profile.setAccessibilityIdentifier("remote-browser.profile")
      server.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
      server.contentTintColor = .secondaryLabelColor
      server.setAccessibilityElement(false)
      for child in [back, forward, load, address, viewport, video, server, profile] as [NSView] {
        addSubview(child)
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

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure(_ button: NSButton, name: String, symbol: String, key: String) {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
      button.toolTip = name
      button.setAccessibilityLabel(name)
      button.setAccessibilityIdentifier("remote-browser.\(key)")
    }

    private func show(_ state: State) {
      back.isEnabled = state.back && !state.ended
      forward.isEnabled = state.forward && !state.ended
      load.isEnabled = !state.ended
      if state.loading {
        configure(load, name: "Stop", symbol: "xmark", key: "stop")
      } else {
        configure(load, name: "Reload", symbol: "arrow.clockwise", key: "reload")
      }
      profile.stringValue = state.profile
      profile.toolTip =
        store.isChrome ? "Chrome on the session’s host" : "Remote browser profile: \(state.profile)"
      video.isEnabled = !store.isChrome || !state.ended
      needsLayout = true
    }

    @objc private func pressed(_ button: NSButton) {
      guard button.isEnabled else { return }
      if button === back {
        store.navigate(.back)
      } else if button === forward {
        store.navigate(.forward)
      } else if button === load {
        store.navigate(store.loadAction)
      } else if store.isChrome {
        showChromeTabs()
      } else {
        videoSettings()
      }
    }

    private func showChromeTabs() {
      guard let chrome = store.snapshot.chrome else { return }
      let menu = NSMenu()
      for command in ChromePageCommand.menu(chrome) {
        if case .new = command.action, !menu.items.isEmpty { menu.addItem(.separator()) }
        let item = menu.addItem(
          withTitle: command.title, action: #selector(chromeAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command.action
        item.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
        item.state = command.selected ? .on : .off
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: video.bounds.maxY), in: video)
    }

    @objc private func chromeAction(_ sender: NSMenuItem) {
      guard let action = sender.representedObject as? ChromeBrowserAction else { return }
      store.chromeTab(action)
    }

    private func videoSettings() {
      if let popover, popover.isShown {
        popover.performClose(nil)
        return
      }
      let popover = NSPopover()
      let controller = NSViewController()
      let settings = RemoteStreamSettingsView(store: store)
      settings.done = { [weak popover] in popover?.performClose(nil) }
      controller.view = settings
      popover.contentViewController = controller
      popover.behavior = .transient
      self.popover = popover
      popover.show(relativeTo: video.bounds, of: video, preferredEdge: .maxY)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        popover?.close()
        popover = nil
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
      super.layout()
      let slot = min(32, max(1, bounds.width / 8))
      let available = max(0, bounds.width - slot * (store.isChrome ? 4 : 5) - 16)
      let name = min(156, max(0, available - 216), ceil(profile.intrinsicContentSize.width) + 24)
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      var offset: CGFloat = 8
      func place(_ view: NSView, _ width: CGFloat, _ height: CGFloat, gap: CGFloat = 0) {
        let left = rtl ? bounds.width - offset - width : offset
        view.frame = CGRect(
          x: left, y: floor((bounds.height - height) / 2), width: width, height: height)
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

  final class RemoteAddressField: NSView, NSTextFieldDelegate {
    private let store: RemoteBrowserStore
    private let input = NSTextField()
    private let icon = NSImageView()
    private let observation = NativeObservation()
    private struct State: Equatable {
      let url: String
      let ended: Bool
    }

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      wantsLayer = true
      input.delegate = self
      input.isBordered = false
      input.drawsBackground = false
      input.focusRingType = .none
      input.lineBreakMode = .byTruncatingMiddle
      input.placeholderString = "Search or enter address"
      input.setAccessibilityIdentifier("remote-browser.address")
      input.setAccessibilityLabel(input.placeholderString)
      icon.contentTintColor = .secondaryLabelColor
      addSubview(icon)
      addSubview(input)
      observation.bind {
        State(url: store.navigation.url, ended: store.navigationDisabled)
      } update: { [weak self] in
        self?.show($0)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func show(_ state: State) {
      let secure = state.url.hasPrefix("https:")
      icon.image = NSImage(
        systemSymbolName: secure ? "lock.fill" : "globe",
        accessibilityDescription: secure ? "Secure" : "Page")
      input.isEnabled = !state.ended
      revert()
    }

    private func revert() {
      let url = store.navigation.url
      input.stringValue = url == "about:blank" ? "" : url
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      layer?.cornerRadius = bounds.height / 2
      icon.frame = CGRect(
        x: rtl ? bounds.width - 26 : 10, y: bounds.midY - 8, width: 16, height: 16)
      let height = ceil(input.intrinsicContentSize.height)
      input.frame = CGRect(
        x: rtl ? 10 : 32, y: floor(bounds.midY - height / 2), width: max(0, bounds.width - 42),
        height: height)
      updateBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBorder()
    }

    private func updateBorder() {
      let focused = input.currentEditor() != nil
      layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(focused ? 0.11 : 0.07).cgColor
      layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
      layer?.borderWidth = focused ? 1.5 : 0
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

  final class RemoteBrowserControlStrip: NSView {
    private let store: RemoteBrowserStore
    private let icon = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private let button = NSButton()
    private let observation = NativeObservation()

    init(store: RemoteBrowserStore) {
      self.store = store
      super.init(frame: .zero)
      setAccessibilityIdentifier("remote-browser.control")
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      caption.textColor = .secondaryLabelColor
      caption.font = .preferredFont(forTextStyle: .callout)
      caption.lineBreakMode = .byTruncatingTail
      button.bezelStyle = .rounded
      button.controlSize = .small
      button.target = self
      button.action = #selector(changeControl)
      button.setAccessibilityElement(true)
      for child in [icon, caption, button] as [NSView] { addSubview(child) }
      observation.bind {
        RemoteControlStatus(connection: store.snapshot.connection, control: store.snapshot.control)
      } update: { [weak self] in
        self?.show($0)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func show(_ state: RemoteControlStatus) {
      isHidden = state.kind == .unavailable
      let owner = state.kind == .inControl
      icon.image = NSImage(
        systemSymbolName: owner ? "hand.point.up.left" : "eye", accessibilityDescription: nil)
      caption.stringValue = state.message
      caption.toolTip = state.message
      button.title = owner ? "Hand Back to Agent" : "Take Over"
      button.isHidden = !owner && !state.canTakeOver
      button.setAccessibilityIdentifier(
        owner ? "remote-browser.handBack" : "remote-browser.takeOver")
      needsLayout = true
    }

    @objc private func changeControl() {
      let state = RemoteControlStatus(
        connection: store.snapshot.connection, control: store.snapshot.control)
      if state.kind == .inControl {
        store.releaseControl()
      } else if state.canTakeOver {
        store.takeControl()
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      NSColor.windowBackgroundColor.setFill()
      dirtyRect.fill()
      NSColor.separatorColor.setFill()
      CGRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let width = button.isHidden ? 0 : ceil(button.intrinsicContentSize.width)
      icon.frame = CGRect(
        x: rtl ? bounds.width - 28 : 12, y: bounds.midY - 8, width: 16, height: 16)
      caption.frame = CGRect(
        x: rtl ? width + 20 : 36, y: bounds.midY - 9, width: max(0, bounds.width - width - 56),
        height: 18)
      button.frame = CGRect(
        x: rtl ? 12 : bounds.width - width - 12, y: bounds.midY - 12, width: width, height: 24)
    }
  }
#endif
