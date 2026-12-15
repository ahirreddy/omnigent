public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Downloads for all profiles or one tab's profile, including the save preferences.
public final class BrowserDownloadsController: NativeViewController {
  private let list: BrowserDownloadsView

  /// Pass a profile identifier to restrict the list to that profile.
  public init(
    center: BrowserDownloadCenter, settings: BrowserDownloadSettings,
    profileIdentifier: String? = nil
  ) {
    list = BrowserDownloadsView(
      center: center, settings: settings, profileIdentifier: profileIdentifier)
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 380, height: 320)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Displays the native download list and settings.
  public override func loadView() { view = list }
}

final class BrowserDownloadsButton: NativeLayoutView {
  private let presenter: BrowserPromptPresenter
  private let action = BrowserButton(
    "Downloads", icon: "arrow.down.circle", identifier: "browser.downloads", style: .plain)
  private let observation = NativeObservation()
  #if os(macOS)
    private var popover: NSPopover?
  #endif
  var profileIdentifier: String? {
    didSet { if profileIdentifier != oldValue { observe() } }
  }

  init(presenter: BrowserPromptPresenter, profileIdentifier: String? = nil) {
    self.presenter = presenter
    self.profileIdentifier = profileIdentifier
    super.init(frame: .zero)
    addSubview(action)
    action.pressed = { [weak self] in self?.showDownloads() }
    observe()
    #if os(macOS)
      attachmentDidChange = { [weak self] mounted in
        if !mounted { self?.popover?.close() }
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func observe() {
    let center = presenter.downloadCenter
    observation.bind { [profileIdentifier] in
      let items = profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items
      return items.contains { !$0.state.isFinal }
    } update: { [weak self] active in
      self?.action.setLabel(
        "Downloads", icon: active ? "arrow.down.circle.fill" : "arrow.down.circle")
    }
  }

  private func showDownloads() {
    #if os(macOS)
      if let popover, popover.isShown {
        popover.performClose(nil)
        return
      }
    #endif
    let controller = BrowserDownloadsController(
      center: presenter.downloadCenter, settings: presenter.downloadSettings,
      profileIdentifier: profileIdentifier)
    #if os(macOS)
      let panel = NSPopover()
      panel.contentViewController = controller
      panel.behavior = .transient
      panel.contentSize = controller.preferredContentSize
      popover = panel
      panel.show(relativeTo: action.bounds, of: action, preferredEdge: .maxY)
    #else
      controller.modalPresentationStyle = .popover
      controller.popoverPresentationController?.sourceView = action
      controller.popoverPresentationController?.sourceRect = action.bounds
      BrowserSheets.presenter(of: self)?.present(controller, animated: true)
    #endif
  }
}

final class BrowserDownloadsView: NativeLayoutView {
  private let list = BrowserRowList(rowHeight: 78)
  private let empty = BrowserLabel.browserLabel("No Downloads")
  private let preferences = DownloadSettingsControls(inForm: false)
  private let items = NativeObservation()
  private let selection = NativeObservation()

  init(
    center: BrowserDownloadCenter, settings: BrowserDownloadSettings,
    profileIdentifier: String? = nil
  ) {
    super.init(frame: CGRect(x: 0, y: 0, width: 380, height: 320))
    identify("browser.downloadsList")
    #if os(macOS)
      empty.alignment = .center
    #else
      empty.textAlignment = .center
      backgroundColor = .systemBackground
    #endif
    empty.font = .preferredFont(forTextStyle: .headline)
    for child in [list, empty, preferences] as [BrowserPlatformView] { addSubview(child) }
    items.observe { [weak self] in
      let downloads = profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items
      self?.show(downloads)
    }
    selection.observe { [weak self] in
      guard let self else { return }
      preferences.show(settings, in: NativeViewContext(view: self))
      requestLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func show(_ downloads: [BrowserDownload]) {
    empty.isHidden = !downloads.isEmpty
    list.isHidden = downloads.isEmpty
    list.show(downloads) {
      BrowserDownloadRow()
    } update: { row, download in
      row.show(download)
    }
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
    #else
      let body = rect.inset(by: safeAreaInsets)
    #endif
    let width = max(1, body.width - 20)
    let height = preferences.height(at: width)
    preferences.frame = CGRect(
      x: body.minX + 10, y: body.maxY - height - 10, width: width, height: height)
    list.frame = CGRect(
      x: body.minX, y: body.minY, width: body.width, height: max(0, body.height - height - 20))
    empty.frame = CGRect(x: body.minX, y: list.frame.midY - 14, width: body.width, height: 28)
  }
}
