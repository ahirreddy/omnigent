import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The comment header or event line in a pull request's chronological feed.
struct PullRequestActivity: Equatable {
  enum Mark: Equatable {
    case avatar(String, Double?)
    case symbol(String)
  }
  enum Font: Equatable { case author, text, code }
  struct Part: Equatable {
    let text: String
    var font: Font = .text
  }
  let mark: Mark
  let parts: [Part]
  let date: Date?
  let message: String?
  let link: String?
  let url: URL?
  let fullSHA: String?
  let previousSHA: String?

  init(comment: PullRequestCommentRow, hue: Double?) {
    let author = comment.displayAuthor
    mark = .avatar(author.first.map { String($0).uppercased() } ?? "?", hue)
    parts = [Part(text: author, font: .author)]
    date = comment.date
    message = nil
    url = comment.pageURL
    link = nil
    fullSHA = nil
    previousSHA = nil
  }

  init(event: PullRequestTimelineRow) {
    fullSHA = event.sha
    date = event.date
    message = event.message
    url = event.pageURL
    let current = event.sha.map { String($0.prefix(7)) }
    link = event.pageURL == nil ? nil : current ?? "View event"
    var parts = [Part(text: event.displayAuthor, font: .author)]
    switch event.kind {
    case .commit:
      mark = .symbol("smallcircle.filled.circle")
      parts.append(Part(text: "committed"))
      previousSHA = nil
    case .forcePush(let previous):
      mark = .symbol("arrow.triangle.branch")
      parts.append(Part(text: "force-pushed"))
      if let previous {
        parts.append(Part(text: "from"))
        parts.append(Part(text: String(previous.prefix(7)), font: .code))
      }
      parts.append(Part(text: current == nil ? "the branch" : "to"))
      previousSHA = previous
    }
    if event.pageURL == nil, let current { parts.append(Part(text: current, font: .code)) }
    self.parts = parts
  }

  var isComment: Bool { if case .avatar = mark { true } else { false } }
}

// MARK: - PullRequestActivityFace

/// A single drawing for the noninteractive activity text with a real, focusable provider link.
final class PullRequestActivityFace: ActivityPlatformView {
  struct Content {
    let activity: PullRequestActivity
    let style: PullRequestActivityStyle
    let heading: NSAttributedString
    let age: NSAttributedString
    let message: NSAttributedString
    let actionTitle: NSAttributedString
    let linkWidth: CGFloat
    let symbol: ActivityPlatformImage?
    let avatar: NSAttributedString?
    let tint: PlatformColor

    init(_ activity: PullRequestActivity, style: PullRequestActivityStyle, dateText: String) {
      self.activity = activity
      self.style = style
      heading = style.text(for: activity)
      age = style.text(dateText, font: style.caption, color: style.secondary)
      message = style.text(activity.message ?? "", font: style.caption, color: style.secondary)
      actionTitle = style.text(activity.link ?? "", font: style.code, color: style.link)
      linkWidth = activity.url == nil ? 0 : max(18, ceil(actionTitle.size().width) + 4)
      switch activity.mark {
      case .symbol(let name):
        symbol = style.symbol(name, color: style.secondary)
        tint = style.secondary
        avatar = nil
      case .avatar(let initial, let hue):
        symbol = nil
        tint =
          hue.map { NativeColor(hue: $0 / 360, saturation: 0.55, brightness: 0.62, alpha: 1) }
          ?? style.secondary.withAlphaComponent(0.2)
        avatar = style.text(
          initial, font: .systemFont(ofSize: 10, weight: .semibold),
          color: hue == nil ? style.secondary : .white)
      }
    }

    var lines: [String] {
      (activity.parts.map(\.text) + [activity.link, age.string, activity.message].compactMap { $0 })
        .filter { !$0.isEmpty }
    }
  }

  let linkButton = ActivityPlatformButton()
  private(set) var content: Content?
  private var metrics: PullRequestActivityLayout?
  private var provider = ""
  private var open: (@MainActor (URL) -> Void)?
  #if os(iOS)
    private lazy var descriptionElement = UIAccessibilityElement(accessibilityContainer: self)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(linkButton)
    #if os(macOS)
      linkButton.isBordered = false
      linkButton.target = self
      linkButton.action = #selector(openLink)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    #else
      isOpaque = false
      isAccessibilityElement = false
      descriptionElement.accessibilityTraits = .staticText
      linkButton.addTarget(self, action: #selector(openLink), for: .touchUpInside)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ activity: PullRequestActivity, provider: String, style: PullRequestActivityStyle,
    open: (@MainActor (URL) -> Void)?
  ) {
    self.open = open
    let dateText = activity.date.map { Theme.relativeDate($0, now: .now) } ?? ""
    guard
      content?.activity != activity || content?.style != style || content?.age.string != dateText
        || self.provider != provider
    else { return }
    let content = Content(activity, style: style, dateText: dateText)
    self.content = content
    self.provider = provider
    self.metrics = nil
    let external =
      activity.isComment && activity.url != nil
      ? style.symbol("arrow.up.right.square", color: style.link) : nil
    linkButton.isHidden = activity.url == nil
    let actionName = "Open on \(provider)"
    let label = content.lines.joined(separator: ", ")
    #if os(macOS)
      linkButton.attributedTitle = content.actionTitle
      linkButton.image = external
      linkButton.imagePosition = external == nil ? .noImage : .imageOnly
      linkButton.toolTip = actionName
      linkButton.setAccessibilityLabel(
        [activity.link, actionName].compactMap { $0 }.joined(separator: ", "))
      setAccessibilityLabel(label)
      let help = [
        activity.previousSHA, activity.fullSHA,
        activity.date?.formatted(date: .abbreviated, time: .shortened), activity.message,
      ].compactMap { $0 }
      toolTip = help.joined(separator: "\n")
      needsDisplay = true
      needsLayout = true
    #else
      linkButton.setAttributedTitle(content.actionTitle, for: .normal)
      linkButton.setImage(external, for: .normal)
      linkButton.accessibilityLabel = [activity.link, actionName].compactMap { $0 }.joined(
        separator: ", ")
      descriptionElement.accessibilityLabel = label
      accessibilityElements =
        activity.url == nil ? [descriptionElement] : [descriptionElement, linkButton]
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func openLink() {
    guard let url = content?.activity.url else { return }
    open?(url)
  }

  func layout(for width: CGFloat) -> PullRequestActivityLayout? {
    guard let content else { return nil }
    if let metrics, metrics.size.width == width { return metrics }
    let metrics = PullRequestActivityLayout(width: max(1, width), content: content)
    self.metrics = metrics
    return metrics
  }

  #if os(macOS)
    @objc var drawnText: String { content?.lines.joined(separator: "\n") ?? "" }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      linkButton.frame = layout(for: bounds.width)?.action ?? .zero
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      linkButton.frame = layout(for: bounds.width)?.action ?? .zero
      descriptionElement.accessibilityFrameInContainerSpace = bounds
    }
  #endif

  override func draw(_ rect: CGRect) {
    guard let content, let layout = layout(for: bounds.width) else { return }
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    let mark = CGRect(
      x: layout.mark.minX, y: layout.mark.midY - layout.mark.width / 2, width: layout.mark.width,
      height: layout.mark.width)
    if let symbol = content.symbol {
      symbol.draw(in: mark.insetBy(dx: 1, dy: 1))
    } else if let avatar = content.avatar {
      context?.setFillColor(content.tint.cgColor)
      context?.fillEllipse(in: mark)
      let size = avatar.size()
      avatar.draw(at: CGPoint(x: mark.midX - size.width / 2, y: mark.midY - size.height / 2))
    }
    content.heading.draw(
      with: layout.heading,
      options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    content.age.draw(in: layout.age)
    content.message.draw(in: layout.message)
  }
}

// MARK: - PullRequestActivityFeed

/// Both platforms resolve comment tools only when the list needs a visible row.
struct PullRequestActivityFeed {
  enum Row: Identifiable {
    case notes
    case entry(PullRequestFeedEntry)

    var id: String {
      switch self {
      case .notes: "notes"
      case .entry(let item): item.id
      }
    }

    var event: PullRequestTimelineRow? {
      if case .entry(.event(let event)) = self { event } else { nil }
    }
  }

  let pullRequestURL: String
  let rows: [Row]
  let provider: String
  let open: (@MainActor (URL) -> Void)?
  private let hues: [String: Double]
  let notes: NativeView
  private let tools: (@MainActor (String) -> NativeView?)?

  init(view: PullRequestCommentsView, in context: NativeViewContext = .init()) {
    pullRequestURL = view.state.url
    let entries = view.state.feed
    let hasNotes = entries.isEmpty || view.state.timelinePartial || view.state.commentsPartial
    rows = (hasNotes ? [.notes] : []) + entries.map(Row.entry)
    hues = PullRequestAuthorAvatar.hues(view.state.comments.map(\.displayAuthor))
    notes = view.notes(in: context)
    provider = view.state.providerName
    open = view.open
    tools = view.extras.commentTools
  }

  func commentCard(for row: Row) -> PullRequestCommentCard? {
    guard case .entry(.comment(let comment)) = row else { return nil }
    return PullRequestCommentCard(
      comment: comment, providerName: provider, hue: hues[comment.displayAuthor.lowercased()],
      open: open, tools: tools?(comment.id))
  }
}

// MARK: - PullRequestActivityLayout

/// Measures the same rectangles the native surface draws and uses to hit-test the provider link.
struct PullRequestActivityLayout {
  let mark: CGRect
  let heading: CGRect
  let action: CGRect
  let age: CGRect
  let message: CGRect
  let size: CGSize

  init(width: CGFloat, content: PullRequestActivityFace.Content) {
    let gap = Theme.Spacing.extraSmall
    let markWidth: CGFloat = content.activity.isComment ? 18 : 16
    let start = markWidth + Theme.Spacing.small
    let available = max(1, width - start)
    let headingWidth = ceil(content.heading.size().width)
    let dateWidth = ceil(content.age.size().width)
    let linkWidth = min(available, content.linkWidth)
    let hasLink = linkWidth > 0
    let linkGap = hasLink ? gap : 0
    let dateGap = dateWidth > 0 ? Theme.Spacing.small : 0
    let single = headingWidth + linkWidth + linkGap + dateWidth + dateGap <= available
    let linkTrailing = content.activity.isComment || !single
    let separateLink =
      !content.activity.isComment && hasLink
      && available - linkWidth - linkGap < min(headingWidth, content.style.caption.pointSize * 6)
    let headSpace = max(
      1, available - (separateLink ? 0 : linkWidth + linkGap) - (single ? dateWidth + dateGap : 0))
    let headWidth = min(headSpace, headingWidth)
    let wrapped = content.heading.boundingRect(
      with: CGSize(width: headWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    let base = ceil(max(content.heading.size().height, content.age.size().height, markWidth))
    let height = max(base, content.activity.isComment ? base : ceil(wrapped.height))
    func frame(_ leading: CGFloat, _ top: CGFloat, _ widthOfPart: CGFloat, _ heightOfPart: CGFloat)
      -> CGRect
    {
      CGRect(
        x: content.style.rtl ? width - leading - widthOfPart : leading, y: top, width: widthOfPart,
        height: heightOfPart)
    }
    mark = frame(0, 0, markWidth, base)
    heading = frame(start, 0, headWidth, height)
    let linkX = linkTrailing ? width - linkWidth : start + headWidth + linkGap
    action = frame(separateLink ? start : linkX, separateLink ? height + gap : 0, linkWidth, base)
    let headerBottom = max(height, action.maxY)
    let dateOnNewLine = !single && dateWidth > 0
    let dateX =
      content.activity.isComment ? start + headWidth + gap : width - min(dateWidth, available)
    age = frame(
      dateOnNewLine ? start : dateX, dateOnNewLine ? headerBottom + gap : 0,
      min(dateWidth, available),
      dateWidth == 0 ? 0 : base)
    let bottom = max(headerBottom, age.maxY)
    let messageHeight = content.message.length == 0 ? 0 : ceil(content.message.size().height)
    message = frame(
      start, bottom + (messageHeight > 0 ? Theme.Spacing.tiny : 0), available, messageHeight)
    size = CGSize(width: width, height: message.maxY)
  }
}

// MARK: - PullRequestActivityStyle

#if os(macOS)
  typealias ActivityPlatformView = NSView
  typealias ActivityPlatformImage = NSImage
  typealias ActivityPlatformButton = NSButton
#else
  typealias ActivityPlatformView = UIView
  typealias ActivityPlatformImage = UIImage
  typealias ActivityPlatformButton = UIButton
#endif

struct PullRequestActivityStyle: Equatable {
  let caption: PlatformFont
  let author: PlatformFont
  let commentAuthor: PlatformFont
  let code: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let link: PlatformColor
  let rtl: Bool

  init(_ environment: NativeViewContext) {
    #if os(macOS)
      caption = .preferredFont(forTextStyle: .caption1)
      let callout = PlatformFont.preferredFont(forTextStyle: .callout)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let callout = PlatformFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
    #endif
    author = .systemFont(ofSize: caption.pointSize, weight: .medium)
    commentAuthor = .systemFont(ofSize: callout.pointSize, weight: .semibold)
    code = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
    primary = ThemeColor.primary.resolve(in: environment)
    secondary = ThemeColor.secondary.resolve(in: environment)
    link = ThemeColor.link.resolve(in: environment)
    rtl = environment.layoutDirection == .rightToLeft
  }

  func text(_ string: String, font: PlatformFont, color: PlatformColor, wrap: Bool = false)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = rtl ? .right : .left
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
    return NSAttributedString(
      string: string,
      attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func text(for activity: PullRequestActivity) -> NSAttributedString {
    let line = NSMutableAttributedString(string: "")
    for part in activity.parts {
      let font: PlatformFont
      switch part.font {
      case .text: font = caption
      case .author: font = activity.isComment ? commentAuthor : author
      case .code: font = code
      }
      if line.length > 0 { line.append(text(" ", font: caption, color: secondary)) }
      line.append(
        text(
          part.text, font: font, color: part.font == .author ? primary : secondary,
          wrap: !activity.isComment))
    }
    return line
  }

  func symbol(_ name: String, color: PlatformColor) -> ActivityPlatformImage? {
    #if os(macOS)
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
        .init(paletteColors: [color]))
    #else
      UIImage(systemName: name)?.withTintColor(color, renderingMode: .alwaysOriginal)
    #endif
  }
}

// MARK: - PullRequestActivityView

#if os(macOS)
  typealias PullRequestActivityRepresentable = NativeControlConfiguration
#else
  typealias PullRequestActivityRepresentable = NativeControlConfiguration
#endif

struct PullRequestActivityView: PullRequestActivityRepresentable {
  let activity: PullRequestActivity
  let provider: String
  let open: (@MainActor (URL) -> Void)?

  #if os(macOS)
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: nsView)
    }

    typealias Coordinator = Void
    typealias Control = PullRequestActivityFace
    func makeControl(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func refresh(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #else
    func measure(
      _ proposal: ControlSizeLimit, control uiView: PullRequestActivityFace, context: Context
    ) -> CGSize? {
      fittedSize(proposal, view: uiView)
    }

    typealias Coordinator = Void
    typealias Control = PullRequestActivityFace
    func makeControl(context: Context) -> PullRequestActivityFace {
      PullRequestActivityFace(frame: .zero)
    }
    func refresh(_ view: PullRequestActivityFace, context: Context) {
      view.show(activity, provider: provider, style: .init(context.environment), open: open)
    }
  #endif

  private func fittedSize(_ proposal: ControlSizeLimit, view: PullRequestActivityFace)
    -> CGSize?
  {
    guard let content = view.content else { return nil }
    let ideal =
      content.heading.size().width + content.age.size().width + content.linkWidth + 4
      * Theme.Spacing.medium
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ceil(ideal)
    return view.layout(for: width)?.size
  }
}
