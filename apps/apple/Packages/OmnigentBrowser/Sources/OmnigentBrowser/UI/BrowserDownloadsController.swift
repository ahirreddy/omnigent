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
  public init(center: BrowserDownloadCenter, settings: BrowserDownloadSettings, profileIdentifier: String? = nil) {
    list = BrowserDownloadsView(center: center, settings: settings, profileIdentifier: profileIdentifier)
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 380, height: 320)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  public override func loadView() { view = list }
}
final class BrowserDownloadsButton: NativeLayoutView {
  private let presenter: BrowserPromptPresenter, action = NativeButton.plain("Downloads", symbol: "arrow.down.circle", id: "browser.downloads"), observation = NativeObservation(), popover = NativePopover()
  var profileIdentifier: String? { didSet { if profileIdentifier != oldValue { observe() } } }
  init(presenter: BrowserPromptPresenter, profileIdentifier: String? = nil) {
    (self.presenter, self.profileIdentifier) = (presenter, profileIdentifier)
    super.init(frame: .zero)
    addSubview(action)
    action.onPress = { [weak self] in
      if let self { popover.toggle({ BrowserDownloadsView(center: self.presenter.downloadCenter, settings: self.presenter.downloadSettings, profileIdentifier: self.profileIdentifier) }, size: CGSize(width: 380, height: 320), from: action) }
    }
    observe()
    attachmentDidChange = { [weak self] in if !$0 { self?.popover.close(animated: false) } }
  }
  private func observe() {
    let center = presenter.downloadCenter
    observation.bind { [profileIdentifier] in (profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items).contains { !$0.state.isFinal } } update: { [weak self] in
      self?.action.update(title: "Downloads", symbol: $0 ? "arrow.down.circle.fill" : "arrow.down.circle")
    }
  }
}
final class BrowserDownloadsView: NativeLayoutView {
  private let list = BrowserRowList(rowHeight: 78), preferences = DownloadSettingsControls(inForm: false), content = NativeStack(.vertical, spacing: 10), items = NativeObservation(), selection = NativeObservation()
  init(center: BrowserDownloadCenter, settings: BrowserDownloadSettings, profileIdentifier: String? = nil) {
    super.init(frame: CGRect(x: 0, y: 0, width: 380, height: 320))
    identify("browser.downloadsList")
    applyTouchBackground(.system)
    list.setEmpty("No Downloads", lines: 1, style: .headline)
    addSubview(content.with(list, share: 1).with(NativeStack(.vertical, insets: ContentInsets(top: 0, leading: 10, bottom: 10, trailing: 10), views: [preferences])))
    items.observe { [weak self] in
      self?.list.show(profileIdentifier.map(center.items(profileIdentifier:)) ?? center.items, make: { BrowserDownloadRow() }, update: { $0.show($1) })
    }
    selection.observe { [weak self] in
      guard let self else { return }
      preferences.show(settings, in: NativeViewContext(view: self))
      requestLayout()
    }
  }
  override func arrange(in rect: CGRect) { content.place(in: safeContentRect(in: rect)) }
}
final class BrowserDownloadRow: NativeLayoutView {
  private let name = NativeLabel.browser(), status = NativeLabel.browser(secondary: true, style: .caption1), issue = NativeLabel.browser(style: .caption1), action = NativeButton.plain("Cancel", symbol: "xmark.circle"), busy = NativeSpinner(size: .small, spinning: false), progress = BrowserProgressBar(frame: .zero), row = NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 10, vertical: 4)), observation = NativeObservation()
  private var download: BrowserDownload?
  init(download: BrowserDownload? = nil) {
    super.init(frame: .zero)
    (issue.textColor, issue.isHidden) = (.systemRed, true)
    action.onPress = { [weak self] in self?.perform() }
    let details = NativeStack(.vertical, spacing: 3).with(name).with(progress, fixed: 6).with([status, issue])
    row.with(details, share: 1)
    if browserValue(mac: false, touch: true) { row.append(busy) }
    addSubview(row.with(action, fixed: 44))
    if let download { show(download) }
  }
  func show(_ download: BrowserDownload) {
    guard self.download !== download else { return }
    (self.download, name.value, issue.isHidden) = (download, download.destination.lastPathComponent, true)
    observation.observe { [weak self] in self?.update(download) }
  }
  private func perform() {
    guard let download, !(download.state == .complete && revealFileInFinder(download.destination)), !download.state.isFinal else { return }
    do { try download.cancel() } catch {
      (issue.value, issue.isHidden) = (error.localizedDescription, false)
      requestLayout()
    }
  }
  private func update(_ download: BrowserDownload) {
    let (fraction, canReveal) = (download.fractionCompleted, browserValue(mac: true, touch: false) && download.state == .complete)
    let indeterminate = fraction == nil && !download.state.isFinal
    (status.value, action.isHidden, busy.isSpinning) = (Self.statusText(download), download.state.isFinal && !canReveal, indeterminate)
    action.update(title: canReveal ? "Show in Finder" : "Cancel", symbol: canReveal ? "magnifyingglass" : "xmark.circle")
    progress.update(visible: browserValue(mac: indeterminate || fraction != nil, touch: fraction != nil), value: fraction ?? 0, indeterminate: indeterminate)
    requestLayout()
  }
  static func statusText(_ download: BrowserDownload) -> String {
    let fmt: (Int64) -> String = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
    let received = fmt(download.receivedBytes)
    return switch download.state {
    case .inProgress: download.totalBytes.map { "\(received) of \(fmt($0))" } ?? received
    case .paused: "Paused at \(received)"
    case .complete: "Done, \(received)"
    case .cancelled: "Cancelled"
    case .failed(let reason): "Failed: \(reason)"
    }
  }
}
