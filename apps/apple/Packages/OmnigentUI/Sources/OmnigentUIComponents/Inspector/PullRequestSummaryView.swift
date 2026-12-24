import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The Summary tab: reviewers beside labels, then CI checks with the merge control, then the
/// description, as the web's PR panel orders them.
struct PullRequestSummaryView {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  /// The description being edited, kept by the detail view across tab switches.
  var draft: NativeValue<PullRequestDescriptionDraft?> = .constant(nil)

  var showsChecks: Bool { !state.checks.isEmpty || state.checksNote != nil }

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      let view = MacRequestSummary(frame: .zero)
      view.show(self, in: context)
      return view
    #else
      return MobilePullRequestSummaryList(summary: self).makeView(in: context)
    #endif
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? MacRequestSummary)?.show(self, in: context)
    #else
      (view as? BoundControl<MobilePullRequestSummaryList>)?.apply(
        MobilePullRequestSummaryList(summary: self), in: context)
    #endif
  }
}

enum PullRequestChecksSection {
  static func symbol(_ bucket: PullRequestCheckGroup.Bucket) -> String {
    switch bucket {
    case .passing: "checkmark.circle.fill"
    case .pending: "circle.dotted.circle"
    case .failing: "xmark.circle.fill"
    case .cancelled: "nosign"
    case .skipped: "minus.circle"
    }
  }

  static func color(_ bucket: PullRequestCheckGroup.Bucket) -> ThemeColor {
    switch bucket {
    case .passing: .prGreen
    case .pending: .prAmber
    case .failing: .prRed
    case .cancelled, .skipped: .secondary
    }
  }
}

#if os(macOS)
  private final class MacRequestSummary: NativeLayoutView {
    private let people = NativeSlot()
    private let divider = contentDivider()
    private let checks = NativeSlot()
    private let outline = NativeSlot()
    private let checkRows = NativeStack(spacing: Theme.Spacing.small)
    private let footer = RequestSummaryFooter(frame: .zero)
    private var expanded = Set<PullRequestCheckGroup.Bucket>()
    private var currentURL: String?

    override init(frame: CGRect) {
      super.init(frame: frame)
      checkRows.append(checks)
      checkRows.append(outline)
      let body = NativeStack(
        spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
        views: [people, divider, checkRows, footer])
      addSubview(NativeScrollPane(content: body))
    }

    func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
      if currentURL != summary.state.url {
        currentURL = summary.state.url
        expanded.removeAll()
      }
      people.isHidden = !summary.showsPeople
      divider.isHidden = people.isHidden
      if !summary.showsPeople {
        people.content = nil
      } else if summary.editsPeople {
        let body = people.content as? RequestPeopleContent ?? RequestPeopleContent(frame: .zero)
        body.show(summary, in: context)
        if people.content !== body { people.content = body }
      } else {
        people.mount(MacPullRequestSummaryIntro(part: summary.readOnlyPeople), in: context)
      }
      checkRows.isHidden = !summary.showsChecks
      if summary.showsChecks {
        checks.mount(
          MacPullRequestSummaryIntro(part: .checks(note: summary.state.checksNote)), in: context)
      }
      outline.isHidden = summary.state.checks.isEmpty
      if !outline.isHidden {
        let expanded = NativeValue<Set<PullRequestCheckGroup.Bucket>>(
          get: { [weak self] in self?.expanded ?? [] },
          set: { [weak self] value in
            self?.expanded = value
            self?.outline.invalidateMeasurement()
          })
        outline.mount(
          PullRequestCheckOutline(
            groups: summary.state.checks, expanded: expanded, open: summary.open),
          in: context)
      }
      footer.show(summary, in: context)
    }
  }
#endif

/// Keep both picker anchors in place as the columns wrap, so a live search survives resizing.
final class RequestPeopleContent: NativeLayoutView {
  private let people = NativeSlot()
  private let labels = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(people)
    addSubview(labels)
  }

  func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
    let state = summary.state
    people.isHidden = !state.showsReviewers
    labels.isHidden = !state.showsLabels
    if state.showsReviewers {
      let section = PullRequestReviewersSection(
        reviewers: state.reviewers,
        requested: state.requestedReviewers, author: state.author,
        editable: state.canEditReviewers, extras: summary.extras)
      if let current = people.content as? RequestPeopleSection {
        section.update(current, in: context)
      } else {
        people.content = section.makeView(in: context)
      }
    } else {
      people.content = nil
    }
    if state.showsLabels {
      let section = PullRequestLabelsSection(
        labels: state.labels, editable: state.canEditLabels,
        extras: summary.extras)
      if let current = labels.content as? RequestPeopleSection {
        section.update(current, in: context)
      } else {
        labels.content = section.makeView(in: context)
      }
    } else {
      labels.content = nil
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width, placing: nil)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(rect.width, placing: rect)
  }

  private func measure(_ width: CGFloat?, placing rect: CGRect?) -> CGSize {
    let gap = Theme.Spacing.large
    let sections = [people, labels].filter { !$0.isHidden }
    let ideal = sections.map { $0.contentSizeThatFits().width }.max() ?? 0
    let available = width ?? (ideal * CGFloat(sections.count) + gap)
    let both = sections.count == 2 && 2 * ideal + gap <= available
    let column = both ? floor((available - gap) / 2) : available
    var height = CGFloat.zero
    for (index, section) in sections.enumerated() {
      let size = section.contentSizeThatFits(width: column)
      let top = index == 0 || both ? 0 : height + gap
      if let rect {
        let right = (index == 1) != isLayoutRightToLeft
        let left = both && right ? rect.maxX - column : rect.minX
        section.place(in: CGRect(x: left, y: rect.minY + top, width: column, height: size.height))
      }
      height = max(height, top + size.height)
    }
    return CGSize(width: available, height: height)
  }
}

final class RequestSummaryFooter: NativeSlot {
  private let automatic = NativeSlot()
  private let merge = NativeSlot()
  private let divider = contentDivider()
  private let details = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(
      spacing: Theme.Spacing.large, views: [automatic, merge, divider, details])
  }

  func show(_ summary: PullRequestSummaryView, in context: NativeViewContext) {
    let extras = summary.extras
    automatic.isHidden = extras.autoMerge == nil
    automatic.content = extras.autoMerge
    if let queue = extras.mergeQueue {
      merge.content = queue
    } else if let state = summary.state.merge {
      let controls = merge.content as? RequestMergeContent ?? RequestMergeContent(frame: .zero)
      controls.show(summary.state, merge: state, extras: extras, in: context)
      if merge.content !== controls { merge.content = controls }
    } else {
      merge.content = nil
    }
    merge.isHidden = merge.content == nil
    divider.isHidden = !summary.showsChecks && merge.isHidden
    let description = PullRequestDescriptionSection(
      state: summary.state, extras: extras, draft: summary.draft)
    if let current = details.content {
      description.update(current, in: context)
    } else {
      details.content = description.makeView(in: context)
    }
  }
}

// MARK: - PullRequestSummaryIntro

/// Read-only data for the two native summary sections.
enum PullRequestSummaryIntro: Equatable {
  case people(reviewers: [PullRequestIntroLine.Item], labels: [PullRequestIntroLine.Item])
  case checks(note: String?)
}

extension PullRequestSummaryView {
  var showsPeople: Bool { state.showsReviewers || state.showsLabels }

  /// Keep the pickers, including any open popover, together while the checks change.
  var editsPeople: Bool {
    (state.showsReviewers && state.canEditReviewers && extras.actions.setReviewer != nil)
      || (state.showsLabels && state.canEditLabels && extras.actions.setLabel != nil)
  }

  var readOnlyPeople: PullRequestSummaryIntro {
    var reviewers: [PullRequestIntroLine.Item] = []
    var labels: [PullRequestIntroLine.Item] = []
    if state.showsReviewers {
      reviewers.append(.heading("REVIEWERS"))
      if state.reviewers.isEmpty { reviewers.append(.empty("No reviewers assigned.")) }
      reviewers += state.reviewers.map(PullRequestIntroLine.Item.reviewer)
    }
    if state.showsLabels {
      labels.append(.heading("LABELS"))
      if state.labels.isEmpty { labels.append(.empty("None yet")) }
      labels += state.labels.map(PullRequestIntroLine.Item.tag)
    }
    return .people(reviewers: reviewers, labels: labels)
  }
}

#if os(macOS)
  struct MacPullRequestSummaryIntro: NativeControlConfiguration {
    let part: PullRequestSummaryIntro
    typealias Coordinator = Void
    typealias Control = PullRequestIntroView
    func makeControl(context: Context) -> PullRequestIntroView { PullRequestIntroView() }
    func refresh(_ view: PullRequestIntroView, context: Context) {
      view.show(part, in: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PullRequestIntroView, context: Context
    )
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(for: width))
    }
  }
#endif

/// Lays out one or two lists, letting the label capsules wrap within their own column.
final class PullRequestIntroView: ActivityPlatformView {
  private var part: PullRequestSummaryIntro?
  private var style: PullRequestIntroLine.Style?
  private var leading: [PullRequestIntroLine] = []
  private var labels: [PullRequestIntroLine] = []
  private var measured: (size: CGSize, frames: [(PullRequestIntroLine, CGRect)])?

  func show(_ next: PullRequestSummaryIntro, in values: NativeViewContext) {
    let style = PullRequestIntroLine.Style(values)
    guard part != next || self.style != style else { return }
    self.style = style
    part = next
    measured = nil
    func update(_ lines: inout [PullRequestIntroLine], with items: [PullRequestIntroLine.Item]) {
      while lines.count > items.count { lines.removeLast().removeFromSuperview() }
      for (index, item) in items.enumerated() {
        if index == lines.count {
          let line = PullRequestIntroLine(frame: .zero)
          addSubview(line)
          lines.append(line)
        }
        lines[index].show(item, style: style)
      }
    }
    switch next {
    case .checks(let note):
      var rows: [PullRequestIntroLine.Item] = [.heading("CHECKS")]
      if let note { rows.append(.note(note)) }
      update(&leading, with: rows)
      update(&labels, with: [])
    case .people(let reviewers, let tags):
      update(&leading, with: reviewers)
      update(&labels, with: tags)
    }
    #if os(macOS)
      setAccessibilityChildren(leading + labels)
      needsLayout = true
    #else
      accessibilityElements = leading + labels
      setNeedsLayout()
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeLines()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeLines()
    }
  #endif

  private func placeLines() {
    guard height(for: bounds.width) > 0, let measured else { return }
    for (line, frame) in measured.frames where line.frame != frame { line.frame = frame }
  }

  func height(for width: CGFloat) -> CGFloat {
    guard width > 0, let style else { return 0 }
    if let measured, measured.size.width == width { return measured.size.height }
    var frames: [(PullRequestIntroLine, CGRect)] = []
    let gap = Theme.Spacing.large
    let both = !leading.isEmpty && !labels.isEmpty
    let sideBySide = both && (leading + labels).allSatisfy { $0.idealWidth * 2 + gap <= width }
    let column = sideBySide ? floor((width - gap) / 2) : width
    func group(_ lines: [PullRequestIntroLine], offsetX: CGFloat, offsetY: CGFloat) -> CGFloat {
      guard !lines.isEmpty else { return offsetY }
      var cursor = FlowLayout.Cursor(width: column, spacing: Theme.Spacing.extraSmall)
      var top = offsetY
      for (index, line) in lines.enumerated() {
        let size = line.size(for: column)
        let offset = line.isTag ? cursor.place(size) : .zero
        let start = offsetX + offset.x
        let frame = CGRect(
          x: style.rtl ? width - start - size.width : start,
          y: top + offset.y, width: size.width, height: size.height)
        frames.append((line, frame))
        if !line.isTag {
          top = frame.maxY + (index + 1 == lines.count ? 0 : Theme.Spacing.small)
        }
      }
      return top + cursor.size.height
    }
    let bottom = group(leading, offsetX: 0, offsetY: 0)
    let labelBottom = group(
      labels, offsetX: sideBySide ? width - column : 0,
      offsetY: both && !sideBySide ? bottom + gap : 0)
    let height = max(bottom, labelBottom)
    measured = (CGSize(width: width, height: height), frames)
    return height
  }
}

// MARK: - PullRequestIntroLine

/// A read-only summary line, read as a single item even when the review status wraps.
final class PullRequestIntroLine: ActivityPlatformView {
  enum Item: Equatable {
    case heading(String)
    case note(String)
    case empty(LocalizedStringResource)
    case reviewer(PullRequestChip)
    case tag(PullRequestChip)
  }

  struct Style: Equatable {
    let activity: PullRequestActivityStyle
    let heading, body, callout: PlatformFont
    let fallback: PlatformColor
    var rtl: Bool { activity.rtl }
    let locale: Locale

    init(_ values: NativeViewContext) {
      heading = values.font(.caption1, weight: .medium)
      body = values.font(.body)
      activity = PullRequestActivityStyle(values)
      callout = values.font(.callout)
      fallback = NativeColor.secondaryText.resolved(in: values)
      locale = values.locale
    }
  }

  private var item: Item?
  private var style: Style?
  private var title = NSAttributedString(string: "")
  private var detail: NSAttributedString?
  private var symbol: ActivityPlatformImage?
  private var wraps = false
  private(set) var isTag = false
  private(set) var idealWidth: CGFloat = 0
  private let gap = Theme.Spacing.small
  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String {
      [title.string, detail?.string].compactMap { $0 }.joined(separator: ", ")
    }
  #else
    private let help = UIToolTipInteraction()
  #endif

  func show(_ item: Item, style: Style) {
    guard self.item != item || self.style != style else { return }
    self.item = item
    self.style = style
    var tint: PlatformColor?
    var hint: String?
    var heading = false
    wraps = false
    symbol = nil
    detail = nil
    let activity = style.activity
    switch item {
    case .heading(let label):
      heading = true
      title = activity.text(label, font: style.heading, color: activity.secondary)
    case .note(let note):
      wraps = true
      title = activity.text(note, font: style.callout, color: activity.secondary, wrap: true)
    case .empty(var message):
      message.locale = style.locale
      wraps = true
      title = activity.text(
        String(localized: message), font: style.callout, color: activity.secondary, wrap: true)
    case .tag(let chip):
      title = activity.text(chip.title, font: style.heading, color: activity.primary)
      tint = chip.color.map { NativeColor(hex: $0) } ?? style.fallback
      hint = chip.detail ?? chip.title
    case .reviewer(let chip):
      symbol = activity.symbol(chip.systemImage ?? "person", color: activity.secondary)
      title = activity.text(chip.title, font: style.body, color: activity.primary)
      detail = chip.detail.map {
        activity.text($0, font: activity.caption, color: activity.secondary, wrap: true)
      }
    }
    isTag = tint != nil
    idealWidth =
      ceil(title.size().width) + markWidth + (isTag ? 2 * gap : 0)
      + (detail.map { ceil($0.size().width) + gap } ?? 0)
    updateAppearance(heading: heading, hint: hint, tint: tint)
  }

  private func updateAppearance(heading: Bool, hint: String?, tint: PlatformColor?) {
    let spoken = [title.string, detail?.string].compactMap { $0 }.joined(separator: ", ")
    #if os(macOS)
      wantsLayer = true
      let surface = layer
      toolTip = hint
      setAccessibilityElement(true)
      setAccessibilityRole(heading ? .init(rawValue: "AXHeading") : .staticText)
      setAccessibilityLabel(spoken)
      needsDisplay = true
    #else
      let surface: CALayer? = layer
      isOpaque = false
      contentMode = .redraw
      if hint != nil && help.view == nil { addInteraction(help) }
      help.defaultToolTip = hint
      isAccessibilityElement = true
      accessibilityTraits = heading ? [.header, .staticText] : .staticText
      accessibilityLabel = spoken
      setNeedsDisplay()
    #endif
    surface?.backgroundColor = tint?.withAlphaComponent(0.18).cgColor
    surface?.borderColor = tint?.withAlphaComponent(0.5).cgColor
    surface?.borderWidth = isTag ? 1 : 0
    surface?.cornerRadius = isTag ? size(for: idealWidth).height / 2 : 0
  }

  private var markWidth: CGFloat { symbol == nil ? 0 : Theme.Control.icon + gap }

  func size(for width: CGFloat) -> CGSize {
    let height = ceil(title.size().height)
    if isTag {
      return CGSize(width: min(width, idealWidth), height: height + 2 * Theme.Spacing.tiny)
    }
    let available = max(1, width - markWidth)
    var total = max(height, symbol == nil ? 0 : Theme.Control.icon)
    if wraps { total = measured(title, width: available) }
    if let detail, idealWidth > width {
      total += Theme.Spacing.tiny + measured(detail, width: available)
    }
    return CGSize(width: width, height: total)
  }

  private func measured(_ value: NSAttributedString, width: CGFloat) -> CGFloat {
    ceil(
      value.boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
      ).height)
  }

  override func draw(_ rect: CGRect) {
    guard let style else { return }
    let width = bounds.width
    func frame(_ start: CGFloat, _ top: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: style.rtl ? width - start - span : start, y: top, width: max(0, span), height: height)
    }
    func draw(_ text: NSAttributedString, in rect: CGRect) {
      text.draw(
        with: rect,
        options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine],
        context: nil)
    }
    if isTag || wraps {
      let text = isTag ? bounds.insetBy(dx: min(width / 2, gap), dy: Theme.Spacing.tiny) : bounds
      draw(title, in: text)
      return
    }
    let height = max(ceil(title.size().height), symbol == nil ? 0 : Theme.Control.icon)
    let icon = Theme.Control.icon
    symbol?.draw(in: frame(0, (height - icon) / 2, icon, icon))
    var available = width - markWidth
    if let detail {
      let size = detail.size()
      let trailing = ceil(size.width)
      let location: CGRect
      if idealWidth <= width {
        available -= trailing + gap
        location = frame(width - trailing, (height - size.height) / 2, trailing, ceil(size.height))
      } else {
        let top = height + Theme.Spacing.tiny
        location = frame(markWidth, top, available, bounds.height - top)
      }
      draw(detail, in: location)
    }
    draw(title, in: frame(markWidth, (height - title.size().height) / 2, available, height))
  }
}
