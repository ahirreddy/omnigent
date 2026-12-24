import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkedFold {
  let items: [TranscriptItem]
  let isLive: Bool
  let duration: TimeInterval?
  let decorations: [String: MessageDecoration]

  // No choice follows the turn: open while live, closed once settled.
  static func disclosureKey(items: [TranscriptItem]) -> String {
    "worked-\(items.first?.id ?? "")"
  }

  /// "4 steps": each tool call and each other item is one.
  static func title(items: [TranscriptItem]) -> String {
    let count = items.reduce(0) { total, item in
      if case .tools(_, let entries) = item { return total + max(entries.count, 1) }
      return total + 1
    }
    return count == 1 ? "1 step" : "\(count) steps"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let disclosure = RowDisclosure(context)
    let key = Self.disclosureKey(items: items)
    return ObservedContent {
      let expanded = disclosure.isExpanded(key, default: isLive)
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
      let button = ContentAction(
        Self.title(items: items), symbol: expanded ? "chevron.down" : "chevron.right", in: context
      ) {
        disclosure.choose(!expanded, for: key)
      }
      button.identify("worked-fold-\(items.first?.id ?? "empty")")
      button.explain(duration.map(TurnElapsed.worked))
      let height: CGFloat
      #if os(macOS)
        let font = NSFont.systemFont(ofSize: context.typeRamp.body)
        button.font = font
        height = TranscriptTableFoldButton.controlHeight(font: font)
        button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
        button.imagePosition = .imageTrailing
        button.contentTintColor = .secondaryText
      #else
        height = Theme.Control.target
        button.accessibilityValue = expanded ? "Expanded" : "Collapsed"
        button.configuration?.imagePlacement = .trailing
        button.tintColor = .secondaryText
      #endif
      let header = NativeStack(.horizontal, alignment: .center, views: [button])
      header.appendSpace()
      stack.append(header, fixed: height)
      stack.append(contentDivider(), fixed: 1)
      if expanded {
        stack.append(WorkedFoldItems(items: items, decorations: decorations).makeView(in: context))
      }
      return stack
    }
  }
}

struct WorkedFoldItems {
  let items: [TranscriptItem]
  let decorations: [String: MessageDecoration]

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for item in items {
      stack.append(TranscriptItemView(item: item, decorations: decorations).makeView(in: context))
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium - 1)
    row.append(contentDivider(vertical: true), fixed: 1)
    row.append(stack, share: 1)
    return row
  }
}

struct TranscriptItemView {
  let item: TranscriptItem
  let decorations: [String: MessageDecoration]

  func makeView(in context: NativeViewContext) -> NativeView {
    switch item {
    case .message(let row):
      MessageRowView(row: row, decoration: decorations[row.id] ?? MessageDecoration()).makeView(
        in: context)
    case .toolFragment(let fragment): ToolRunFragmentView(fragment: fragment).makeView(in: context)
    case .tools(_, let entries): ToolGroupView(entries: entries).makeView(in: context)
    case .activity(let row): ActivityRowView(row: row).makeView(in: context)
    }
  }
}

struct WorkingIndicator {
  static let identifier = "transcript-working"
  let isBlocked: Bool
  var startedAt: Date?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row: NativeView
    if isBlocked {
      row = TurnStatusRow.make(
        glyph: contentIcon("hand.raised.fill", color: Theme.attention.resolve(in: context)),
        label: contentLabel(
          "Waiting for your response to the request below.", font: context.font(.callout),
          color: .secondaryText))
    } else {
      let timer = ElapsedTimeline(start: startedAt, font: context.font(.callout)) { now in
        TurnElapsed.label(since: startedAt, now: now)
      }
      row = TurnStatusRow.make(glyph: TypingIndicator.makeView(in: context), label: timer)
    }
    return row.named(Self.identifier)
  }
}

struct PlanCard {
  let section: EventSection
  static func disclosureKey(_ section: EventSection) -> String { "plan-\(section.id)" }
  private var disclosureKey: String { Self.disclosureKey(section) }
  #if os(macOS)
    private typealias NativeCard = MacPlanCard
  #else
    private typealias NativeCard = MobilePlanCard
  #endif

  private final class PinnedCard: NativeSlot {
    let observation = NativeObservation()
    let fallback = TranscriptDisclosures()
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = PinnedCard(frame: .zero)
    update(card, in: context)
    return card
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let card = view as? PinnedCard else { return }
    let store = context.transcriptDisclosures ?? card.fallback
    let disclosure = RowDisclosure(context.setting(\.transcriptDisclosures, store))
    card.observation.bind {
      disclosure.isExpanded(disclosureKey)
    } update: { [weak card] expanded in
      let model = NativeCard(section: section, expanded: expanded) {
        disclosure.choose($0, for: disclosureKey)
      }
      card?.mount(model, in: context)
    }
  }
}

struct InlineDecisions {
  let state: ConversationViewState
  let actions: ConversationActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.row)
    let drafts = context.decisionDrafts ?? DecisionDrafts()
    for card in state.decisions where !card.answered {
      let view = DecisionCardView(
        card: card, phase: state.phase(of: card), isReadOnly: state.header.readOnly,
        respond: actions.respond.map { respond in { respond(card, $0) } },
        validate: actions.validateForm.map { validate in { validate(card, $0) } },
        draft: drafts.binding(card.id)
      ).makeView(in: context)
      stack.append(
        InlineDecisionReporter(view, id: card.id, showsApprove: true, in: context).named(
          "inline-\(card.id)"))
    }
    return stack
  }
}

extension NativeViewContext {
  private enum DraftsKey: NativeContextKey {
    static let defaultValue: DecisionDrafts? = nil
  }
  var decisionDrafts: DecisionDrafts? {
    get { self[DraftsKey.self] }
    set { self[DraftsKey.self] = newValue }
  }
}

/// Form drafts per decision card, shared by the inline cards and the dock.
@Observable
final class DecisionDrafts {
  var drafts: [String: FormDraft] = [:]

  func binding(_ id: String) -> NativeValue<FormDraft> {
    NativeValue(get: { self.drafts[id, default: FormDraft()] }, set: { self.drafts[id] = $0 })
  }
}

// MARK: - TurnElapsed

/// The live turn's elapsed time, shared by the chat and CLI styles: "Working · 12s" in chat and
/// "Working (12s · esc to interrupt)" in CLI, as the Codex CLI shows it.
nonisolated enum TurnElapsed {
  /// When the running turn started: the store's time, else the timestamp of the message that
  /// started it. `nil` when neither is known, so no wrong time is shown.
  /// - Parameter state: The conversation.
  /// - Returns: The start, while a turn runs.
  static func start(in state: ConversationViewState) -> Date? {
    guard state.header.status == .running else { return nil }
    if let started = state.turnStartedAt { return started }
    guard let prompt = state.rows.last(where: { $0.role == .user }) else { return nil }
    return state.timestamps[prompt.id] ?? prompt.createdAt
  }

  /// "12s" or "1m 4s" since `start`.
  static func elapsed(since start: Date, now: Date) -> String {
    TurnLayout.duration(max(0, now.timeIntervalSince(start)).rounded(.down))
  }

  /// "Working · 12s", or "Working" without a start.
  static func label(since start: Date?, now: Date) -> String {
    guard let start else { return "Working" }
    return "Working \u{00B7} \(elapsed(since: start, now: now))"
  }

  /// "Worked for 3s" under a settled answer.
  static func worked(_ duration: TimeInterval) -> String {
    "Worked for \(TurnLayout.duration(duration))"
  }
}

/// Re-renders its content once a second while a start is known; otherwise once.
final class ElapsedTimeline: NativeSlot {
  private var ticking: Task<Void, Never>?
  private let label: ContentLabel
  private let render: @MainActor (Date) -> String

  init(
    start: Date?, font: NativeFont, color: NativeColor = .secondaryText,
    render: @escaping @MainActor (Date) -> String
  ) {
    self.render = render
    label = contentLabel(render(Date()), font: font, color: color)
    super.init(frame: .zero)
    content = label
    guard start != nil else { return }
    attachmentDidChange = { [weak self] attached in self?.schedule(attached) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  isolated deinit { ticking?.cancel() }

  private func schedule(_ attached: Bool) {
    ticking?.cancel()
    guard attached else { return }
    ticking = Task { [weak self] in
      while !Task.isCancelled {
        self?.refresh()
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
  }

  private func refresh() {
    label.setContent(render(Date()))
    contentParent?.requestLayout()
  }
}

extension TypingIndicator {
  static func makeView(in context: NativeViewContext) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion).makeView(in: context), width: size.width,
      height: size.height)
  }
}

extension LiveIndicator {
  static func makeView(in context: NativeViewContext, color: ThemeColor = .running) -> NativeView {
    SizedContent(
      LoopingIndicator(shape: shape, motion: motion, color: color).makeView(in: context),
      width: size.width, height: size.height)
  }
}

struct WorkedForLabel {
  let duration: TimeInterval
  let finished: Date?
  func makeView(in context: NativeViewContext) -> NativeView {
    let label = contentLabel(
      TurnElapsed.worked(duration), font: context.font(.caption1), color: .secondaryText)
    label.explain(finished.map { "Finished \(MessageTimestamp.format($0, now: Date()))" })
    return label.named("worked-for")
  }
}

enum TurnStatusRow {
  static let glyphWidth: CGFloat = 26
  static func make(glyph: NativeView, label: NativeView) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let column = NativeStack(.vertical, alignment: .start, views: [glyph])
    row.append(column, fixed: glyphWidth)
    row.append(label, share: 1)
    return row
  }
}

struct StartupDeliveryLabel {
  let outcome: StartupDelivery
  let rowID: String

  var title: LocalizedStringResource {
    outcome == .notDelivered ? "Not delivered" : "Delivery unconfirmed"
  }
  static let symbol = "exclamationmark.circle"
  var identifier: String { "message-undelivered-\(rowID)" }

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      if let view = MacMessageAccessory(.startupDelivery(outcome), rowID: rowID, in: context) {
        return view
      }
    #endif
    return NativeStack(
      .horizontal, spacing: Theme.Spacing.small, alignment: .center,
      views: [
        contentIcon(Self.symbol),
        contentLabel(
          String(localized: title), font: context.font(.caption1), color: .secondaryText),
      ]
    ).named(identifier)
  }
}

struct RespondingLabel {
  static let title: LocalizedStringResource = "Responding"
  static let preparingTitle: LocalizedStringResource = "Preparing a reply"
  var preparing = false

  func makeView(in context: NativeViewContext) -> NativeView {
    TurnStatusRow.make(
      glyph: preparing
        ? TypingIndicator.makeView(in: context) : LiveIndicator.makeView(in: context),
      label: contentLabel(
        String(localized: preparing ? Self.preparingTitle : Self.title),
        font: context.font(.callout), color: .secondaryText))
  }
}

struct AssistantMessageFooter {
  let row: Row
  let decoration: MessageDecoration
  let actions: ConversationActions
  let focus: NativeValue<Bool>

  func makeView(in context: NativeViewContext) -> NativeView {
    if row.isStreaming {
      return row.text.isEmpty ? NativeSlot(frame: .zero) : RespondingLabel().makeView(in: context)
    }
    let line = NativeStack(.horizontal, alignment: .center)
    if let workedFor = decoration.workedFor {
      line.append(
        WorkedForLabel(duration: workedFor, finished: decoration.timestamp).makeView(in: context))
    }
    line.appendSpace()
    line.append(
      MessageActionRow(
        row: row, actions: actions, timestamp: decoration.timestamp,
        focus: focus
      ).makeView(in: context))
    return line
  }
}

// MARK: - MacPlanCard

#if os(macOS)
  struct MacPlanCard: NativeControlConfiguration {
    let section: EventSection
    let expanded: Bool
    let choose: (Bool) -> Void

    typealias Coordinator = Void
    typealias Control = MacPlanCardView
    func makeControl(context: Context) -> MacPlanCardView {
      MacPlanCardView(frame: .zero)
    }

    func refresh(_ view: MacPlanCardView, context: Context) {
      view.update(section, expanded: expanded, environment: context.environment, choose: choose)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacPlanCardView, context: Context)
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }

  final class MacPlanCardView: NSView {
    private let button = MacPressButton(frame: .zero)
    private let title = NSTextField(labelWithString: "")
    private let symbol = NSImageView(frame: .zero)
    private let indicator = NSImageView(frame: .zero)
    private var scroll: PlanChecklistScroll?
    private var todos: [SectionReading.Todo] = []
    private var section: EventSection?
    private struct Style: Equatable {
      let rows: PlanChecklistStyle
      let surface: NSColor
      let border: NSColor
      let borderWidth: CGFloat
      let locale: Locale
      let enabled: Bool

      init(_ environment: NativeViewContext) {
        rows = PlanChecklistStyle(environment)
        surface = ThemeColor.surface.resolve(in: environment)
        border = ThemeColor.border.resolve(in: environment)
        borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
        locale = environment.locale
        enabled = environment.isEnabled
      }
    }

    private var cardStyle: Style?
    private(set) var expanded = false
    private var rtl = false
    private var choose: ((Bool) -> Void)?
    private let horizontal = Theme.Spacing.medium
    private let vertical = Theme.Spacing.small

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.large
      layer?.cornerCurve = .continuous
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("plan-card")
      button.cell = MacPressButton.AccessibleCell(textCell: "")
      button.isBordered = false
      button.target = self
      button.action = #selector(toggle)
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.disclosureTriangle)
      button.setAccessibilityIdentifier("plan-card-toggle")
      button.cell?.setAccessibilityRole(.disclosureTriangle)
      button.cell?.setAccessibilityIdentifier("plan-card-toggle")
      title.lineBreakMode = .byTruncatingTail
      for view in [title, symbol, indicator] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ next: EventSection, expanded: Bool, environment: NativeViewContext,
      choose: @escaping (Bool) -> Void
    ) {
      self.choose = choose
      let appearance = Style(environment)
      let changed = self.cardStyle != appearance
      guard changed || section != next || self.expanded != expanded else { return }
      if next != section || self.cardStyle?.locale != appearance.locale {
        section = next
        todos = SectionReading.todos(next)
        let done = todos.count { $0.state == .completed }
        let text = String(localized: "Plan (\(done)/\(todos.count))", locale: environment.locale)
        title.stringValue = text
        button.setAccessibilityLabel(text)
        button.cell?.setAccessibilityLabel(text)
      }
      self.expanded = expanded
      self.cardStyle = appearance
      let style = appearance.rows
      rtl = style.rtl
      if changed { apply(appearance) }
      indicator.image = NSImage(
        systemSymbolName: expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right"),
        accessibilityDescription: nil
      )?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
      button.setAccessibilityExpanded(expanded)
      button.cell?.setAccessibilityExpanded(expanded)
      if expanded {
        let list = scroll ?? PlanChecklistScroll(frame: .zero)
        list.update(
          PlanChecklist(todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: vertical),
          style: style)
        if unsafe list.superview == nil { addSubview(list) }
        scroll = list
        setAccessibilityChildren([button, list])
      } else {
        if let scroll, scroll.contentView.bounds.origin != .zero {
          scroll.contentView.scroll(to: .zero)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
        scroll?.removeFromSuperview()
        setAccessibilityChildren([button])
      }
      needsLayout = true
      invalidateIntrinsicContentSize()
    }

    private func apply(_ appearance: Style) {
      let style = appearance.rows
      title.font = style.activeFont
      title.textColor = style.primary
      symbol.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
      symbol.contentTintColor = style.primary
      indicator.contentTintColor = style.secondary
      layer?.backgroundColor = appearance.surface.cgColor
      layer?.borderColor = appearance.border.cgColor
      layer?.borderWidth = appearance.borderWidth
      button.isEnabled = appearance.enabled
    }

    @objc private func toggle() { choose?(!expanded) }

    private var labelHeight: CGFloat { ceil(title.intrinsicContentSize.height) }
    private var headerHeight: CGFloat { labelHeight + 2 * Theme.Spacing.extraSmall }
    private var indent: CGFloat { Theme.Spacing.large }

    func size(at proposedWidth: CGFloat?) -> CGSize {
      let natural =
        horizontal * 2 + indent + Theme.Spacing.large + Theme.Spacing.extraSmall
        + ceil(title.intrinsicContentSize.width)
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(natural, expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      return CGSize(
        width: width,
        height: 2 * vertical + headerHeight + (expanded ? scroll?.size(at: inner).height ?? 0 : 0))
    }

    override func layout() {
      super.layout()
      let remaining = max(0, bounds.width - 2 * horizontal)
      func rowFrame(_ offset: CGFloat, _ width: CGFloat) -> CGRect {
        let taken = min(max(0, remaining - offset), width)
        return CGRect(
          x: rtl ? bounds.width - horizontal - offset - taken : horizontal + offset,
          y: vertical + Theme.Spacing.extraSmall, width: taken, height: labelHeight)
      }
      indicator.frame = rowFrame(0, 12)
      symbol.frame = rowFrame(indent, Theme.Spacing.large)
      title.frame = rowFrame(indent + Theme.Spacing.large + Theme.Spacing.extraSmall, remaining)
      button.frame = CGRect(x: horizontal, y: vertical, width: remaining, height: headerHeight)
      if expanded, let scroll {
        let width = remaining
        scroll.frame = CGRect(
          x: horizontal, y: vertical + headerHeight,
          width: width, height: scroll.size(at: width).height)
      }
    }
  }
#endif

// MARK: - MobilePlanCard

#if os(iOS)
  /// Chat pins the card in a safe-area bar. CLI places the same view inside its transcript header.
  struct MobilePlanCard: NativeControlConfiguration {
    let section: EventSection
    let expanded: Bool
    let choose: (Bool) -> Void

    typealias Coordinator = Void
    typealias Control = MobilePlanCardView
    func makeControl(context: Context) -> MobilePlanCardView { MobilePlanCardView(frame: .zero) }

    func refresh(_ view: MobilePlanCardView, context: Context) {
      view.update(section, expanded: expanded, environment: context.environment, choose: choose)
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: MobilePlanCardView, context: Context)
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }

  final class MobilePlanCardView: UIView {
    private struct Style: Equatable {
      let rows: PlanChecklistStyle
      let surface: UIColor
      let border: UIColor
      let borderWidth: CGFloat
      let accent: UIColor
      let locale: Locale
      let enabled: Bool

      init(_ values: NativeViewContext) {
        rows = PlanChecklistStyle(values)
        surface = ThemeColor.surface.resolve(in: values)
        border = ThemeColor.border.resolve(in: values)
        borderWidth = values.colorSchemeContrast == .increased ? 1.5 : 0.5
        accent = values.controlAccent
        locale = values.locale
        enabled = values.isEnabled
      }
    }

    private let button = TouchPrimaryActionButton(type: .system)
    private let indicator = UIImageView()
    private var scroll: PlanChecklistScroll?
    private var section: EventSection?
    private var todos: [SectionReading.Todo] = []
    private var style: Style?
    private var measuredHeader: (width: CGFloat, height: CGFloat)?
    private var choose: ((Bool) -> Void)?
    private(set) var expanded = false
    private let horizontal = Theme.Spacing.medium
    private let vertical = Theme.Spacing.small

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = Theme.Radius.large
      layer.cornerCurve = .continuous
      accessibilityIdentifier = "plan-card"
      accessibilityContainerType = .semanticGroup
      shouldGroupAccessibilityChildren = true
      button.isPointerInteractionEnabled = true
      button.contentHorizontalAlignment = .leading
      button.accessibilityIdentifier = "plan-card-toggle"
      button.addTarget(self, action: #selector(toggle), for: .primaryActionTriggered)
      addSubview(button)
      indicator.isAccessibilityElement = false
      indicator.contentMode = .scaleAspectFit
      addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ next: EventSection, expanded: Bool, environment: NativeViewContext,
      choose: @escaping (Bool) -> Void
    ) {
      self.choose = choose
      let appearance = Style(environment)
      let changed = section != next
      guard changed || self.expanded != expanded || style != appearance else { return }
      if changed {
        if section?.id != next.id { scroll?.contentOffset = .zero }
        section = next
        todos = SectionReading.todos(next)
      }
      self.expanded = expanded
      style = appearance
      showHeader(appearance)
      if expanded {
        let list = scroll ?? PlanChecklistScroll(frame: .zero)
        list.update(
          PlanChecklist(todos: todos, maxHeight: 150, horizontalInset: 0, verticalInset: vertical),
          style: appearance.rows)
        if list.superview == nil { addSubview(list) }
        scroll = list
        accessibilityElements = [button, list]
      } else {
        scroll?.contentOffset = .zero
        scroll?.removeFromSuperview()
        accessibilityElements = [button]
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private func showHeader(_ style: Style) {
      backgroundColor = style.surface
      layer.borderColor = style.border.cgColor
      layer.borderWidth = style.borderWidth
      let rtl = style.rows.rtl
      let font = style.rows.activeFont
      let direction = rtl ? "chevron.left" : "chevron.right"
      indicator.image = UIImage(
        systemName: expanded ? "chevron.down" : direction,
        withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      indicator.tintColor = style.enabled ? style.accent : style.rows.tertiary
      let done = todos.count { $0.state == .completed }
      let title = String(localized: "Plan (\(done)/\(todos.count))", locale: style.locale)
      var text = AttributedString(title)
      text.font = font
      var configuration = UIButton.Configuration.plain()
      configuration.attributedTitle = text
      configuration.titleLineBreakMode = .byWordWrapping
      configuration.image = UIImage(systemName: "checklist")
      configuration.imagePadding = Theme.Spacing.small
      configuration.preferredSymbolConfigurationForImage = .init(font: font)
      configuration.baseForegroundColor = style.rows.primary
      configuration.contentInsets = NSDirectionalEdgeInsets(
        top: vertical, leading: horizontal, bottom: vertical,
        trailing: horizontal + indicatorSize + Theme.Spacing.small)
      button.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      button.configuration = configuration
      button.titleLabel?.numberOfLines = 0
      measuredHeader = nil
      button.accessibilityLabel = title
      button.accessibilityExpandedStatus = expanded ? .expanded : .collapsed
      button.isEnabled = style.enabled
    }

    @objc private func toggle() {
      guard button.isEnabled else { return }
      choose?(!expanded)
    }

    private var indicatorSize: CGFloat { ceil(style?.rows.activeFont.pointSize ?? 0) }

    private func headerHeight(at width: CGFloat) -> CGFloat {
      if let measuredHeader, measuredHeader.width == width { return measuredHeader.height }
      let size = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      let height = max(Theme.Control.target, ceil(size.height))
      measuredHeader = (width, height)
      return height
    }

    func size(at proposedWidth: CGFloat?) -> CGSize {
      let width =
        proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
        ?? max(
          ceil(button.intrinsicContentSize.width),
          expanded ? (scroll?.size(at: nil).width ?? 0) + 2 * horizontal : 0)
      let inner = max(0, width - 2 * horizontal)
      let steps = expanded ? (scroll?.size(at: inner).height ?? 0) + vertical : 0
      return CGSize(width: width, height: headerHeight(at: width) + steps)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let height = headerHeight(at: bounds.width)
      button.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
      let width = max(0, bounds.width - 2 * horizontal)
      let side = min(indicatorSize, width)
      let left = style?.rows.rtl == true ? horizontal : bounds.width - horizontal - side
      indicator.frame = CGRect(x: left, y: floor((height - side) / 2), width: side, height: side)
      if expanded, let scroll {
        scroll.frame = CGRect(
          x: horizontal, y: height, width: width, height: scroll.size(at: width).height)
      }
    }
  }
#endif
