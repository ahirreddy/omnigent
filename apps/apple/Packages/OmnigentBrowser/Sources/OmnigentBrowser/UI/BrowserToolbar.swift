import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Compact controls for standalone windows. Workspace tabs have an omnibox and profile tools.
final class BrowserToolbar: NativeLayoutView {
  private let controller: BrowserController
  private let back = BrowserButton("Back", icon: "chevron.backward", style: .plain)
  private let forward = BrowserButton("Forward", icon: "chevron.forward", style: .plain)
  private let load = BrowserButton("Reload", icon: "arrow.clockwise", style: .plain)
  private let address = BrowserTextField("Address", identifier: "browser.address")
  private let issue = BrowserLabel.browserLabel("", lines: 0)
  private let downloads: BrowserDownloadsButton
  private let picker: BrowserEnginePicker
  private let navigation = NativeObservation()
  private let url = NativeObservation()
  #if os(macOS)
    private let progress = NSProgressIndicator()
    private let step: CGFloat = 30
  #else
    private let progress = UIProgressView(progressViewStyle: .default)
    private let step: CGFloat = 44
  #endif

  init(controller: BrowserController) {
    self.controller = controller
    downloads = BrowserDownloadsButton(presenter: controller.presenter)
    picker = BrowserEnginePicker(controller: controller)
    super.init(frame: .zero)
    issue.font = .preferredFont(forTextStyle: .caption1)
    issue.textColor = .systemRed
    issue.isHidden = true
    #if os(macOS)
      progress.style = .bar
      progress.maxValue = 1
      progress.isIndeterminate = false
    #else
      address.autocapitalizationType = .none
      address.autocorrectionType = .no
      address.keyboardType = .URL
      address.returnKeyType = .go
    #endif
    for child in [back, forward, load, address, downloads, picker, progress, issue]
      as [BrowserPlatformView]
    {
      addSubview(child)
    }
    back.pressed = { controller.tab?.goBack() }
    forward.pressed = { controller.tab?.goForward() }
    load.pressed = {
      guard let tab = controller.tab else { return }
      if tab.state.isLoading { tab.stopLoading() } else { tab.reload() }
    }
    address.submit = { [weak self] in self?.submitAddress() }
    url.bind {
      controller.tab?.state.url ?? controller.requestedURL
    } update: { [weak self] in
      self?.address.value = $0?.absoluteString ?? ""
    }
    navigation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func update() {
    let state = controller.tab?.state
    let loading = state?.isLoading == true
    back.isEnabled = state?.canGoBack == true
    forward.isEnabled = state?.canGoForward == true
    load.isEnabled = state != nil
    load.setLabel(loading ? "Stop" : "Reload", icon: loading ? "xmark" : "arrow.clockwise")
    progress.isHidden = !loading
    let value = state?.estimatedProgress ?? 0
    #if os(macOS)
      progress.doubleValue = value.isFinite ? value : 0
    #else
      progress.progress = value.isFinite ? Float(value) : 0
    #endif
  }

  private func submitAddress() {
    do {
      try controller.load(addressText: address.value)
      issue.isHidden = true
      #if os(iOS)
        address.resignFirstResponder()
      #endif
    } catch {
      issue.browserText = error.localizedDescription
      issue.isHidden = false
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 520
    let error = issue.isHidden ? 0 : issue.contentSizeThatFits(width: max(1, width - 16)).height + 4
    return CGSize(width: width, height: step + 14 + error)
  }

  override func arrange(in rect: CGRect) {
    let room = max(1, rect.width - 16)
    let slot = min(step, floor(room / 7))
    let menu = min(max(74, picker.intrinsicContentSize.width), floor(room / 4))
    let widths = [slot, slot, slot, max(0, room - slot * 4 - menu - 8), slot, menu]
    var offset: CGFloat = 8
    let children: [BrowserPlatformView] = [back, forward, load, address, downloads, picker]
    for (child, width) in zip(children, widths) {
      if child === address || child === downloads { offset += 4 }
      let height = child === address ? min(step, max(24, child.intrinsicContentSize.height)) : step
      child.place(
        in: CGRect(
          x: isLayoutRightToLeft ? rect.width - offset - width : offset,
          y: 5 + (step - height) / 2, width: width, height: height))
      offset += width
    }
    issue.frame = CGRect(x: 8, y: step + 8, width: room, height: max(0, rect.height - step - 14))
    progress.frame = CGRect(x: 0, y: rect.height - 3, width: rect.width, height: 3)
  }
}

/// Engine commands are backed by the controller's offered engines, even before activation.
final class BrowserEnginePicker: NativeLayoutView {
  private let controller: BrowserController
  private let observation = NativeObservation()
  #if os(macOS)
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  #else
    private let popup = UIButton(configuration: .plain())
  #endif

  init(controller: BrowserController) {
    self.controller = controller
    super.init(frame: .zero)
    popup.browserID("browser.enginePicker")
    addSubview(popup)
    observation.observe { [weak self] in self?.update() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { popup.intrinsicContentSize }

  private func update() {
    let options = controller.offeredEngines
    let current = controller.activeEngine ?? controller.preferences.engine
    #if os(macOS)
      let menu = NSMenu()
      for kind in options {
        let item = menu.addItem(
          withTitle: kind.displayName, action: #selector(selectEngine(_:)), keyEquivalent: "")
        item.representedObject = kind
        item.target = self
        item.state = kind == current ? .on : .off
      }
      popup.menu = menu
      popup.selectItem(withTitle: current.displayName)
    #else
      popup.configuration?.title = current.displayName
      popup.showsMenuAsPrimaryAction = true
      popup.menu = UIMenu(
        children: options.map { [controller] option in
          UIAction(title: option.displayName, state: option == current ? .on : .off) { _ in
            controller.switchEngine(to: option)
          }
        })
    #endif
    invalidateMeasurement()
  }

  #if os(macOS)
    @objc private func selectEngine(_ sender: NSMenuItem) {
      if let engine = sender.representedObject as? BrowserEngineKind {
        controller.switchEngine(to: engine)
      }
    }
  #endif
}
