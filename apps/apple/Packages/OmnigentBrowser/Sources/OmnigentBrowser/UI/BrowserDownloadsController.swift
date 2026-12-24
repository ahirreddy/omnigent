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

/// A download's progress changes independently of the rest of the list.
final class BrowserDownloadRow: NativeLayoutView {
  private let name = BrowserLabel.browserLabel("")
  private let status = BrowserLabel.browserLabel("", secondary: true)
  private let issue = BrowserLabel.browserLabel("")
  private let action = BrowserButton("Cancel", icon: "xmark.circle", style: .plain)
  private let observation = NativeObservation()
  private var download: BrowserDownload?
  #if os(macOS)
    private let progress = NSProgressIndicator()
  #else
    private let progress = UIProgressView(progressViewStyle: .default)
    private let busy = UIActivityIndicatorView(style: .medium)
  #endif

  init(download: BrowserDownload? = nil) {
    super.init(frame: .zero)
    status.font = .preferredFont(forTextStyle: .caption1)
    issue.font = .preferredFont(forTextStyle: .caption1)
    issue.textColor = .systemRed
    issue.isHidden = true
    action.pressed = { [weak self] in self?.perform() }
    #if os(macOS)
      progress.style = .bar
      progress.maxValue = 1
    #else
      addSubview(busy)
    #endif
    for child in [name, status, progress, action, issue] as [BrowserPlatformView] {
      addSubview(child)
    }
    if let download { show(download) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ download: BrowserDownload) {
    if self.download === download { return }
    self.download = download
    name.browserText = download.destination.lastPathComponent
    issue.isHidden = true
    observation.observe { [weak self] in self?.update(download) }
  }

  private func perform() {
    guard let download else { return }
    #if os(macOS)
      if download.state == .complete {
        NSWorkspace.shared.activateFileViewerSelecting([download.destination])
        return
      }
    #endif
    guard !download.state.isFinal else { return }
    do {
      try download.cancel()
    } catch {
      issue.browserText = error.localizedDescription
      issue.isHidden = false
      requestLayout()
    }
  }

  private func update(_ download: BrowserDownload) {
    let fraction = download.fractionCompleted
    let indeterminate = fraction == nil && !download.state.isFinal
    action.isHidden = download.state.isFinal
    status.browserText = Self.statusText(download)
    action.setLabel("Cancel", icon: "xmark.circle")
    #if os(macOS)
      if download.state == .complete {
        action.isHidden = false
        action.setLabel("Show in Finder", icon: "magnifyingglass")
      }
      progress.isHidden = !indeterminate && fraction == nil
      progress.isIndeterminate = indeterminate
      if indeterminate {
        progress.startAnimation(nil)
      } else {
        progress.stopAnimation(nil)
        progress.doubleValue = fraction ?? 0
      }
    #else
      progress.isHidden = fraction == nil
      progress.progress = Float(fraction ?? 0)
      if indeterminate { busy.startAnimating() } else { busy.stopAnimating() }
    #endif
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let left: CGFloat = isLayoutRightToLeft ? 50 : 10
    let width = max(0, rect.width - 60)
    action.frame = CGRect(
      x: isLayoutRightToLeft ? 4 : rect.maxX - 48, y: rect.midY - 22, width: 44, height: 44)
    name.frame = CGRect(x: left, y: 4, width: width, height: 22)
    progress.frame = CGRect(x: left, y: 28, width: width, height: 6)
    status.frame = CGRect(x: left, y: 36, width: width, height: 18)
    issue.frame = CGRect(x: left, y: 55, width: width, height: 18)
    #if os(iOS)
      busy.frame = CGRect(x: left + width - 26, y: 31, width: 22, height: 22)
    #endif
  }

  /// The line under the download's progress.
  static func statusText(_ download: BrowserDownload) -> String {
    let received = ByteCountFormatter.string(
      fromByteCount: download.receivedBytes, countStyle: .file)
    switch download.state {
    case .inProgress:
      let total = download.totalBytes.map {
        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
      }
      return total.map { "\(received) of \($0)" } ?? received
    case .paused: return "Paused at \(received)"
    case .complete: return "Done, \(received)"
    case .cancelled: return "Cancelled"
    case .failed(let reason): return "Failed: \(reason)"
    }
  }
}
