import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AutomationCardRegion: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = AutomationCards
  let rows: [AutomationRow]
  let actions: (AutomationRow) -> AutomationCardActions

  func makeControl(context: Context) -> AutomationCards { AutomationCards(frame: .zero) }
  func refresh(_ view: AutomationCards, context: Context) {
    view.show(self, environment: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: AutomationCards, context: Context)
    -> CGSize?
  {
    proposal.width.map {
      CGSize(
        width: $0,
        height: CGFloat(rows.count) * AutomationCardView.height
          + CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small)
    }
  }
}

final class AutomationCards: NativeLayoutView {
  private var region: AutomationCardRegion?
  private var environment = NativeViewContext()
  private var hosts: [String: AutomationCardView] = [:]
  private var drawnRange: Range<Int>?
  private var drawnSize: CGSize = .zero

  func show(_ next: AutomationCardRegion, environment: NativeViewContext) {
    (region, self.environment) = (next, environment)
    arrangeCards(refresh: true)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] _ in self?.observeViewport() }
  }

  override func arrange(in rect: CGRect) {
    observeViewport()
    arrangeCards()
  }

  #if os(macOS)
    private weak var clip: NSClipView?
    private func observeViewport() {
      let next = isAttachedToWindow ? enclosingScrollView?.contentView : nil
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
    @objc private func scrolled() { arrangeCards() }
    private var viewport: CGRect? { clip.map { convert($0.bounds, from: $0) } }
  #else
    private weak var scroll: UIScrollView?
    private var position: NSKeyValueObservation?
    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = isAttachedToWindow ? ancestor as? UIScrollView : nil
      guard next !== scroll else { return }
      scroll = next
      position = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.arrangeCards() }
      }
    }
    private var viewport: CGRect? { scroll.map { convert($0.bounds, from: $0) } }
  #endif

  private func arrangeCards(refresh: Bool = false) {
    guard let region, !region.rows.isEmpty, let viewport, bounds.width > 0, bounds.height > 0
    else { return }
    let gap = Theme.Spacing.small
    let pitch = (bounds.height + gap) / CGFloat(region.rows.count)
    let visible = viewport.intersection(bounds)
    let range: Range<Int>
    if environment.accessibilityVoiceOverEnabled || environment.accessibilitySwitchControlEnabled {
      range = region.rows.indices
    } else if visible.isEmpty {
      range = 0..<0
    } else {
      let start = max(0, Int((visible.minY / pitch).rounded(.down)) - 1)
      range = start..<min(region.rows.count, Int((visible.maxY / pitch).rounded(.up)) + 1)
    }
    guard refresh || range != drawnRange || drawnSize != bounds.size else { return }
    (drawnSize, drawnRange) = (bounds.size, range)
    let wanted = Set(region.rows[range].map(\.id))
    var spare: [AutomationCardView] = []
    var indices = Array(range)
    for (id, card) in hosts where !wanted.contains(id) {
      if card.containsFocusedResponder, let index = region.rows.firstIndex(where: { $0.id == id }) {
        indices.append(index)
      } else {
        hosts[id] = nil
        spare.append(card)
      }
    }
    for index in indices {
      let row = region.rows[index]
      let existing = hosts[row.id]
      let card = existing ?? spare.popLast() ?? addCard()
      if existing == nil || refresh {
        card.show(row: row, actions: region.actions(row), rightToLeft: environment.isRightToLeft)
      }
      card.place(x: 0, y: CGFloat(index) * pitch, width: bounds.width, height: pitch - gap)
      hosts[row.id] = card
    }
    for card in spare { card.removeFromSuperview() }
  }

  private func addCard() -> AutomationCardView {
    let view = AutomationCardView(frame: .zero)
    addSubview(view)
    return view
  }
}

struct AutomationCardActions {
  var edit: (@MainActor () -> Void)?
  var togglePaused: (@MainActor () -> Void)?
  var runNow: (@MainActor () -> Void)?
  var delete: (@MainActor () -> Void)?
  var share: (@MainActor () -> Void)?
  var clone: (@MainActor () -> Void)?
  var offersClone = false
  var openLastRun: (@MainActor () -> Void)?
  var open: (@MainActor () -> Void)?

  func menuItems(for row: AutomationRow) -> [NativeMenuItem] {
    var items: [NativeMenuItem] = []
    func append(
      _ id: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
      ownerOnly: String, disabledReason: String? = nil
    ) {
      let reason = row.isReadOnly ? ownerOnly : disabledReason
      guard reason != nil || action != nil else { return }
      let destructive = id == "delete"
      items.append(
        NativeMenuItem(
          title: String(localized: String.LocalizationValue(title)), symbol: symbol,
          identifier: "automation-\(id)", isEnabled: reason == nil && action != nil,
          isDestructive: destructive, help: reason, separatorBefore: destructive,
          perform: { if reason == nil { action?() } }))
    }
    if !row.isTrigger {
      append("run", "Run now", "play", runNow, ownerOnly: OwnerOnlyReason.runNow)
    }
    append("edit", "Edit", "pencil", edit, ownerOnly: OwnerOnlyReason.edit)
    append(
      "share", "Share", "square.and.arrow.up", share, ownerOnly: OwnerOnlyReason.share,
      disabledReason: row.shareDisabledReason)
    if offersClone {
      append("clone", "Clone", "plus.square.on.square", clone, ownerOnly: OwnerOnlyReason.clone)
    }
    append(
      row.isPaused ? "resume" : "pause", row.isPaused ? "Resume" : "Pause",
      row.isPaused ? "play.circle" : "pause", togglePaused,
      ownerOnly: row.isPaused ? OwnerOnlyReason.resume : OwnerOnlyReason.pause)
    if let openLastRun, !row.isReadOnly {
      items.append(
        NativeMenuItem(
          title: String(localized: "Open last run"), symbol: "arrow.up.forward.app",
          identifier: "automation-last", perform: openLastRun))
    }
    append("delete", "Delete", "trash", delete, ownerOnly: OwnerOnlyReason.delete)
    return items
  }
}

enum OwnerOnlyReason {
  private static func owner(_ verb: String) -> String {
    "Only the automation\u{2019}s owner can \(verb) it."
  }
  static let runNow = owner("run")
  static let edit = owner("edit")
  static let share = owner("share")
  static let clone = owner("clone")
  static let pause = owner("pause")
  static let resume = owner("resume")
  static let delete = owner("delete")
}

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
      .card(tint: highlighted ? .hover : nil, stroke: .border), in: context, radius: cardRadius)
  }
  static func confirmDelete(
    name: String, in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) {
    context.confirm(
      "Delete this automation?", message: "“\(name)” stops running. Sessions it started stay.",
      accept: "Delete", destructive: true, action: action)
  }
}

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
    ].compactMap(\.self)
  }

  private func command(
    _ verb: String, _ title: String, _ symbol: String, _ action: (@MainActor () -> Void)?,
    reason: String? = nil, enabled: Bool = true
  ) -> PagePaletteAction? {
    action.map {
      PagePaletteAction(
        "\(verb)-\(id)", title, symbol: symbol, detail: reason ?? "Automation",
        enabled: editable && enabled, run: $0)
    }
  }
}
