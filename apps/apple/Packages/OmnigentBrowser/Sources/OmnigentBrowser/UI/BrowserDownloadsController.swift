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
  private let action = NativeButton.plain(
    "Downloads", symbol: "arrow.down.circle", id: "browser.downloads")
  private let observation = NativeObservation()
  private let popover = NativePopover()
  var profileIdentifier: String? {
    didSet { if profileIdentifier != oldValue { observe() } }
  }

  init(presenter: BrowserPromptPresenter, profileIdentifier: String? = nil) {
    self.presenter = presenter
    self.profileIdentifier = profileIdentifier
    super.init(frame: .zero)
    addSubview(action)
    action.onPress = { [weak self] in self?.showDownloads() }
    observe()
    attachmentDidChange = { [weak self] mounted in
      if !mounted { self?.popover.close(animated: false) }
    }
  }

  private func observe() {
    let center = presenter.downloadCenter
    observation.bind { [profileIdentifier] in
      let items = profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items
      return items.contains { !$0.state.isFinal }
    } update: { [weak self] active in
      self?.action.update(
        title: "Downloads", symbol: active ? "arrow.down.circle.fill" : "arrow.down.circle")
    }
  }

  private func showDownloads() {
    if popover.isPresented {
      popover.close()
      return
    }
    let content = BrowserDownloadsView(
      center: presenter.downloadCenter, settings: presenter.downloadSettings,
      profileIdentifier: profileIdentifier)
    popover.present(content, size: CGSize(width: 380, height: 320), from: action)
  }
}

final class BrowserDownloadsView: NativeLayoutView {
  private let list = BrowserRowList(rowHeight: 78)
  private let preferences = DownloadSettingsControls(inForm: false)
  private let content = NativeStack(.vertical, spacing: 10)
  private let items = NativeObservation()
  private let selection = NativeObservation()

  init(
    center: BrowserDownloadCenter, settings: BrowserDownloadSettings,
    profileIdentifier: String? = nil
  ) {
    super.init(frame: CGRect(x: 0, y: 0, width: 380, height: 320))
    identify("browser.downloadsList")
    #if os(iOS)
      backgroundColor = .systemBackground
    #endif
    let empty = NativeLabel.browser("No Downloads", style: .headline)
    empty.align(.center)
    list.emptyView = NativeStack.centered([empty])
    let footer = NativeStack(.vertical, insets: ContentInsets(top: 0, leading: 10, bottom: 10, trailing: 10), views: [preferences])
    content.append(list, share: 1)
    content.append(footer)
    addSubview(content)
    items.observe { [weak self] in
      let downloads = profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items
      self?.list.show(downloads, make: { BrowserDownloadRow() }) { row, download in
        row.show(download)
      }
    }
    selection.observe { [weak self] in
      guard let self else { return }
      preferences.show(settings, in: NativeViewContext(view: self))
      requestLayout()
    }
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      content.place(in: rect)
    #else
      content.place(in: rect.inset(by: safeAreaInsets))
    #endif
  }
}

/// A download's progress changes independently of the rest of the list.
final class BrowserDownloadRow: NativeLayoutView {
  private let name = NativeLabel.browser()
  private let status = NativeLabel.browser(secondary: true, style: .caption1)
  private let issue = NativeLabel.browser(style: .caption1)
  private let action = NativeButton.plain("Cancel", symbol: "xmark.circle")
  private let row = NativeStack(
    .horizontal, spacing: 8, insets: ContentInsets(horizontal: 10, vertical: 4), alignment: .center)
  private let observation = NativeObservation()
  private var download: BrowserDownload?
  #if os(macOS)
    private let progress = NSProgressIndicator()
  #else
    private let progress = UIProgressView(progressViewStyle: .default)
    private let busy = NativeSpinner(size: .small, spinning: false)
  #endif

  init(download: BrowserDownload? = nil) {
    super.init(frame: .zero)
    issue.textColor = .systemRed
    issue.isHidden = true
    action.onPress = { [weak self] in self?.perform() }
    #if os(macOS)
      progress.style = .bar
      progress.maxValue = 1
    #endif
    let details = NativeStack(.vertical, spacing: 3)
    details.append(name)
    details.append(progress, fixed: 6)
    details.append(status)
    details.append(issue)
    row.append(details, share: 1)
    #if os(iOS)
      row.append(busy)
    #endif
    row.append(action, fixed: 44)
    addSubview(row)
    if let download { show(download) }
  }

  func show(_ download: BrowserDownload) {
    if self.download === download { return }
    self.download = download
    name.value = download.destination.lastPathComponent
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
      issue.value = error.localizedDescription
      issue.isHidden = false
      requestLayout()
    }
  }

  private func update(_ download: BrowserDownload) {
    let fraction = download.fractionCompleted
    let indeterminate = fraction == nil && !download.state.isFinal
    action.isHidden = download.state.isFinal
    status.value = Self.statusText(download)
    action.update(title: "Cancel", symbol: "xmark.circle")
    #if os(macOS)
      if download.state == .complete {
        action.isHidden = false
        action.update(title: "Show in Finder", symbol: "magnifyingglass")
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
      busy.isSpinning = indeterminate
    #endif
    requestLayout()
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
