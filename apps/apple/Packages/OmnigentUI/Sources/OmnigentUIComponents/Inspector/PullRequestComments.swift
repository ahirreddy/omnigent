import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

#if os(macOS)
  private typealias ActivityList = MacPullRequestActivityList
#else
  private typealias ActivityList = MobilePullRequestActivityList
#endif

/// The Comments tab: the PR's conversation comments with its commits and force pushes in one
/// chronological feed, as the web's `PullRequestCommentsTab`, and a field that posts a comment.
struct PullRequestCommentsView {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  /// The comment being written, kept by the detail view across tab switches; without it the
  /// view keeps its own.
  var keptDraft: NativeValue<String>?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = RequestCommentsContent(frame: .zero)
    update(content, in: context)
    return content
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommentsContent)?.show(self, in: context)
  }

  func notes(in context: NativeViewContext) -> NativeView {
    let notes = NativeStack(spacing: Theme.Spacing.extraSmall)
    func label(_ text: String) -> NativeView {
      contentLabel(text, font: context.font(.callout), color: .secondaryText)
    }
    if state.commentsPartial { notes.append(label("Some comments are unavailable.")) }
    if state.timelinePartial {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      row.append(label("Some commit and push history is unavailable."), share: 1)
      if let url = URL(string: state.url) {
        row.append(ContentAction("View on \(state.providerName)", in: context) { open?(url) })
      }
      notes.append(row)
    }
    if state.comments.isEmpty && state.timeline.isEmpty && !state.commentsPartial
      && !state.timelinePartial
    {
      notes.append(label("No comments yet."))
    }
    return notes
  }
}

private final class RequestCommentsContent: NativeLayoutView {
  @Observable fileprivate final class Draft { var text = "" }

  private let feed = NativeSlot(frame: .zero)
  private let field = NativeSlot(frame: .zero)
  private let divider = contentDivider()
  private let draft = Draft()
  private let observation = NativeObservation()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack()
    column.append(feed, share: 1)
    column.append(divider)
    column.append(field)
    addSubview(column)
  }

  func show(_ source: PullRequestCommentsView, in context: NativeViewContext) {
    let list = ActivityList(feed: PullRequestActivityFeed(view: source, in: context))
    if let view = feed.content as? BoundControl<ActivityList> {
      view.apply(list, in: context)
    } else {
      feed.content = list.makeView(in: context)
    }
    guard source.state.canComment, let post = source.extras.actions.comment else {
      observation.cancel()
      field.content = nil
      divider.isHidden = true
      return
    }
    divider.isHidden = false
    let text =
      source.keptDraft
      ?? NativeValue(get: { [draft] in draft.text }, set: { [draft] in draft.text = $0 })
    observation.bind {
      text.value
    } update: { [weak self] value in
      guard let self else { return }
      let form = PullRequestCommentField(
        prompt: "Leave a comment…", text: value, isBusy: source.extras.isBusy,
        problem: source.extras.actions.commentProblem?(value),
        destination: .provider(
          account: source.state.account, providerName: source.state.providerName),
        setText: { text.value = $0 },
        post: {
          let body = text.value
          guard source.extras.actions.commentProblem?(body) == nil else { return }
          post(body) { posted in
            if posted, text.value == body { text.value = "" }
          }
        },
        postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment", postsOnCommandReturn: true
      )
      if let view = self.field.content {
        form.update(view, in: context)
      } else {
        self.field.content = form.makeView(in: context)
      }
    }
  }
}

struct PullRequestCommentCard {
  let comment: PullRequestCommentRow
  let providerName: String
  let hue: Double?
  let open: (@MainActor (URL) -> Void)?
  var tools: NativeView?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let row = NativeStack(spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small))
    row.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
    row.append(
      PullRequestActivityView(
        activity: .init(comment: comment, hue: hue),
        provider: providerName, open: open
      ).makeView(in: context))
    row.append(MarkdownView(comment.body).makeView(in: context))
    if let tools { row.append(tools) }
    return row
  }
}

enum PullRequestAuthorAvatar {
  /// Each author's hue in degrees, by lowercased name: evenly spaced, authors sorted by their
  /// reversed names so shared suffixes sit together, as the web's `pullRequestAuthorHues`.
  static func hues(_ authors: [String]) -> [String: Double] {
    let names = Set(authors.lazy.map { $0.lowercased() })
    let sorted = names.map { (author: $0, reversed: String($0.reversed())) }
      .sorted { $0.reversed < $1.reversed }
    return Dictionary(
      uniqueKeysWithValues: sorted.enumerated().map { index, entry in
        (entry.author, Double(index) * 360 / Double(sorted.count))
      })
  }
}

// MARK: - PullRequestCommentView

/// The shared comment row. The native activity face and selectable prose share one measurement pass.
final class PullRequestCommentView: ActivityPlatformView {
  private let environment = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private let face = PullRequestActivityFace(frame: .zero)
  private lazy var prose = TranscriptSecondaryProse(
    environment: environment, usesSecondaryColor: false
  ) { [weak self] in self?.palette }
  private var id: String?
  private var body: String?
  private var measuredWidth: CGFloat?
  private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  #if os(macOS)
    private var blockStyle: TranscriptTableTextStyle?
    private var blocks: MacSentMessageBody?
    var readsBlockEnvironment: Bool { blockStyle != nil }
    var heightChanged: (() -> Void)?
    override var isFlipped: Bool { true }
  #endif
  private let supplementary = NativeSlot(frame: .zero)

  init(in parent: ActivityPlatformView) {
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      let vertical: CGFloat = 0
    #else
      shouldGroupAccessibilityChildren = true
      let vertical = Theme.Spacing.extraSmall
    #endif
    translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(self)
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      topAnchor.constraint(equalTo: parent.topAnchor, constant: vertical),
      bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -vertical),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ row: PullRequestActivityFeed.Row, feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    display(
      (row.id, feed.commentCard(for: row)), feed: feed, style: style, values: values,
      cellWidth: cellWidth)
  }

  func display(
    _ content: (id: String, card: PullRequestCommentCard?), feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    let (id, card) = content
    if self.id != id { closeBody() }
    self.id = id
    measuredWidth = cellWidth
    environment.values = values
    if let card, values.markdownOutputRendering == .rich {
      updatePalette(values)
      body = card.comment.body
      face.show(
        .init(comment: card.comment, hue: card.hue), provider: feed.provider, style: style,
        open: feed.open)
      if !subviews.contains(face) { addSubview(face) }
      if let bottom = place(cellWidth: cellWidth) {
        surface(values)
        setSupplementary(card.tools, top: bottom, inset: Theme.Spacing.small)
        return
      }
    }
    body = nil
    closeBody()
    face.removeFromSuperview()
    surface(nil)
    setSupplementary(card?.makeView(in: values) ?? feed.notes, top: 0, inset: 0)
  }

  func measure(_ cellWidth: CGFloat) {
    guard measuredWidth != cellWidth else { return }
    if body == nil {
      measuredWidth = cellWidth
      updateHeight(0, inset: 0)
      return
    }
    guard let bottom = place(cellWidth: cellWidth) else { return }
    updateHeight(bottom, inset: Theme.Spacing.small)
  }

  private func place(cellWidth: CGFloat) -> CGFloat? {
    guard let body else { return nil }
    let inset = Theme.Spacing.small
    let width = max(1, cellWidth - 2 * (Theme.Spacing.medium + inset))
    guard let layout = face.layout(for: width) else { return nil }
    face.frame = CGRect(origin: CGPoint(x: inset, y: inset), size: layout.size)
    let origin = CGPoint(x: inset, y: face.frame.maxY + Theme.Spacing.extraSmall)
    measuredWidth = cellWidth
    if let height = prose.show(body, streaming: false, in: self, at: origin, width: width) {
      #if os(macOS)
        closeBlocks()
        blockStyle = nil
      #endif
      return origin.y + height
    }
    #if os(macOS)
      return placeBlocks(body, at: origin, width: width)
    #else
      return nil
    #endif
  }

  private func closeBody() {
    prose.close()
    #if os(macOS)
      closeBlocks()
    #endif
  }

  private func updatePalette(_ values: NativeViewContext) {
    var reading = values
    var bodySize = CGFloat(values.transcriptAppearance.chatFontSize)
    #if os(iOS)
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      bodySize *=
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100
    #endif
    reading.typeRamp = TypeRamp(body: bodySize, usesCompactLeading: values.hasDeviceHinge)
    let style = MessageTextStyle(environment: reading, code: MessageCodeFont())
    if palette?.style != style { palette = MessageTextPalette(style) }
  }

  private func surface(_ values: NativeViewContext?) {
    #if os(macOS)
      guard let surface = layer else { return }
    #else
      let surface = layer
    #endif
    surface.cornerCurve = .continuous
    surface.cornerRadius = Theme.Radius.small
    surface.borderColor = values.map { ThemeColor.border.resolve(in: $0).cgColor }
    surface.borderWidth = values.map { $0.colorSchemeContrast == .increased ? 1.5 : 0.5 } ?? 0
    surface.backgroundColor = values.map {
      ThemeColor.surface.resolve(in: $0).cgColor
    }
  }

  private func setSupplementary(_ content: NativeView?, top: CGFloat, inset: CGFloat) {
    supplementary.sizeDidChange = nil
    supplementary.content = content
    if content != nil {
      if !subviews.contains(supplementary) { addSubview(supplementary) }
    } else {
      supplementary.removeFromSuperview()
    }
    updateHeight(top, inset: inset)
  }

  private func updateHeight(_ bottom: CGFloat, inset: CGFloat) {
    var height = bottom + inset
    if supplementary.content != nil, let measuredWidth {
      let width = max(1, measuredWidth - 2 * (Theme.Spacing.medium + inset))
      let top = bottom + (inset == 0 ? 0 : Theme.Spacing.extraSmall)
      let rows = ceil(supplementary.preferredSize(in: .init(width: width)).height)
      supplementary.place(in: CGRect(x: inset, y: top, width: width, height: rows))
      height = top + rows + inset
      supplementary.sizeDidChange = { [weak self] in
        guard let self else { return }
        let previous = self.measuredHeight.constant
        self.updateHeight(bottom, inset: inset)
        guard previous != self.measuredHeight.constant else { return }
        #if os(macOS)
          self.heightChanged?()
        #else
          self.invalidateIntrinsicContentSize()
        #endif
      }
    }
    if measuredHeight.constant != height { measuredHeight.constant = height }
    if !measuredHeight.isActive { measuredHeight.isActive = true }
  }
}

#if os(macOS)
  extension PullRequestCommentView {
    /// Keep the author and provider tools in place around selectable code, quotes and grids.
    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      let style = blockStyle ?? TranscriptTableTextStyle(environment: environment)
      blockStyle = style
      style.refresh()
      guard let split = MacSentMessageBody.split(for: source, style: style),
        !split.pieces.isEmpty
      else { return nil }
      let view = blocks ?? MacSentMessageBody(frame: .zero)
      if blocks == nil {
        blocks = view
        view.sizeChanged = { [weak self] in self?.resizeBlocks() }
        addSubview(view)
      }
      view.show(source, pieces: split.pieces, style: style, width: width)
      let size = CGSize(width: width, height: view.fit(width: width))
      view.frame = CGRect(origin: origin, size: size)
      return view.frame.maxY
    }

    private func resizeBlocks() {
      guard let blocks else { return }
      let height = blocks.fit(width: blocks.frame.width)
      guard height != blocks.frame.height else { return }
      blocks.frame.size.height = height
      updateHeight(blocks.frame.maxY, inset: Theme.Spacing.small)
      heightChanged?()
    }

    private func closeBlocks() {
      blocks?.close()
      blocks?.removeFromSuperview()
      blocks = nil
    }
  }
#endif

// MARK: - PullRequestCommentField

/// Where a comment goes, for the line beside its button (the web's `PullRequestCommentForm`).
nonisolated enum PullRequestCommentDestination: Hashable, Sendable {
  /// The provider, posted as the host's account; `nil` when the host doesn't name it.
  case provider(account: String?, providerName: String)
  /// A new review conversation on the provider.
  case newThread(account: String?, providerName: String)
  /// A local comment for the agent, which posts as no account.
  case agent

  /// "Comment as ann", "@ann" on a new conversation, or the host's account unnamed.
  var line: String? {
    switch self {
    case .provider(let account?, _): "Comment as \(account)"
    case .newThread(let account?, _): "@\(account)"
    case .provider(nil, let name), .newThread(nil, let name): "Host\u{2019}s \(name) account"
    case .agent: nil
    }
  }
}

/// A comment being written, as the web's form has it: Write and Preview, why it can't post, the
/// account it posts as, then Cancel and the post button.
struct PullRequestCommentField {
  let prompt: String
  let text: String
  let isBusy: Bool
  let problem: String?
  let destination: PullRequestCommentDestination
  let setText: @MainActor (String) -> Void
  let post: (@MainActor () -> Void)?
  let postTitle: String
  var cancel: (@MainActor () -> Void)?
  var stageTitle = "Add to review"
  var stage: (@MainActor () -> Void)?
  var lineLimit = 1...8
  /// The field's accessibility identifier.
  var identifier: String?
  /// Command-Return posts; one field per window may take it.
  var postsOnCommandReturn = false

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = RequestCommentEditor(frame: .zero)
    update(content, in: context)
    return content
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommentEditor)?.show(self, in: context)
  }
}

private final class RequestCommentEditor: NativeSlot {
  @Observable fileprivate final class Buffer {
    var text = ""
    var preview = 0
  }

  private let buffer = Buffer()
  private var model: PullRequestCommentField?
  private var context = NativeViewContext()
  private let input = NativeSlot(frame: .zero)
  private let warning = NativeSlot(frame: .zero)
  private let controls = NativeSlot(frame: .zero)
  private var editor: PullRequestMarkdownField?

  func show(_ next: PullRequestCommentField, in context: NativeViewContext) {
    self.model = next
    self.context = context
    buffer.text = next.text
    if content == nil {
      let choice = NativeValue(
        get: { [buffer] in buffer.preview },
        set: { [weak self] index in
          self?.buffer.preview = index
          self?.showInput()
        })
      let selector = ContentSegments(
        "Comment view", labels: ["Write", "Preview"], selection: choice, in: context)
      let line = NativeStack(.horizontal, views: [selector])
      line.appendSpace()
      content = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
        views: [line, input, warning, controls])
    }
    showInput()
    updateControls()
  }

  private func showInput() {
    guard let model else { return }
    if buffer.preview == 1 {
      let preview = NativeStack(insets: .init(Theme.Spacing.small))
      preview.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
      if blank {
        preview.append(
          contentLabel("Nothing to preview.", font: context.font(.body), color: .secondaryText))
      } else {
        preview.append(
          NativeScrollPane(
            content: MarkdownView(buffer.text).makeView(in: context), maximumHeight: 220))
      }
      input.content = preview.named("pr-comment-preview")
      return
    }
    let text = NativeValue(
      get: { [buffer] in buffer.text },
      set: { [weak self] value in
        guard let self else { return }
        self.buffer.text = value
        self.model?.setText(value)
        self.updateControls()
      })
    if let editor {
      editor.update(text: text, in: context)
    } else {
      editor = PullRequestMarkdownField(
        model.prompt, text: text, lines: model.lineLimit, in: context)
    }
    editor?.editor.setEditable(context.isEnabled && !model.isBusy)
    editor?.editor.identify(model.identifier)
    input.content = editor
  }

  private var blank: Bool { buffer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private var canPost: Bool {
    guard let model, !model.isBusy, context.isEnabled else { return false }
    return !blank && model.problem == nil
  }

  private func updateControls() {
    guard let model else { return }
    warning.isHidden = model.problem == nil
    warning.content = model.problem.map {
      contentLabel($0, font: context.font(.caption1), color: Theme.failure.resolve(in: context))
        .named("pr-comment-problem")
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let destination = model.destination.line {
      let label = contentLabel(
        destination, font: context.font(.caption1), color: .secondaryText, lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(destination)
      row.append(label, share: 1)
    } else {
      row.appendSpace()
    }
    if let cancel = model.cancel {
      let button = ContentAction("Cancel", in: context, action: cancel)
      button.isEnabled = context.isEnabled && !model.isBusy
      row.append(button)
    }
    if let stage = model.stage {
      let button = ContentAction(model.stageTitle, in: context, action: stage)
      button.isEnabled = canPost
      row.append(button)
    }
    if let post = model.post {
      let button = ContentAction(model.postTitle, in: context, action: post)
      button.isEnabled = canPost
      #if os(macOS)
        button.isBordered = true
        button.bezelStyle = .push
        if model.postsOnCommandReturn {
          button.keyEquivalent = "\r"
          button.keyEquivalentModifierMask = [.command]
        }
      #else
        button.configuration = .filled()
        button.configuration?.title = model.postTitle
      #endif
      row.append(button)
    }
    controls.content = row
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      guard let model, model.postsOnCommandReturn, model.post != nil, canPost else { return [] }
      return [
        UIKeyCommand(
          title: model.postTitle, action: #selector(post), input: "\r", modifierFlags: .command)
      ]
    }

    @objc private func post() {
      if canPost { model?.post?() }
    }
  #endif
}

// MARK: - PullRequestSuggestionView

/// A review comment's body in parts: Markdown, and the ```` ```suggestion ```` blocks that
/// replace the lines the conversation is on.
nonisolated enum PullRequestReviewBodyPart: Hashable, Sendable {
  /// Markdown between suggestions.
  case markdown(String)
  /// A suggested replacement, without its fence.
  case suggestion(String)

  /// An open code fence: its character, its length, and whether it holds a suggestion.
  private struct Fence {
    let fence: Character
    let length: Int
    let suggestion: Bool
  }

  /// `body` split at its top-level suggestion fences (backticks or tildes, up to three spaces
  /// in); other fenced code, suggestions inside it included, stays Markdown.
  static func split(_ body: String) -> [Self] {
    var parts: [Self] = []
    var markdown: [Substring] = []
    var open: Fence?
    var replacement: [Substring] = []
    func flushMarkdown() {
      let text = markdown.joined(separator: "\n")
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        parts.append(.markdown(text))
      }
      markdown = []
    }
    for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = raw.hasSuffix("\r") ? raw.dropLast() : raw
      if let fence = open {
        if closes(line, fence: fence.fence, length: fence.length) {
          open = nil
          if fence.suggestion {
            parts.append(.suggestion(replacement.joined(separator: "\n")))
            replacement = []
          } else {
            markdown.append(raw)
          }
        } else if fence.suggestion {
          replacement.append(line)
        } else {
          markdown.append(raw)
        }
        continue
      }
      guard let opening = opens(line) else {
        markdown.append(raw)
        continue
      }
      open = opening
      if opening.suggestion { flushMarkdown() } else { markdown.append(raw) }
    }
    // An unclosed fence runs to the end, as Markdown has it.
    if open?.suggestion == true { parts.append(.suggestion(replacement.joined(separator: "\n"))) }
    flushMarkdown()
    return parts
  }

  private static func opens(_ line: Substring) -> Fence? {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    guard let fence = rest.first, fence == "`" || fence == "~" else { return nil }
    let length = rest.prefix { $0 == fence }.count
    guard length >= 3 else { return nil }
    let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
    if fence == "`", info.contains("`") { return nil }
    let language = info.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    return Fence(fence: fence, length: length, suggestion: language == "suggestion")
  }

  private static func closes(_ line: Substring, fence: Character, length: Int) -> Bool {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return false }
    let rest = line.dropFirst(indent)
    let run = rest.prefix { $0 == fence }.count
    return run >= length && rest.dropFirst(run).allSatisfy { $0 == " " || $0 == "\t" }
  }
}

/// The lines a suggestion replaces: the range shown in the diff, or the comment's own snippet
/// once the code moved on.
nonisolated public struct PullRequestSuggestionSource: Hashable, Sendable {
  /// The first line's number.
  public var line: UInt64
  /// The lines, without newlines.
  public var lines: [String]
  /// From the snippet the comment was written on, not the revision shown.
  public var original: Bool

  /// Creates a source.
  /// - Parameters:
  ///   - line: First line number.
  ///   - lines: The lines.
  ///   - original: From the comment's snippet.
  public init(line: UInt64, lines: [String], original: Bool) {
    self.line = line
    self.lines = lines
    self.original = original
  }
}

/// A suggested change drawn as the lines it removes over the ones it adds, as the web's
/// `ReviewSuggestion`; without the original lines, the replacement alone.
struct PullRequestSuggestionView {
  let source: PullRequestSuggestionSource?
  let replacement: String

  private var added: [String] {
    replacement.isEmpty ? [] : replacement.components(separatedBy: "\n")
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = NativeStack()
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
    card.describeContent("Suggested change")
    let title = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      alignment: .center)
    title.append(
      contentLabel("Suggested change", font: context.font(.caption1), color: .secondaryText))
    if source?.original == true {
      title.append(
        contentLabel("Original context", font: context.font(.caption2), color: .secondaryText))
    }
    card.append(title)
    card.append(contentDivider())
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.caption1).pointSize, weight: .regular)
    if let source {
      card.append(comparison(source, font: font, in: context))
    } else {
      let lines = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small))
      lines.append(
        contentLabel(
          "Original lines are unavailable for comparison.",
          font: context.font(.caption1), color: .secondaryText))
      lines.append(
        reviewText(replacement.isEmpty ? "(Empty replacement)" : replacement, font: font))
      card.append(lines)
    }
    return card
  }

  private func comparison(
    _ source: PullRequestSuggestionSource, font: NativeFont,
    in context: NativeViewContext
  ) -> NativeView {
    let lines = NativeStack(insets: .init(horizontal: 0, vertical: Theme.Spacing.tiny))
    func append(_ text: [String], sign: String, color: ThemeColor) {
      for (index, line) in text.enumerated() {
        let row = NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .start)
        row.backdrop = ThemeBackdrop(.card(tint: color.opacity(0.1)), in: context, radius: 0)
        let number = contentLabel(
          String(source.line + UInt64(index)), font: font, color: .secondaryText)
        #if os(macOS)
          number.alignment = .right
        #else
          number.textAlignment = .right
        #endif
        row.append(number, fixed: max(28, number.contentSizeThatFits().width))
        row.append(contentLabel(sign, font: font, color: color.resolve(in: context)))
        row.append(reviewText(line.isEmpty ? " " : line, font: font), share: 1)
        lines.append(row)
      }
    }
    append(source.lines, sign: "-", color: .prRed)
    append(added, sign: "+", color: .prGreen)
    return lines
  }
}

/// Creates selectable, read-only text for a review comment or suggested change.
public func reviewText(_ text: String, font: NativeFont, color: NativeColor = .primaryText)
  -> NativeView
{
  #if os(macOS)
    return contentLabel(text, font: font, color: color, selectable: true)
  #else
    let view = RequestSelectableText(frame: .zero, textContainer: nil)
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.backgroundColor = .clear
    view.textColor = color
    view.text = text
    view.font = font
    return view
  #endif
}

#if os(iOS)
  private final class RequestSelectableText: UITextView, NativeMeasuring {
    func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      sizeThatFits(
        CGSize(width: limit.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
    }
  }
#endif
