import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PullRequestActivity: Equatable {
  enum Mark: Equatable {
    case avatar(String, Double?)
    case symbol(String)
  }
  enum Font: Equatable {
    case author
    case text
    case code
  }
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
    (date, message, url, link, fullSHA, previousSHA) = (
      comment.date, nil, comment.pageURL, nil, nil, nil
    )
  }

  init(event: PullRequestTimelineRow) {
    (fullSHA, date, message, url) = (event.sha, event.date, event.message, event.pageURL)
    let current = event.sha.map { String($0.prefix(7)) }
    link = event.pageURL == nil ? nil : current ?? "View event"
    var parts = [Part(text: event.displayAuthor, font: .author)]
    switch event.kind {
    case .commit:
      (mark, previousSHA) = (.symbol("smallcircle.filled.circle"), nil)
      parts.append(Part(text: "committed"))
    case .forcePush(let previous):
      (mark, previousSHA) = (.symbol("arrow.triangle.branch"), previous)
      parts.append(Part(text: "force-pushed"))
      if let previous {
        parts += [Part(text: "from"), Part(text: String(previous.prefix(7)), font: .code)]
      }
      parts.append(Part(text: current == nil ? "the branch" : "to"))
    }
    if event.pageURL == nil, let current { parts.append(Part(text: current, font: .code)) }
    self.parts = parts
  }

  var isComment: Bool { if case .avatar = mark { true } else { false } }
}

final class PullRequestActivityFace: NativeLayoutView {
  let linkButton = ContentButton(frame: .zero)
  private let avatar = NativeLabel(lines: 1)
  private let symbol = NativeIcon()
  private let avatarBox: NativeView
  private let symbolBox: NativeView
  private let heading = NativeLabel(lines: 0)
  private let age = NativeLabel(lines: 1)
  private let message = NativeLabel(lines: 1)
  private let outer = prRow(alignment: .start)
  private var activity: PullRequestActivity?
  private var style: PullRequestActivityStyle?
  private var dateText = ""
  private var provider = ""
  private var open: (@MainActor (URL) -> Void)?

  override init(frame: CGRect) {
    avatarBox = SizedContent(avatar, width: 18, height: 18)
    symbolBox = SizedContent(symbol, width: 16, height: 16)
    super.init(frame: frame)
    avatar.align(.center)
    linkButton.configurePlainPress(target: self, action: #selector(openLink))
    let header = prRow(spacing: Theme.Spacing.extraSmall)
    header.append(heading, share: 1)
    header.append(linkButton)
    header.append(age)
    let body = NativeStack(spacing: Theme.Spacing.tiny, views: [header, message])
    outer.append(avatarBox)
    outer.append(symbolBox)
    outer.append(body, share: 1)
    addSubview(outer)
  }

  @objc var drawnText: String {
    guard let activity else { return "" }
    let tail = [activity.link, dateText, activity.message].compactMap { $0 }
    return (activity.parts.map(\.text) + tail).filter { !$0.isEmpty }.joined(separator: "\n")
  }

  func show(
    _ activity: PullRequestActivity, provider: String, style: PullRequestActivityStyle,
    open: (@MainActor (URL) -> Void)?
  ) {
    self.open = open
    let nextDate = activity.date.map { Theme.relativeDate($0, now: .now) } ?? ""
    guard
      self.activity != activity || self.style != style || dateText != nextDate
        || self.provider != provider
    else { return }
    (self.activity, self.style, dateText, self.provider) = (activity, style, nextDate, provider)
    switch activity.mark {
    case .symbol(let name):
      (avatarBox.isHidden, symbolBox.isHidden) = (true, false)
      symbol.show(symbol: name, pointSize: style.caption.pointSize, tintColor: style.secondary)
    case .avatar(let initial, let hue):
      (avatarBox.isHidden, symbolBox.isHidden) = (false, true)
      let tint =
        hue.map { NativeColor(hue: $0 / 360, saturation: 0.55, brightness: 0.62, alpha: 1) }
        ?? style.secondary.withAlphaComponent(0.2)
      avatar.attributedText = style.text(
        initial, font: .systemFont(ofSize: 10, weight: .semibold),
        color: hue == nil ? style.secondary : .white)
      avatar.setSurface(background: tint, cornerRadius: 9)
    }
    heading.maximumNumberOfLines = activity.isComment ? 1 : 0
    heading.attributedText = style.text(for: activity)
    (age.attributedText, age.isHidden) = (
      style.text(nextDate, font: style.caption, color: style.secondary), nextDate.isEmpty
    )
    let note = activity.message ?? ""
    (message.attributedText, message.isHidden) = (
      style.text(note, font: style.caption, color: style.secondary), note.isEmpty
    )
    let external =
      activity.isComment && activity.url != nil
      ? style.symbol("arrow.up.right.square", color: style.link) : nil
    linkButton.isHidden = activity.url == nil
    linkButton.setAttributedLabel(
      style.text(activity.link ?? "", font: style.code, color: style.link))
    linkButton.setButtonImage(external)
    linkButton.setImageOnly(external != nil)
    let actionName = "Open on \(provider)"
    linkButton.setToolTip(actionName)
    linkButton.configureAccessibility(
      label: [activity.link, actionName].compactMap { $0 }.joined(separator: ", "))
    setToolTip(
      [
        activity.previousSHA, activity.fullSHA,
        activity.date?.formatted(date: .abbreviated, time: .shortened), activity.message,
      ].compactMap { $0 }.joined(separator: "\n"))
    invalidateMeasurement()
  }

  @objc private func openLink() { if let url = activity?.url { open?(url) } }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    outer.preferredSize(in: limit)
  }
}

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
    (provider, open, tools) = (view.state.providerName, view.open, view.extras.commentTools)
  }

  func commentCard(for row: Row) -> PullRequestCommentCard? {
    guard case .entry(.comment(let comment)) = row else { return nil }
    return PullRequestCommentCard(
      comment: comment, providerName: provider, hue: hues[comment.displayAuthor.lowercased()],
      open: open, tools: tools?(comment.id))
  }
}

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
    caption = environment.font(.caption1)
    author = .systemFont(ofSize: caption.pointSize, weight: .medium)
    commentAuthor = .systemFont(ofSize: environment.font(.callout).pointSize, weight: .semibold)
    code = .monospaced(size: caption.pointSize)
    primary = ThemeColor.primary.resolve(in: environment)
    secondary = ThemeColor.secondary.resolve(in: environment)
    link = ThemeColor.link.resolve(in: environment)
    rtl = environment.isRightToLeft
  }

  func text(_ string: String, font: PlatformFont, color: PlatformColor, wrap: Bool = false)
    -> NSAttributedString
  { prText(string, font: font, color: color, paragraph: prParagraph(rtl: rtl, wrap: wrap)) }

  func text(for activity: PullRequestActivity) -> NSAttributedString {
    let line = NSMutableAttributedString(string: "")
    for part in activity.parts {
      let font: PlatformFont =
        switch part.font {
        case .text: caption
        case .author: activity.isComment ? commentAuthor : author
        case .code: code
        }
      if line.length > 0 { line.append(text(" ", font: caption, color: secondary)) }
      line.append(
        text(
          part.text, font: font, color: part.font == .author ? primary : secondary,
          wrap: !activity.isComment))
    }
    return line
  }

  func symbol(_ name: String, color: PlatformColor) -> NativeImage? {
    NativeImage.symbol(name, pointSize: caption.pointSize, tint: color)
  }
}
