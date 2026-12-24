// Sparkle-backed updates for the Developer ID edition (`OmnigentMac`) only. The Mac App Store
// edition must never link Sparkle: the store updates it, and App Review rejects self-updaters.
//
// The `canImport` guard keeps this file inert in any target that does not depend on Sparkle, so
// the shared `OmnigentDesktop` target and the App Store edition build without it. See
// apps/apple/RELEASE.md ("Auto-update") for the package wiring and the Info.plist keys
// (`SUFeedURL`, `SUPublicEDKey`) this reads.
#if canImport(Sparkle)
  public import AppKit
  public import Foundation
  import Sparkle

  /// A problem the updater reported. Sparkle's standard UI has already shown it to the user when
  /// it came from a user-visible check; the app should still log it.
  public enum SparkleUpdaterIssue: Error {
    /// The updater could not start, usually a missing or invalid `SUFeedURL` or `SUPublicEDKey`.
    case startFailed(any Error)
    /// An update cycle stopped with an error (download, signature, extraction or install).
    case updateAborted(any Error)
  }

  /// Receives `SparkleUpdaterIssue`s. The app binds this to its logger.
  public typealias SparkleUpdaterIssueReporter = @MainActor (SparkleUpdaterIssue) -> Void

  /// What `SparkleUpdater` uses of Sparkle's `SPUUpdater`, so a test can stand in for it.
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
  ///
  /// ```swift
  /// let updater = SparkleUpdater(reportIssue: log)
  /// try updater.start()   // in applicationDidFinishLaunching
  /// DesktopCommandActions(..., checkForUpdates: updater.checkForUpdates)
  /// ```
  public final class SparkleUpdater {
    // Sparkle holds its delegate weakly, so this strong reference keeps it alive.
    let callbacks: Callbacks
    let updater: any SparkleUpdaterDriver

    /// Creates the updater for the main bundle. It does nothing until `start()`.
    /// - Parameter reportIssue: Receives start failures and aborted update cycles.
    public convenience init(reportIssue: @escaping SparkleUpdaterIssueReporter) {
      self.init(reportIssue: reportIssue) { callbacks in
        SPUUpdater(
          hostBundle: .main, applicationBundle: .main,
          userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil),
          delegate: callbacks)
      }
    }

    /// Creates the updater over the driver `makeUpdater` builds around these callbacks.
    /// - Parameters:
    ///   - reportIssue: Receives start failures and aborted update cycles.
    ///   - makeUpdater: Builds the driver, given the delegate it should report aborts to.
    init(
      reportIssue: @escaping SparkleUpdaterIssueReporter,
      makeUpdater: (Callbacks) -> any SparkleUpdaterDriver
    ) {
      callbacks = Callbacks(reportIssue: reportIssue)
      updater = makeUpdater(callbacks)
    }

    /// Starts scheduled background checks, honoring the user's Sparkle preferences.
    /// - Throws: `SparkleUpdaterIssue.startFailed` when the bundle's Sparkle configuration is
    ///   invalid. It is also passed to the issue reporter.
    public func start() throws(SparkleUpdaterIssue) {
      do {
        try updater.start()
      } catch {
        let issue = SparkleUpdaterIssue.startFailed(error)
        callbacks.reportIssue(issue)
        throw issue
      }
    }

    /// Whether a user-initiated check can run now; use it to enable the menu item.
    public var canCheckForUpdates: Bool {
      updater.canCheckForUpdates
    }

    /// A user-initiated check with Sparkle's standard UI. Bind to
    /// `DesktopCommandActions.checkForUpdates`.
    public func checkForUpdates() {
      updater.checkForUpdates()
    }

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
    public var allowsAutomaticUpdates: Bool {
      updater.allowsAutomaticUpdates
    }

    /// When the last check ran, if one has.
    public var lastUpdateCheckDate: Date? {
      updater.lastUpdateCheckDate
    }

    /// The `SPUUpdaterDelegate`; not public, so `Sparkle` stays an internal import.
    final class Callbacks: NSObject, SPUUpdaterDelegate {
      let reportIssue: SparkleUpdaterIssueReporter

      init(reportIssue: @escaping SparkleUpdaterIssueReporter) {
        self.reportIssue = reportIssue
      }

      /// Forwards every abort except "no update available", which is the normal up-to-date
      /// outcome of a check and not an error.
      func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let nsError = error as NSError
        if nsError.domain == SUSparkleErrorDomain,
          nsError.code == Int(SUError.noUpdateError.rawValue)
        {
          return
        }
        reportIssue(.updateAborted(error))
      }
    }
  }

  /// Developer ID update preferences, stored directly by Sparkle.
  public final class UpdateSettingsSection: NSView {
    private let updater: SparkleUpdater
    private let checks = NSSwitch()
    private let downloads = NSSwitch()
    private let check = NSButton(title: "Check Now", target: nil, action: nil)
    private let heading = NSTextField(labelWithString: "Updates")
    private struct Row {
      let title: NSTextField
      let detail: NSTextField
      let control: NSControl
    }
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
        let warning = NSImageView()
        warning.image = NSImage(
          systemSymbolName: "exclamationmark.triangle",
          accessibilityDescription: "Warning")
        warning.contentTintColor = .secondaryLabelColor
        addRow(issue, detail: "", control: warning, id: "settings.updater-issue")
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
      let label = NSTextField(wrappingLabelWithString: title)
      let description = NSTextField(wrappingLabelWithString: detail)
      description.font = .preferredFont(forTextStyle: .callout)
      description.textColor = .secondaryLabelColor
      addSubview(label)
      addSubview(description)
      addSubview(control)
      rows.append(Row(title: label, detail: description, control: control))
      control.setAccessibilityIdentifier(id)
      guard !(control is NSImageView) else { return }
      control.setAccessibilityLabel(control === check ? check.title : title)
      control.setAccessibilityHelp(detail)
      control.target = self
      control.action = #selector(changed(_:))
    }

    private func refresh() {
      checks.isEnabled = isEnabled
      downloads.isEnabled = isEnabled && checks.state == .on && updater.allowsAutomaticUpdates
      check.isEnabled = isEnabled && updater.canCheckForUpdates
    }

    @objc private func changed(_ sender: NSControl) {
      guard sender.isEnabled else { return }
      if sender === checks {
        let value = checks.state == .on
        if updater.automaticallyChecksForUpdates != value {
          updater.automaticallyChecksForUpdates = value
        }
      } else if sender === downloads {
        let value = downloads.state == .on
        if updater.automaticallyDownloadsUpdates != value {
          updater.automaticallyDownloadsUpdates = value
        }
      } else if sender === check {
        updater.checkForUpdates()
      }
      refresh()
    }

    /// Measures the descriptions at their available column width.
    public func height(at width: CGFloat) -> CGFloat { arrange(width: width, place: false) }

    private func arrange(width: CGFloat, place: Bool) -> CGFloat {
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let headingHeight = ceil(heading.intrinsicContentSize.height)
      let top = headingHeight + 10
      var offset = top + 10
      if place {
        heading.frame = CGRect(x: 10, y: 0, width: max(0, width - 20), height: headingHeight)
        separators.removeAll(keepingCapacity: true)
      }
      for (index, row) in rows.enumerated() {
        let control = row.control.fittingSize
        let available = max(1, width - control.width - 32)
        let bounds = CGRect(x: 0, y: 0, width: available, height: .greatestFiniteMagnitude)
        let title = ceil(row.title.cell?.cellSize(forBounds: bounds).height ?? 0)
        let detail =
          row.detail.stringValue.isEmpty
          ? 0 : ceil(row.detail.cell?.cellSize(forBounds: bounds).height ?? 0)
        let height = max(title + detail, control.height)
        if place {
          if index > 0 {
            separators.append(CGRect(x: 10, y: offset - 10, width: max(0, width - 20), height: 1))
          }
          let leading = rtl ? width - available - 10 : 10
          row.title.frame = CGRect(x: leading, y: offset, width: available, height: title)
          row.detail.frame = CGRect(x: leading, y: offset + title, width: available, height: detail)
          row.control.frame = CGRect(
            x: rtl ? 10 : width - control.width - 10,
            y: offset + (height - control.height) / 2, width: control.width, height: control.height)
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
      for separator in separators { separator.fill() }
    }
  }
#endif
