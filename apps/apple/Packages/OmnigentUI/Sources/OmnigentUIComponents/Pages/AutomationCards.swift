import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AutomationCardRegion {
  let rows: [AutomationRow]
  let actions: (AutomationRow) -> AutomationRowView.Actions

  private func rowsHeight(_ height: CGFloat) -> CGFloat {
    CGFloat(rows.count) * height + CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small
  }
}

#if os(macOS)

  typealias AutomationPlatformView = NSView

  extension AutomationCardRegion: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = AutomationCards
    func makeControl(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }

    func measure(_ proposal: ControlSizeLimit, control nsView: AutomationCards, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width else { return nil }
      return CGSize(width: width, height: rowsHeight(MacAutomationCard.height))
    }

    func refresh(_ view: AutomationCards, context: Context) {
      view.show(self, environment: context.environment)
    }
  }
#else

  typealias AutomationPlatformView = UIView

  extension AutomationCardRegion: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = AutomationCards
    func makeControl(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: AutomationCards, context: Context
    ) -> CGSize? {
      guard let width = proposal.width else { return nil }
      let height = AutomationTouchCard.height(for: uiView.traitCollection)
      return CGSize(width: width, height: rowsHeight(height))
    }

    func refresh(_ view: AutomationCards, context: Context) {
      view.show(self, environment: context.environment)
    }
  }
#endif

/// Reuses card hosts at fixed document positions within the page's single scroll view.
final class AutomationCards: AutomationPlatformView {
  private var region: AutomationCardRegion?
  private var environment = NativeViewContext()
  private var hosts: [String: AutomationCardHost] = [:]
  private var drawnRange: Range<Int>?
  private var drawnSize: CGSize = .zero

  func show(_ next: AutomationCardRegion, environment: NativeViewContext) {
    region = next
    self.environment = environment
    arrange(refresh: true)
  }

  #if os(macOS)
    private weak var clip: NSClipView?
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeViewport()
    }

    override func layout() {
      super.layout()
      observeViewport()
      arrange()
    }

    private func observeViewport() {
      let next = unsafe window == nil ? nil : enclosingScrollView?.contentView
      guard next !== clip else { return }
      let center = NotificationCenter.default
      if let clip {
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
      }
      clip = next
      if let next {
        next.postsBoundsChangedNotifications = true
        center.addObserver(
          self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
          object: next)
      }
    }

    @objc private func scrolled() { arrange() }

    private var viewport: CGRect? { clip.map { convert($0.bounds, from: $0) } }
  #else
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let contours = CAShapeLayer()
    private weak var scroll: UIScrollView?
    private var position: NSKeyValueObservation?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      observeViewport()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      observeViewport()
      arrange()
    }

    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = window == nil ? nil : ancestor as? UIScrollView
      guard next !== scroll else { return }
      scroll = next
      position = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.arrange() }
      }
    }

    private func drawMaterial(for range: Range<Int>, pitch: CGFloat, gap: CGFloat) {
      if material.superview == nil {
        material.isUserInteractionEnabled = false
        material.accessibilityElementsHidden = true
        material.layer.mask = contours
        insertSubview(material, at: 0)
      }
      let height = max(0, CGFloat(range.count) * pitch - gap)
      material.frame = CGRect(
        x: 0, y: CGFloat(range.lowerBound) * pitch, width: bounds.width, height: height)
      let path = UIBezierPath()
      for index in 0..<range.count {
        let rect = CGRect(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
        path.append(UIBezierPath(roundedRect: rect, cornerRadius: AutomationStyle.cardRadius))
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      contours.frame = material.bounds
      contours.path = path.cgPath
      CATransaction.commit()
    }

    private var viewport: CGRect? { scroll.map { convert($0.bounds, from: $0) } }
  #endif

  private func arrange(refresh: Bool = false) {
    guard let region, !region.rows.isEmpty, let viewport,
      bounds.width > 0, bounds.height > 0
    else { return }
    let gap = Theme.Spacing.small
    let pitch = (bounds.height + gap) / CGFloat(region.rows.count)
    let visible = viewport.intersection(bounds)
    let range: Range<Int>
    if environment.accessibilityVoiceOverEnabled || environment.accessibilitySwitchControlEnabled {
      // Assistive clients must be able to discover cards beyond the current viewport.
      range = region.rows.indices
    } else if visible.isEmpty {
      range = 0..<0
    } else {
      let start = max(0, Int((visible.minY / pitch).rounded(.down)) - 1)
      let end = min(region.rows.count, Int((visible.maxY / pitch).rounded(.up)) + 1)
      range = start..<end
    }
    guard refresh || range != drawnRange || drawnSize != bounds.size else { return }
    #if os(iOS)
      drawMaterial(for: range, pitch: pitch, gap: gap)
    #endif
    drawnSize = bounds.size
    drawnRange = range
    let wanted = Set(region.rows[range].map(\.id))
    var spare: [AutomationCardHost] = []
    var indices = Array(range)
    for (id, host) in hosts where !wanted.contains(id) {
      if host.hasFocus, let index = region.rows.firstIndex(where: { $0.id == id }) {
        indices.append(index)
      } else {
        hosts[id] = nil
        spare.append(host)
      }
    }
    for index in indices {
      let row = region.rows[index]
      let existing = hosts[row.id]
      let host = existing ?? spare.popLast() ?? makeHost()
      if existing == nil || refresh {
        let card = AutomationRowView(row: row, actions: region.actions(row))
        card.update(host.view, in: environment)
      }
      let frame = CGRect(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
      if host.view.frame != frame { host.view.frame = frame }
      hosts[row.id] = host
    }
    for host in spare { host.view.removeFromSuperview() }
  }

  private func makeHost() -> AutomationCardHost {
    let host = AutomationCardHost()
    addSubview(host.view)
    return host
  }
}

@MainActor
private final class AutomationCardHost {
  let view = AutomationRowView.Card(frame: .zero)

  var hasFocus: Bool {
    #if os(macOS)
      guard let responder = unsafe view.window?.firstResponder as? NSView else { return false }
      return responder === view || responder.isDescendant(of: view)
    #else
      return view.containsResponder
    #endif
  }
}

#if os(iOS)
  extension UIView {
    fileprivate var containsResponder: Bool {
      isFocused || isFirstResponder || subviews.contains { $0.containsResponder }
    }
  }
#endif

// MARK: - AutomationCardCommand

/// The same menu drives the card’s action button and context menu on both platforms.
struct AutomationCardCommand: Identifiable {
  let id: String
  let title: String
  let symbol: String
  let reason: String?
  let perform: (@MainActor () -> Void)?

  var destructive: Bool { id == "delete" }
}

extension AutomationRowView.Actions {
  func commands(for row: AutomationRow) -> [AutomationCardCommand] {
    var commands: [AutomationCardCommand] = []

    func append(
      _ id: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
      ownerOnly: String, disabledReason: String? = nil
    ) {
      let reason = row.isReadOnly ? ownerOnly : disabledReason
      guard reason != nil || action != nil else { return }
      commands.append(
        AutomationCardCommand(
          id: id, title: title, symbol: symbol, reason: reason,
          perform: reason == nil ? action : nil))
    }

    if !row.isTrigger {
      append("run", "Run now", "play", runNow, ownerOnly: OwnerOnlyReason.runNow)
    }
    append("edit", "Edit", "pencil", edit, ownerOnly: OwnerOnlyReason.edit)
    append(
      "share", "Share", "square.and.arrow.up", share,
      ownerOnly: OwnerOnlyReason.share, disabledReason: row.shareDisabledReason)
    if offersClone {
      append("clone", "Clone", "plus.square.on.square", clone, ownerOnly: OwnerOnlyReason.clone)
    }
    if row.isPaused {
      append("resume", "Resume", "play.circle", togglePaused, ownerOnly: OwnerOnlyReason.resume)
    } else {
      append("pause", "Pause", "pause", togglePaused, ownerOnly: OwnerOnlyReason.pause)
    }
    if let openLastRun, !row.isReadOnly {
      commands.append(
        AutomationCardCommand(
          id: "last", title: "Open last run",
          symbol: "arrow.up.forward.app", reason: nil, perform: openLastRun))
    }
    append("delete", "Delete", "trash", delete, ownerOnly: OwnerOnlyReason.delete)
    return commands
  }
}

// MARK: - AutomationRowView

/// Why each action on an automation shared with the caller is disabled (the web's
/// `OWNER_ONLY_REASONS`).
enum OwnerOnlyReason {
  static let runNow = "Only the automation\u{2019}s owner can run it."
  static let edit = "Only the automation\u{2019}s owner can edit it."
  static let share = "Only the automation\u{2019}s owner can share it."
  static let clone = "Only the automation\u{2019}s owner can clone it."
  static let pause = "Only the automation\u{2019}s owner can pause it."
  static let resume = "Only the automation\u{2019}s owner can resume it."
  static let delete = "Only the automation\u{2019}s owner can delete it."
}

/// One automation card: name, failure warning, Paused pill, schedule and next run (or that a
/// trigger runs when items match), and its menu. A shared one's actions show disabled.
struct AutomationRowView {
  struct Actions {
    var edit: (@MainActor () -> Void)?
    var togglePaused: (@MainActor () -> Void)?
    var runNow: (@MainActor () -> Void)?
    var delete: (@MainActor () -> Void)?
    var share: (@MainActor () -> Void)?
    var clone: (@MainActor () -> Void)?
    /// The server clones automations: Clone shows, disabled on one shared with the caller.
    var offersClone = false
    var openLastRun: (@MainActor () -> Void)?
    /// Opens the automation's page; without it a double click edits.
    var open: (@MainActor () -> Void)?
  }

  let row: AutomationRow
  let actions: Actions

  #if os(macOS)
    typealias Card = MacAutomationCard
  #else
    typealias Card = AutomationTouchCard
  #endif

  func makeView(in context: NativeViewContext = .init()) -> Card {
    let view = Card(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: Card, in context: NativeViewContext) {
    #if os(macOS)
      view.show(row: row, actions: actions, rightToLeft: context.isRightToLeft)
    #else
      view.show(row: row, actions: actions, layoutDirection: context.layoutDirection)
    #endif
  }
}

// MARK: - AutomationStyle

enum AutomationStyle {
  static let cardRadius: CGFloat = 10

  static func gutter(_ layout: LayoutWidth) -> CGFloat {
    layout == .compact ? Theme.Spacing.large : Theme.Spacing.extraLarge
  }

  static func brandColor(_ source: String) -> NativeColor {
    switch source {
    case "jira": .systemBlue
    case "slack": .systemPurple
    case "linear": .systemIndigo
    case "pagerduty": .systemGreen
    default: .primaryText
    }
  }

  static func card(in context: NativeViewContext, highlighted: Bool = false) -> ThemeBackdrop {
    ThemeBackdrop(
      .card(tint: highlighted ? .hover : nil, stroke: .border),
      in: context, radius: cardRadius)
  }
}

struct AutomationErrorBanner {
  let message: String
  var detail: String?
  var actionTitle: String?
  var action: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    line.backdrop = AutomationStyle.card(in: context)
    line.append(contentIcon("exclamationmark.triangle.fill", color: .systemRed))
    let text = NativeStack(
      spacing: Theme.Spacing.tiny, views: [contentLabel(message, font: context.font(.body))])
    if let detail {
      text.append(
        contentLabel(detail, font: context.font(.caption1), color: .secondaryText, lines: 2))
    }
    line.append(text, share: 1)
    if let actionTitle, let action {
      line.append(ContentAction(actionTitle, in: context, action: action))
    }
    return line
  }
}

struct AutomationLoadingRow {
  let title: String
  var verticalPadding: CGFloat = 48

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: verticalPadding))
    row.appendSpace()
    row.append(inspectorSpinner())
    row.append(contentLabel(title, font: context.font(.body), color: .secondaryText))
    row.appendSpace()
    row.describeContent(title)
    return row
  }
}

// MARK: - AutomationPaletteActions

/// QuickPick actions from a listed or open automation. The action ID includes its pause state
/// so an old “Pause” command cannot resume a task that changed while the palette was open.
struct AutomationPaletteActions {
  let id: String
  let name: String
  let paused: Bool
  let trigger: Bool
  let editable: Bool
  let shareable: Bool
  let shareReason: String?
  let edit: (@MainActor () -> Void)?
  let runNow: (@MainActor () -> Void)?
  let togglePaused: (@MainActor () -> Void)?
  let share: (@MainActor () -> Void)?
  var clone: (@MainActor () -> Void)?
  var delete: (@MainActor () -> Void)?

  var commands: [PagePaletteAction] {
    let quoted = "“\(name)”"
    return [
      command("run", "Run \(quoted) now", "play.fill", trigger ? nil : runNow),
      command("edit", "Edit \(quoted)…", "pencil", edit),
      command(
        "share", "Share \(quoted)…", "square.and.arrow.up", share, reason: shareReason,
        enabled: shareable && shareReason == nil),
      command("clone", "Clone \(quoted)", "plus.square.on.square", clone),
      command(
        paused ? "resume" : "pause", paused ? "Resume \(quoted)" : "Pause \(quoted)",
        paused ? "play.circle" : "pause.circle", togglePaused),
      command("delete", "Delete \(quoted)…", "trash", delete),
    ].compactMap { $0 }
  }

  private func command(
    _ verb: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
    reason: String? = nil, enabled: Bool = true
  ) -> PagePaletteAction? {
    guard let action else { return nil }
    return PagePaletteAction(
      "\(verb)-\(id)", title, symbol: symbol, detail: reason ?? "Automation",
      enabled: editable && enabled, run: action)
  }
}
