import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The current profile is shown as a chip even where the browser has only one profile.
final class BrowserProfileMenu: NativeLayoutView {
  private let model: BrowserTabModel
  private let environment: BrowserEnvironment
  private let sheet: (BrowserTabSheet) -> Void
  private let chip = BrowserProfileChip(profile: nil)
  private let button = BrowserButton("", identifier: "browser.profileChip", style: .plain)
  private let observation = NativeObservation()
  #if os(macOS)
    private var popover: NSPopover?
  #endif

  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    sheet: @escaping (BrowserTabSheet) -> Void
  ) {
    self.model = model
    self.environment = environment
    self.sheet = sheet
    super.init(frame: .zero)
    addSubview(chip)
    addSubview(button)
    button.pressed = { [weak self] in self?.show() }
    observation.bind {
      model.profile
    } update: { [weak self] profile in
      guard let self else { return }
      chip.setProfile(profile)
      let label = "Profile: \(profile?.name ?? "deleted")"
      #if os(macOS)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        chip.setAccessibilityElement(false)
      #else
        button.accessibilityLabel = label
        chip.isAccessibilityElement = false
        chip.accessibilityElementsHidden = true
      #endif
      invalidateMeasurement()
    }
    #if os(macOS)
      attachmentDidChange = { [weak self] mounted in
        if !mounted { self?.popover?.close() }
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: min(160, chip.intrinsicContentSize.width), height: 26)
  }

  override func arrange(in rect: CGRect) {
    chip.frame = CGRect(x: 0, y: rect.midY - 11, width: rect.width, height: 22)
    button.place(in: rect)
  }

  private func show() {
    #if os(macOS)
      if let popover, popover.isShown {
        popover.performClose(nil)
        return
      }
    #endif
    let controller = NativeViewController()
    let choose: (UUID?) -> Void = { [weak self, weak controller] selected in
      guard let self else { return }
      let action = { [model, environment, sheet] in
        if let selected {
          environment.openTab(url: nil, profileID: selected, opener: model)
        } else {
          sheet(.profiles)
        }
      }
      #if os(macOS)
        popover?.performClose(nil)
        action()
      #else
        controller?.dismiss(animated: true, completion: action)
      #endif
    }
    let menu = BrowserProfileMenuContent(model: model, environment: environment, pick: choose)
    controller.view = menu
    controller.preferredContentSize = menu.contentSizeThatFits()
    #if os(macOS)
      let panel = NSPopover()
      panel.contentViewController = controller
      panel.contentSize = controller.preferredContentSize
      panel.behavior = .transient
      popover = panel
      panel.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      controller.modalPresentationStyle = .popover
      controller.popoverPresentationController?.sourceView = button
      controller.popoverPresentationController?.sourceRect = button.bounds
      BrowserSheets.presenter(of: self)?.present(controller, animated: true)
    #endif
  }
}

final class BrowserProfileMenuContent: NativeLayoutView {
  private let title = BrowserLabel.browserLabel("New Tab in Profile", secondary: true)
  private let manage = BrowserButton("Manage Profiles…", style: .plain)
  private let observation = NativeObservation()
  private let list = BrowserRowList(rowHeight: 42)
  private var count = 0

  init(model: BrowserTabModel, environment: BrowserEnvironment, pick: @escaping (UUID?) -> Void) {
    super.init(frame: .zero)
    title.font = .preferredFont(forTextStyle: .caption1)
    addSubview(title)
    addSubview(list)
    addSubview(manage)
    manage.pressed = { pick(nil) }
    observation.observe { [weak self] in
      guard let self else { return }
      let store = environment.profiles
      let current = store.defaultProfileID
      count = store.profiles.count
      list.show(store.profiles) {
        BrowserButton("", style: .plain)
      } update: { button, profile in
        let label = current == profile.id ? "\(profile.name) (default)" : profile.name
        let avatar = BrowserProfileAvatar.image(for: profile, size: 18)
        button.setLabel(label)
        button.browserID("browser.profileMenu.\(profile.name)")
        #if os(macOS)
          button.image = avatar
          button.imagePosition = .imageLeading
          button.alignment = .natural
        #else
          button.configuration?.image = avatar
          button.configuration?.imagePadding = 8
          button.contentHorizontalAlignment = .leading
        #endif
        button.pressed = { pick(profile.id) }
      }
      invalidateMeasurement()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: 260, height: CGFloat(min(count, 8)) * 42 + 92)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
    #else
      let body = rect.inset(by: safeAreaInsets)
    #endif
    let width = max(0, body.width - 24)
    title.frame = CGRect(x: body.minX + 12, y: body.minY + 10, width: width, height: 20)
    list.frame = CGRect(
      x: body.minX + 12, y: body.minY + 36, width: width, height: max(1, body.height - 92))
    manage.frame = CGRect(x: body.minX + 12, y: body.maxY - 52, width: width, height: 44)
  }
}
