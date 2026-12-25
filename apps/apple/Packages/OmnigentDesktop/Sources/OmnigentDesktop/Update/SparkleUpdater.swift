// Sparkle updates for the Developer ID edition only; `canImport` keeps App Store targets inert.
#if canImport(Sparkle)
  public import AppKit
  public import Foundation
  import Sparkle

  /// A problem the updater reported.
  public enum SparkleUpdaterIssue: Error {
    case startFailed(any Error)
    case updateAborted(any Error)
  }

  /// Receives `SparkleUpdaterIssue`s. The app binds this to its logger.
  public typealias SparkleUpdaterIssueReporter = @MainActor (SparkleUpdaterIssue) -> Void

  protocol SparkleUpdaterDriver: AnyObject {
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var allowsAutomaticUpdates: Bool { get }
    var lastUpdateCheckDate: Date? { get }
    func start() throws
    func checkForUpdates()
  }

  extension SPUUpdater: SparkleUpdaterDriver {}

  /// Owns Sparkle's updater for the app's lifetime and backs Omnigent > Check for Updates....
  public final class SparkleUpdater {
    // Sparkle holds its delegate weakly, so this strong reference keeps it alive.
    let callbacks: Callbacks
    let updater: any SparkleUpdaterDriver
    /// Creates the updater for the main bundle. It does nothing until `start()`.
    public convenience init(reportIssue: @escaping SparkleUpdaterIssueReporter) {
      self.init(reportIssue: reportIssue) { callbacks in
        SPUUpdater(
          hostBundle: .main, applicationBundle: .main,
          userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: callbacks)
      }
    }
    init(
      reportIssue: @escaping SparkleUpdaterIssueReporter,
      makeUpdater: (Callbacks) -> any SparkleUpdaterDriver
    ) {
      callbacks = Callbacks(reportIssue: reportIssue)
      updater = makeUpdater(callbacks)
    }
    /// Starts scheduled background checks, honoring the user's Sparkle preferences.
    public func start() throws(SparkleUpdaterIssue) {
      do { try updater.start() } catch {
        let issue = SparkleUpdaterIssue.startFailed(error)
        callbacks.reportIssue(issue)
        throw issue
      }
    }
    /// Whether a user-initiated check can run now; use it to enable the menu item.
    public var canCheckForUpdates: Bool { updater.canCheckForUpdates }
    /// A user-initiated check with Sparkle's standard UI.
    public func checkForUpdates() { updater.checkForUpdates() }
    /// Scheduled background checks (Sparkle keeps the choice in the app's defaults).
    public var automaticallyChecksForUpdates: Bool {
      get { updater.automaticallyChecksForUpdates }
      set { updater.automaticallyChecksForUpdates = newValue }
    }
    /// Found updates download in the background and install when the app quits.
    public var automaticallyDownloadsUpdates: Bool {
      get { updater.automaticallyDownloadsUpdates }
      set { updater.automaticallyDownloadsUpdates = newValue }
    }
    /// The feed and signing allow silent installs (``automaticallyDownloadsUpdates``).
    public var allowsAutomaticUpdates: Bool { updater.allowsAutomaticUpdates }
    /// When the last check ran, if one has.
    public var lastUpdateCheckDate: Date? { updater.lastUpdateCheckDate }
    final class Callbacks: NSObject, SPUUpdaterDelegate {
      let reportIssue: SparkleUpdaterIssueReporter
      init(reportIssue: @escaping SparkleUpdaterIssueReporter) { self.reportIssue = reportIssue }
      func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let err = error as NSError
        if err.domain == SUSparkleErrorDomain, err.code == Int(SUError.noUpdateError.rawValue) {
          return
        }
        reportIssue(.updateAborted(error))
      }
    }
  }

  /// Developer ID update preferences, stored directly by Sparkle.
  public final class UpdateSettingsSection: NSView {
    private struct Row {
      let title: NSTextField
      let detail: NSTextField
      let control: NSControl
    }
    private let updater: SparkleUpdater
    private let checks = NSSwitch()
    private let downloads = NSSwitch()
    private let check = NSButton(title: "Check Now", target: nil, action: nil)
    private let heading = NSTextField(labelWithString: "Updates")
    private var rows: [Row] = []
    private var card = CGRect.zero
    private var separators: [CGRect] = []
    /// The enclosing settings page can disable its controls while a request is pending.
    public var isEnabled = true { didSet { refresh() } }
    /// Shows any start failure beneath the controls along with the last update time.
    public init(updater: SparkleUpdater, issue: String?) {
      self.updater = updater
      super.init(frame: .zero)
      heading.font = .preferredFont(forTextStyle: .headline)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      addSubview(heading)
      addRow(
        "Check for updates automatically",
        detail: "Omnigent asks before installing an update it finds.",
        control: checks, id: "settings.updates.automatic-checks")
      addRow(
        "Install downloaded updates on next quit",
        detail: "Updates download in the background and install when you quit Omnigent.",
        control: downloads, id: "settings.updates.auto-install")
      addRow(
        "Last checked",
        detail: updater.lastUpdateCheckDate?.formatted(.relative(presentation: .named)) ?? "Never",
        control: check, id: "settings.updates.check-now")
      if let issue {
        let warn = NSImageView()
        warn.image = NSImage(
          systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Warning")
        warn.contentTintColor = .secondaryLabelColor
        addRow(issue, detail: "", control: warn, id: "settings.updater-issue")
        rows.last?.title.textColor = .secondaryLabelColor
      }
      checks.state = updater.automaticallyChecksForUpdates ? .on : .off
      downloads.state = updater.automaticallyDownloadsUpdates ? .on : .off
      refresh()
    }
    /// Returns nil because the controls require a live updater.
    public required init?(coder: NSCoder) { nil }
    public override var isFlipped: Bool { true }
    private func addRow(_ title: String, detail: String, control: NSControl, id: String) {
      let (label, desc) = (
        NSTextField(wrappingLabelWithString: title), NSTextField(wrappingLabelWithString: detail)
      )
      (desc.font, desc.textColor) = (.preferredFont(forTextStyle: .callout), .secondaryLabelColor)
      for view in [label, desc, control] as [NSView] { addSubview(view) }
      rows.append(Row(title: label, detail: desc, control: control))
      control.setAccessibilityIdentifier(id)
      guard !(control is NSImageView) else { return }
      control.setAccessibilityLabel(control === check ? check.title : title)
      control.setAccessibilityHelp(detail)
      (control.target, control.action) = (self, #selector(changed(_:)))
    }
    private func refresh() {
      checks.isEnabled = isEnabled
      downloads.isEnabled = isEnabled && checks.state == .on && updater.allowsAutomaticUpdates
      check.isEnabled = isEnabled && updater.canCheckForUpdates
    }
    @objc private func changed(_ sender: NSControl) {
      guard sender.isEnabled else { return }
      if sender === checks {
        sync(checks, \.automaticallyChecksForUpdates)
      } else if sender === downloads {
        sync(downloads, \.automaticallyDownloadsUpdates)
      } else if sender === check {
        updater.checkForUpdates()
      }
      refresh()
    }
    private func sync(
      _ control: NSSwitch, _ keyPath: ReferenceWritableKeyPath<SparkleUpdater, Bool>
    ) {
      let val = control.state == .on
      if updater[keyPath: keyPath] != val { updater[keyPath: keyPath] = val }
    }
    /// Measures the descriptions at their available column width.
    public func height(at width: CGFloat) -> CGFloat { arrange(width: width, place: false) }
    private func arrange(width: CGFloat, place: Bool) -> CGFloat {
      let (rtl, headH) = (
        userInterfaceLayoutDirection == .rightToLeft, ceil(heading.intrinsicContentSize.height)
      )
      let top = headH + 10
      var offset = top + 10
      if place {
        heading.frame = CGRect(x: 10, y: 0, width: max(0, width - 20), height: headH)
        separators.removeAll(keepingCapacity: true)
      }
      for (idx, row) in rows.enumerated() {
        let ctrl = row.control.fittingSize
        let avail = max(1, width - ctrl.width - 32)
        let bounds = CGRect(x: 0, y: 0, width: avail, height: .greatestFiniteMagnitude)
        let measure: (NSTextField) -> CGFloat = {
          ceil($0.cell?.cellSize(forBounds: bounds).height ?? 0)
        }
        let titleH = measure(row.title)
        let detailH = row.detail.stringValue.isEmpty ? 0 : measure(row.detail)
        let height = max(titleH + detailH, ctrl.height)
        if place {
          if idx > 0 {
            separators.append(CGRect(x: 10, y: offset - 10, width: max(0, width - 20), height: 1))
          }
          let leading = rtl ? width - avail - 10 : 10
          row.title.frame = CGRect(x: leading, y: offset, width: avail, height: titleH)
          row.detail.frame = CGRect(x: leading, y: offset + titleH, width: avail, height: detailH)
          row.control.frame = CGRect(
            x: rtl ? 10 : width - ctrl.width - 10, y: offset + (height - ctrl.height) / 2,
            width: ctrl.width, height: ctrl.height)
        }
        offset += height + 20
      }
      if place { card = CGRect(x: 0, y: top, width: width, height: offset - top - 10) }
      return offset - 10
    }
    public override func layout() {
      super.layout()
      _ = arrange(width: bounds.width, place: true)
      needsDisplay = true
    }
    public override func draw(_ dirtyRect: NSRect) {
      NSColor.labelColor.withAlphaComponent(0.035).setFill()
      NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
      NSColor.separatorColor.withAlphaComponent(0.12).setFill()
      for sep in separators { sep.fill() }
    }
  }
#endif
