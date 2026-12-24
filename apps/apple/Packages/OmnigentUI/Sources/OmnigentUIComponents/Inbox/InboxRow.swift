import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct InboxRow {
  let item: InboxItem
  let now: Date?
  let actions: InboxActions
  let isSelected: Bool
  let select: () -> Void
  @NativeValue var isExpanded: Bool
  @NativeValue var reply: String
  var requestedReply: NativeValue<String?> = .constant(nil)
  var reviewingDecision = false

  func toggle() {
    select()
    isExpanded.toggle()
    if isExpanded, item.kind == .suggestion, item.isUnread { actions.markRead?(item) }
  }

  /// Standalone gallery rows and keyboard tests use the same native cells as the Inbox.
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InboxSingleRow(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

private final class InboxSingleRow: NativeSlot {
  private let observation = NativeObservation()

  func show(_ row: InboxRow, in context: NativeViewContext) {
    let state = InboxViewState(items: [row.item], now: row.now)
    let commandReturn = StoredPreference(
      ComposerPreferences.submitWithCommandReturnKey, default: false,
      store: context.settingsDefaults)
    observation.observe { [weak self] in
      let feed = InboxFeed(
        groups: [.init(title: "", items: state.items)],
        selection: row.isSelected ? row.item.id : nil,
        expanded: row.isExpanded ? [row.item.id] : [], now: row.now, actions: row.actions,
        paging: .init(state: state, actions: row.actions, filter: .all, hasItems: true),
        row: { _ in row }, commandReturnSends: commandReturn.value)
      self?.mount(feed, in: context)
    }
  }
}

/// The row's kind at a glance, as the web's tiles: a raised hand for requests, the author's
/// initials for comments, and a check or an alert for finished sessions.
struct InboxKindTile {
  let item: InboxItem

  var symbol: String {
    switch item.kind {
    case .approval, .question: "hand.raised"
    case .comment: "text.bubble"
    case .unread: item.isError ? "exclamationmark.circle" : "checkmark.circle"
    case .suggestion: "lightbulb"
    case .automationFailure: "exclamationmark.triangle"
    }
  }

  var tone: ThemeColor {
    switch item.kind {
    case .approval, .question: Theme.warning
    case .automationFailure: Theme.failure
    case .comment, .unread, .suggestion: item.isError ? Theme.failure : Theme.secondary
    }
  }
}

/// The full reply uses the same Markdown view as the conversation.
struct FullInboxReply {
  let text: String
  let itemID: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(
      insets: .init(Theme.Spacing.medium),
      views: [MarkdownView(text).makeView(in: context)])
    return NativeScrollPane(content: body).named("inbox-full-reply-text-\(itemID)")
  }
}

extension InboxItem {
  var hasReplyDetail: Bool {
    kind == .unread && decision == nil && comment == nil && suggestion == nil
      && automationFailure == nil
  }
}

extension InboxRow {
  struct ReplyNotice {
    let text: String
    let identifier: String
    let failed: Bool
  }

  var showsReplyEditor: Bool {
    item.reply != .sent && item.canReply && actions.reply != nil
  }

  var fullReplyText: String? { item.reply == .sent ? nil : item.fullText }

  var replyNotice: ReplyNotice? {
    switch item.reply {
    case .sent:
      ReplyNotice(
        text: String(localized: "Reply sent. The agent\u{2019}s answer will show up here."),
        identifier: "inbox-reply-sent-\(item.id)", failed: false)
    case .failed(let message) where showsReplyEditor:
      ReplyNotice(text: message, identifier: "inbox-reply-error-\(item.id)", failed: true)
    default: nil
    }
  }

  func editDraft(_ text: String) {
    guard showsReplyEditor, item.reply != .sending, reply != text else { return }
    reply = text
    if case .failed = item.reply { actions.editReply?(item) }
  }

  func canSend(_ text: String) -> Bool {
    showsReplyEditor && item.reply != .sending
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func submitDraft(_ text: String) {
    guard canSend(text) else { return }
    actions.reply?(item, text)
  }
}

/// The visible and spoken strings of an Inbox summary, independent of the expanded detail.
struct InboxSummary: Equatable {
  let kind: String
  let headline: String
  let source: String
  let execution: String
  let age: String
  let pinned: Bool
  let unread: Bool
  let unresolved: Bool

  init(_ item: InboxItem, now: Date) {
    if item.isUnresolved {
      kind = "Needs you"
    } else if let suggestion = item.suggestion {
      kind = suggestion.kindLabel
    } else if !item.isUnread {
      kind = "Read"
    } else if item.kind == .unread {
      kind = item.isError ? "Error" : "Done"
    } else {
      kind = item.kind.title
    }
    let preview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = item.decision?.title ?? ""
    headline = preview.isEmpty ? (fallback.isEmpty ? item.kind.title : fallback) : preview
    source = [item.sessionTitle, item.agentName].filter { !$0.isEmpty }.joined(separator: " · ")
    execution = item.executionContext
    if item.isUnresolved, let since = item.waitingSince {
      age = "Waiting \(RelativeTime.short(since, now: now))"
    } else if item.kind == .suggestion || item.kind == .automationFailure {
      age = RelativeTime.short(item.date, now: now)
    } else {
      age = "Last activity \(RelativeTime.short(item.date, now: now))"
    }
    pinned = item.isPinned
    unread = item.isUnread
    unresolved = item.isUnresolved
  }

  var lines: [String] {
    [kind, pinned ? "Pinned" : "", unread ? "Unread" : "", age, headline, source, execution]
      .filter { !$0.isEmpty }
  }
}

struct InboxSummaryStyle: Equatable {
  let caption: PlatformFont
  let kind: PlatformFont
  let body: PlatformFont
  let headline: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let attention: PlatformColor
  let unread: PlatformColor
  let rtl: Bool

  init(_ environment: NativeViewContext) {
    #if os(macOS)
      body = .preferredFont(forTextStyle: .callout)
      caption = .preferredFont(forTextStyle: .caption1)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      body = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
      caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
    #endif
    headline = .systemFont(ofSize: body.pointSize, weight: .medium)
    kind = .systemFont(ofSize: caption.pointSize, weight: .semibold)
    primary = ThemeColor.primary.resolve(in: environment)
    secondary = Theme.secondary.resolve(in: environment)
    attention = Theme.brandAccent.resolve(in: environment)
    unread = Theme.unread.resolve(in: environment)
    rtl = environment.layoutDirection == .rightToLeft
  }

  func text(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = rtl ? .right : .left
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.lineBreakMode = .byWordWrapping
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func markers(_ summary: InboxSummary) -> NSAttributedString {
    let result = NSMutableAttributedString(
      attributedString: text(
        summary.kind, font: kind, color: summary.unresolved ? attention : secondary))
    if summary.pinned {
      result.append(text("  ", font: caption, color: secondary))
      let attachment = NSTextAttachment()
      #if os(macOS)
        let config = NSImage.SymbolConfiguration(paletteColors: [secondary])
        attachment.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
      #else
        attachment.image = UIImage(systemName: "pin.fill")?.withTintColor(
          secondary, renderingMode: .alwaysOriginal)
      #endif
      attachment.bounds = CGRect(x: 0, y: 0, width: caption.capHeight, height: caption.capHeight)
      result.append(NSAttributedString(attachment: attachment))
      result.append(text(" Pinned", font: caption, color: secondary))
    }
    if summary.unread {
      result.append(text("  ● ", font: caption, color: unread))
      result.append(text("Unread", font: caption, color: secondary))
    }
    return result
  }
}

#if os(macOS)
  typealias InboxSummaryPlatformView = NSView
#else
  typealias InboxSummaryPlatformView = UIView
#endif

/// One backing view lays out a row's text, including wrapped headlines and the optional execution context.
final class InboxSummaryFace: InboxSummaryPlatformView {
  private(set) var summary: InboxSummary?
  private var style: InboxSummaryStyle?
  private var markers = NSAttributedString(string: "")
  private var age = NSAttributedString(string: "")
  private var lines: [NSAttributedString] = []
  private var measuredWidth: CGFloat?
  private var measuredSize: CGSize = .zero
  private var frames: [CGRect] = []

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    @objc var drawnText: String { summary?.lines.joined(separator: "\n") ?? "" }
  #endif

  @discardableResult
  func update(_ summary: InboxSummary, environment: NativeViewContext) -> Bool {
    let style = InboxSummaryStyle(environment)
    guard self.summary != summary || self.style != style else { return false }
    self.summary = summary
    self.style = style
    markers = style.markers(summary)
    age = style.text(summary.age, font: style.caption, color: style.secondary)
    lines = [style.text(summary.headline, font: style.headline, color: style.primary)]
    if !summary.source.isEmpty {
      lines.append(style.text(summary.source, font: style.body, color: style.secondary))
    }
    if !summary.execution.isEmpty {
      lines.append(style.text(summary.execution, font: style.caption, color: style.secondary))
    }
    measuredWidth = nil
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
    return true
  }

  func size(for proposedWidth: CGFloat?) -> CGSize {
    let width = max(1, proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
    guard width != measuredWidth else { return measuredSize }
    let gap = Theme.Spacing.extraSmall
    let rtl = style?.rtl == true
    let markerWidth = ceil(markers.size().width)
    let ageWidth = ceil(age.size().width)
    let sameLine = markerWidth + Theme.Spacing.small + ageWidth <= width
    let markerSize = measured(markers, width: sameLine ? markerWidth : width)
    let ageSize = measured(age, width: min(width, ageWidth))
    let ageY = sameLine ? 0 : markerSize.height + gap
    frames = [
      CGRect(
        x: rtl ? width - markerSize.width : 0, y: 0, width: markerSize.width,
        height: markerSize.height),
      CGRect(
        x: rtl ? 0 : width - ageSize.width, y: ageY, width: ageSize.width, height: ageSize.height),
    ]
    var rowBottom = max(markerSize.height, ageY + ageSize.height)
    for line in lines {
      rowBottom += gap
      let size = measured(line, width: width)
      frames.append(CGRect(x: 0, y: rowBottom, width: width, height: size.height))
      rowBottom += size.height
    }
    measuredWidth = width
    measuredSize = CGSize(width: width, height: ceil(rowBottom))
    return measuredSize
  }

  private var idealWidth: CGFloat {
    ceil(
      max(
        markers.size().width + age.size().width + Theme.Spacing.small,
        lines.map { $0.size().width }.max() ?? 0))
  }

  private func measured(_ text: NSAttributedString, width: CGFloat) -> CGSize {
    let rect = text.boundingRect(
      with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return CGSize(width: width, height: ceil(rect.height))
  }

  override func draw(_ rect: CGRect) {
    _ = size(for: bounds.width)
    for (text, frame) in zip([markers, age] + lines, frames) where frame.intersects(rect) {
      text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
  }
}

/// Failures from the different sources are independent and individually retryable.
struct InboxFeedBanners {
  let state: InboxViewState
  let actions: InboxActions
  let filter: InboxFilter

  func makeView(in context: NativeViewContext) -> NativeView? {
    let banners = NativeStack(spacing: Theme.Spacing.small)
    func banner(
      _ message: String, retry: String = "Retry",
      action: (@MainActor () -> Void)? = nil, id: String
    ) {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let tint = Theme.failure.resolve(in: context)
      row.append(contentIcon("exclamationmark.triangle", color: tint))
      row.append(contentLabel(message, font: context.font(.callout), color: tint), share: 1)
      if let action { row.append(ContentAction(retry, in: context, action: action)) }
      banners.append(row.named(id))
    }
    if state.failedSessionCount > 0 {
      let plural = state.failedSessionCount == 1 ? "session." : "sessions."
      banner(
        "Couldn’t load inbox items from \(state.failedSessionCount) \(plural)",
        action: actions.retry, id: "inbox-load-error")
    }
    if state.suggestionWriteFailed {
      banner(
        "Couldn’t save your response to this suggestion. Try again.",
        id: "inbox-suggestion-write-error")
    }
    if filter == .advisor, state.advisorSettingsFailed {
      banner(
        "Couldn’t load Omni Advisor settings, so its suggestions are not shown.",
        retry: "Retry settings", action: actions.retryAdvisorSettings,
        id: "inbox-advisor-settings-error")
    }
    if state.suggestionsFailed {
      banner(
        "Couldn’t load suggestions.", retry: "Retry suggestions",
        action: actions.retrySuggestions, id: "inbox-suggestions-error")
    }
    if state.automationsFailed, filter != .awaiting {
      banner(
        "Couldn’t load automation failures.", retry: "Retry automations",
        action: actions.retryAutomations, id: "inbox-automations-error")
    }
    return banners.subviews.isEmpty ? nil : banners
  }
}

struct InboxFeedPaging {
  enum Page: CaseIterable { case sessions, suggestions, automations }

  struct Command {
    let id: String
    let title: String
    let load: (@MainActor () -> Void)?

    init(_ id: String, _ title: String, loading: Bool, load: @escaping @MainActor () -> Void) {
      self.id = id
      self.title = loading ? String(localized: "Loading…") : title
      self.load = loading ? nil : load
    }
  }

  static let checkingTitle = String(localized: "Checking remaining sessions…")
  let checking: Bool
  private(set) var commands: [Page: Command] = [:]
  var isEmpty: Bool { !checking && commands.isEmpty }

  init(state: InboxViewState, actions: InboxActions, filter: InboxFilter, hasItems: Bool) {
    checking = state.isAssembling && hasItems
    if state.hasMoreSessions, let load = actions.loadMoreSessions {
      commands[.sessions] = Command(
        "inbox-load-more", String(localized: "Load more sessions"),
        loading: state.isLoadingMoreSessions, load: load)
    }
    guard filter != .awaiting else { return }
    if state.hasMoreSuggestions, let load = actions.loadMoreSuggestions {
      commands[.suggestions] = Command(
        "inbox-load-more-suggestions", String(localized: "Load more suggestions"),
        loading: state.isLoadingMoreSuggestions, load: load)
    }
    if state.hasMoreAutomations, let load = actions.loadMoreAutomations {
      commands[.automations] = Command(
        "inbox-check-more-automations", String(localized: "Check more automations"),
        loading: state.isLoadingMoreAutomations, load: load)
    }
  }
}

#if os(macOS)
  typealias InboxPagingCellBase = NSTableCellView
  private typealias PagingButton = MacPressButton
#else
  typealias InboxPagingCellBase = UITableViewCell
  private typealias PagingButton = TouchPrimaryActionButton
#endif

/// Each feed keeps its button as the other feeds start and finish loading.
final class InboxPagingCell: InboxPagingCellBase {
  private let buttons = InboxFeedPaging.Page.allCases.map { (page: $0, button: PagingButton()) }
  private var paging: InboxFeedPaging?

  #if os(macOS)
    private let spinner = NSProgressIndicator()
    private let caption = NSTextField(wrappingLabelWithString: InboxFeedPaging.checkingTitle)
    private lazy var status = NSStackView(views: [spinner, caption])

    override init(frame: NSRect) {
      super.init(frame: frame)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityElement(false)
      caption.font = .preferredFont(forTextStyle: .callout)
      caption.textColor = .secondaryLabelColor
      caption.setAccessibilityIdentifier("inbox-checking")
      for (_, button) in buttons {
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(load(_:))
      }
      let stack = NSStackView(views: [status] + buttons.map(\.button))
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.setHuggingPriority(.defaultHigh, for: .vertical)
      stack.spacing = Theme.Spacing.small
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.medium),
      ])
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      if unsafe window != nil && paging?.checking == true {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }
  #else
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let caption = UILabel()
    private lazy var status = UIStackView(arrangedSubviews: [spinner, caption])

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      accessibilityIdentifier = "inbox-paging"
      backgroundColor = .clear
      selectionStyle = .none
      spinner.isAccessibilityElement = false
      status.alignment = .center
      status.spacing = Theme.Spacing.small
      caption.text = InboxFeedPaging.checkingTitle
      caption.numberOfLines = 0
      caption.textColor = .secondaryLabel
      caption.adjustsFontForContentSizeCategory = true
      caption.accessibilityIdentifier = "inbox-checking"
      for (_, button) in buttons {
        button.configuration = .tinted()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        let target = button.heightAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        target.priority = .defaultHigh
        target.isActive = true
        button.addTarget(self, action: #selector(load(_:)), for: .primaryActionTriggered)
      }
      let stack = UIStackView(arrangedSubviews: [status] + buttons.map(\.button))
      stack.axis = .vertical
      stack.alignment = .leading
      stack.spacing = Theme.Spacing.medium
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      ])
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      if window != nil && paging?.checking == true {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: InboxFeedPaging, environment: NativeViewContext) {
    let previous = paging
    paging = next
    var needsMeasure = previous?.checking != next.checking
    #if os(macOS)
      userInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    #else
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      tintColor = Theme.accent.resolve(in: environment)
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      if caption.font != font {
        caption.font = font
        needsMeasure = true
      }
    #endif
    if previous?.checking != next.checking {
      status.isHidden = !next.checking
      updateSpinner()
    }
    for (page, button) in buttons {
      let command = next.commands[page]
      button.isEnabled = environment.isEnabled && command?.load != nil
      if let previous, previous.commands[page]?.title == command?.title { continue }
      needsMeasure = true
      button.isHidden = command == nil
      #if os(macOS)
        button.setAccessibilityIdentifier(command?.id)
        button.title = command?.title ?? ""
      #else
        button.accessibilityIdentifier = command?.id
        button.configuration?.title = command?.title
      #endif
    }
    if needsMeasure { invalidateIntrinsicContentSize() }
  }

  @objc private func load(_ sender: PagingButton) {
    guard sender.isEnabled, let page = buttons.first(where: { $0.button === sender })?.page else {
      return
    }
    paging?.commands[page]?.load?()
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    paging = nil
    updateSpinner()
  }
}
