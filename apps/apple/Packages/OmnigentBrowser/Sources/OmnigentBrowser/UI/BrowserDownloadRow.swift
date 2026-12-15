import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
