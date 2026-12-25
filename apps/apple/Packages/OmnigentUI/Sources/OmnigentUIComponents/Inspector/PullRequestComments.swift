import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct PullRequestCommentsView: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  var keptDraft: NativeValue<String>?

  func makeHost(in context: NativeViewContext) -> RequestCommentsContent {
    RequestCommentsContent()
  }

  func notes(in context: NativeViewContext) -> NativeView {
    let notes = NativeStack(spacing: Theme.Spacing.extraSmall)
    if state.commentsPartial {
      notes.append(prLabel("Some comments are unavailable.", in: context))
    }
    if state.timelinePartial {
      let row = prRow(spacing: Theme.Spacing.extraSmall)
      row.append(prLabel("Some commit and push history is unavailable.", in: context), share: 1)
      if let url = URL(string: state.url) {
        row.append(ContentAction("View on \(state.providerName)", in: context) { open?(url) })
      }
      notes.append(row)
    }
    if state.comments.isEmpty && state.timeline.isEmpty && !state.commentsPartial
      && !state.timelinePartial
    {
      notes.append(prLabel("No comments yet.", in: context))
    }
    return notes
  }
}

final class RequestCommentsContent: NativeLayoutView, PRViewHost {
  @Observable fileprivate final class Draft {
    var text = ""
  }
  private let feed = NativeSlot()
  private let field = NativeSlot()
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
    feed.reuse { PullRequestActivityListView() }.update(
      PullRequestActivityFeed(view: source, in: context), environment: context)
    guard source.state.canComment, let post = source.extras.actions.comment else {
      observation.cancel()
      (field.content, divider.isHidden) = (nil, true)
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
      PullRequestCommentField(
        prompt: "Leave a comment…", text: value, isBusy: source.extras.isBusy,
        problem: source.extras.actions.commentProblem?(value),
        destination: .provider(
          account: source.state.account, providerName: source.state.providerName),
        setText: { text.value = $0 },
        post: {
          let body = text.value
          guard source.extras.actions.commentProblem?(body) == nil else { return }
          post(body) { posted in if posted, text.value == body { text.value = "" } }
        },
        postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment", postsOnCommandReturn: true
      ).mount(in: self.field, context: context)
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
    let header = PullRequestActivityFace()
    header.show(
      .init(comment: comment, hue: hue), provider: providerName, style: .init(context), open: open)
    let row = NativeStack(
      spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small),
      views: [header, MarkdownView(comment.body).makeView(in: context)])
    prCard(row, in: context)
    if let tools { row.append(tools) }
    return row
  }
}

enum PullRequestAuthorAvatar {
  static func hues(_ authors: [String]) -> [String: Double] {
    let sorted = Set(authors.lazy.map { $0.lowercased() })
      .map { (author: $0, reversed: String($0.reversed())) }.sorted { $0.reversed < $1.reversed }
    return Dictionary(
      uniqueKeysWithValues: sorted.enumerated().map {
        ($1.author, Double($0) * 360 / Double(sorted.count))
      })
  }
}

final class PullRequestCommentView: NativeView {
  private static let verticalPadding: CGFloat = platformValue(
    mac: 0, ios: Theme.Spacing.extraSmall)
  private let environment = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private let face = PullRequestActivityFace()
  private lazy var prose = TranscriptSecondaryProse(
    environment: environment, usesSecondaryColor: false
  ) { [weak self] in self?.palette }
  private var id: String?
  private var body: String?
  private var measuredWidth: CGFloat?
  private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  private let supplementary = NativeSlot()
  var heightChanged: (() -> Void)?
  var totalHeight: CGFloat { measuredHeight.constant + 2 * Self.verticalPadding }

  #if os(macOS)
    private var blockStyle: TranscriptTableTextStyle?
    private var blocks: MacSentMessageBody?
    var readsBlockEnvironment: Bool { blockStyle != nil }
    override var isFlipped: Bool { true }

    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      let style = blockStyle ?? TranscriptTableTextStyle(environment: environment)
      blockStyle = style
      style.refresh()
      guard let split = MacSentMessageBody.split(for: source, style: style), !split.pieces.isEmpty
      else { return nil }
      let view = blocks ?? MacSentMessageBody(frame: .zero)
      if blocks == nil {
        blocks = view
        view.sizeChanged = { [weak self] in self?.resizeBlocks() }
        addSubview(view)
      }
      view.show(source, pieces: split.pieces, style: style, width: width)
      let height = view.fit(width: width)
      view.place(in: CGRect(origin: origin, size: CGSize(width: width, height: height)))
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

    private func closeBlocks(resetStyle: Bool = false) {
      blocks?.close()
      blocks?.removeFromSuperview()
      blocks = nil
      if resetStyle { blockStyle = nil }
    }

    private func scaleBodySize(_ size: CGFloat, for values: NativeViewContext) -> CGFloat { size }
  #else
    var readsBlockEnvironment: Bool { false }
    private func placeBlocks(_ source: String, at origin: CGPoint, width: CGFloat) -> CGFloat? {
      nil
    }
    private func closeBlocks(resetStyle: Bool = false) {}
    private func scaleBodySize(_ size: CGFloat, for values: NativeViewContext) -> CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: values.dynamicTypeSize.category)
      return size * UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)
        / 100
    }
  #endif

  init(in parent: NativeView) {
    super.init(frame: .zero)
    configureSemanticGroup()
    translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(self)
    NSLayoutConstraint.activate([
      leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      topAnchor.constraint(equalTo: parent.topAnchor, constant: Self.verticalPadding),
      bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -Self.verticalPadding),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func display(
    _ content: (id: String, card: PullRequestCommentCard?), feed: PullRequestActivityFeed,
    style: PullRequestActivityStyle, values: NativeViewContext, cellWidth: CGFloat
  ) {
    let (id, card) = content
    if self.id != id {
      prose.close()
      closeBlocks()
    }
    (self.id, measuredWidth, environment.values) = (id, cellWidth, values)
    if let card, values.markdownOutputRendering == .rich {
      var reading = values
      let bodySize = scaleBodySize(CGFloat(values.transcriptAppearance.chatFontSize), for: values)
      reading.typeRamp = TypeRamp(body: bodySize, usesCompactLeading: values.hasDeviceHinge)
      let textStyle = MessageTextStyle(environment: reading, code: MessageCodeFont())
      if palette?.style != textStyle { palette = MessageTextPalette(textStyle) }
      body = card.comment.body
      face.show(
        .init(comment: card.comment, hue: card.hue), provider: feed.provider, style: style,
        open: feed.open)
      display(face, when: true)
      if let bottom = place(cellWidth: cellWidth) {
        setSurface(
          background: ThemeColor.surface.resolve(in: values),
          border: ThemeColor.border.resolve(in: values),
          borderWidth: values.colorSchemeContrast == .increased ? 1.5 : 0.5,
          cornerRadius: Theme.Radius.small)
        setSupplementary(card.tools, top: bottom, inset: Theme.Spacing.small)
        return
      }
    }
    body = nil
    prose.close()
    closeBlocks()
    face.removeFromSuperview()
    setSurface(background: nil, border: nil, borderWidth: 0, cornerRadius: Theme.Radius.small)
    setSupplementary(card?.makeView(in: values) ?? feed.notes, top: 0, inset: 0)
  }

  func measure(_ cellWidth: CGFloat) {
    guard measuredWidth != cellWidth else { return }
    if body == nil {
      measuredWidth = cellWidth
      updateHeight(0, inset: 0)
    } else if let bottom = place(cellWidth: cellWidth) {
      updateHeight(bottom, inset: Theme.Spacing.small)
    }
  }

  private func place(cellWidth: CGFloat) -> CGFloat? {
    guard let body else { return nil }
    let inset = Theme.Spacing.small
    let width = max(1, cellWidth - 2 * (Theme.Spacing.medium + inset))
    let headerSize = face.preferredSize(in: .init(width: width))
    face.place(in: CGRect(x: inset, y: inset, width: width, height: ceil(headerSize.height)))
    let origin = CGPoint(x: inset, y: face.frame.maxY + Theme.Spacing.extraSmall)
    measuredWidth = cellWidth
    if let height = prose.show(body, streaming: false, in: self, at: origin, width: width) {
      closeBlocks(resetStyle: true)
      return origin.y + height
    }
    return placeBlocks(body, at: origin, width: width)
  }

  private func setSupplementary(_ content: NativeView?, top: CGFloat, inset: CGFloat) {
    (supplementary.sizeDidChange, supplementary.content) = (nil, content)
    display(supplementary, when: content != nil)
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
        self.heightChanged?()
        self.invalidateIntrinsicContentSize()
      }
    }
    if measuredHeight.constant != height { measuredHeight.constant = height }
    if !measuredHeight.isActive { measuredHeight.isActive = true }
  }
}

nonisolated enum PullRequestCommentDestination: Hashable, Sendable {
  case provider(account: String?, providerName: String)
  case newThread(account: String?, providerName: String)
  case agent

  var line: String? {
    switch self {
    case .provider(let account?, _): "Comment as \(account)"
    case .newThread(let account?, _): "@\(account)"
    case .provider(nil, let name), .newThread(nil, let name): "Host\u{2019}s \(name) account"
    case .agent: nil
    }
  }
}

struct PullRequestCommentField: PRMountable {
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
  var identifier: String?
  var postsOnCommandReturn = false

  func makeHost(in context: NativeViewContext) -> RequestCommentEditor { RequestCommentEditor() }
}

final class RequestCommentEditor: NativeSlot, PRViewHost {
  @Observable fileprivate final class Buffer {
    var text = ""
    var preview = 0
  }
  private let buffer = Buffer()
  private var model: PullRequestCommentField?
  private var context = NativeViewContext()
  private let input = NativeSlot()
  private let warning = NativeSlot()
  private let controls = NativeSlot()
  private var editor: PullRequestMarkdownField?

  func show(_ next: PullRequestCommentField, in context: NativeViewContext) {
    (model, self.context, buffer.text) = (next, context, next.text)
    if content == nil {
      let choice = NativeValue(
        get: { [buffer] in buffer.preview },
        set: { [weak self] index in
          self?.buffer.preview = index
          self?.showInput()
        })
      let line = prRow([
        ContentSegments(
          "Comment view", labels: ["Write", "Preview"], selection: choice, in: context)
      ])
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
      input.content = prMarkdownPreview(buffer.text, maxHeight: 220, card: true, in: context)
        .named("pr-comment-preview")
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

  private var canPost: Bool {
    guard let model, !model.isBusy, context.isEnabled else { return false }
    return !buffer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && model.problem == nil
  }

  private func updateControls() {
    guard let model else { return }
    warning.isHidden = model.problem == nil
    warning.content = model.problem.map {
      prLabel($0, style: .caption1, color: Theme.failure.resolve(in: context), in: context)
        .named("pr-comment-problem")
    }
    let row = prRow()
    if let destination = model.destination.line {
      let label = prLabel(destination, style: .caption1, lines: 1, in: context)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(destination)
      row.append(label, share: 1)
    } else {
      row.appendSpace()
    }
    for (title, enabled, primary, action) in [
      ("Cancel", context.isEnabled && !model.isBusy, false, model.cancel),
      (model.stageTitle, canPost, false, model.stage),
      (model.postTitle, canPost, true, model.post),
    ] {
      guard let action else { continue }
      let button = prAction(title, enabled: enabled, in: context, action: action)
      if primary { stylePostButton(button, model: model) }
      row.append(button)
    }
    controls.content = row
  }

  #if os(macOS)
    private func stylePostButton(_ button: ContentAction, model: PullRequestCommentField) {
      (button.isBordered, button.bezelStyle) = (true, .push)
      if model.postsOnCommandReturn {
        (button.keyEquivalent, button.keyEquivalentModifierMask) = ("\r", [.command])
      }
    }
  #else
    private func stylePostButton(_ button: ContentAction, model: PullRequestCommentField) {
      button.configuration = .filled()
      button.configuration?.title = model.postTitle
    }
    override var keyCommands: [UIKeyCommand] {
      guard let model, model.postsOnCommandReturn, model.post != nil, canPost else { return [] }
      return [
        UIKeyCommand(
          title: model.postTitle, action: #selector(post), input: "\r", modifierFlags: .command)
      ]
    }
    @objc private func post() { if canPost { model?.post?() } }
  #endif
}

nonisolated enum PullRequestReviewBodyPart: Hashable, Sendable {
  case markdown(String)
  case suggestion(String)

  private struct Fence {
    let fence: Character
    let length: Int
    let suggestion: Bool
  }

  static func split(_ body: String) -> [Self] {
    var (parts, markdown, replacement): ([Self], [Substring], [Substring]) = ([], [], [])
    var open: Fence?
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
      } else if let opening = opens(line) {
        open = opening
        if opening.suggestion { flushMarkdown() } else { markdown.append(raw) }
      } else {
        markdown.append(raw)
      }
    }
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

/// The lines a suggestion replaces from the diff or comment snippet.
nonisolated public struct PullRequestSuggestionSource: Hashable, Sendable {
  /// The first line's number.
  public var line: UInt64
  /// The lines, without newlines.
  public var lines: [String]
  /// Whether the lines come from the comment's original snippet rather than the shown revision.
  public var original: Bool

  /// Creates a suggestion source.
  public init(line: UInt64, lines: [String], original: Bool) {
    (self.line, self.lines, self.original) = (line, lines, original)
  }
}

func prSuggestionView(
  source: PullRequestSuggestionSource?, replacement: String, in context: NativeViewContext
) -> NativeView {
  let title = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
    [prLabel("Suggested change", style: .caption1, in: context)])
  if source?.original == true {
    title.append(prLabel("Original context", style: .caption2, in: context))
  }
  let font = NativeFont.monospaced(size: context.font(.caption1).pointSize)
  let body: NativeView
  if let source {
    let lines = NativeStack(insets: .init(horizontal: 0, vertical: Theme.Spacing.tiny))
    let added = replacement.isEmpty ? [] : replacement.components(separatedBy: "\n")
    for (rows, sign, color) in [
      (source.lines, "-", ThemeColor.prRed), (added, "+", ThemeColor.prGreen),
    ] {
      for (index, line) in rows.enumerated() {
        let row = prRow(
          insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .start)
        prCard(row, tint: color.opacity(0.1), radius: 0, in: context)
        let number = NativeLabel(String(source.line + UInt64(index)), font: font, secondary: true)
        number.align(.right)
        row.append(number, fixed: max(28, number.contentSizeThatFits().width))
        row.append(contentLabel(sign, font: font, color: color.resolve(in: context)))
        row.append(reviewText(line.isEmpty ? " " : line, font: font), share: 1)
        lines.append(row)
      }
    }
    body = lines
  } else {
    body = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      views: [
        prLabel("Original lines are unavailable for comparison.", style: .caption1, in: context),
        reviewText(replacement.isEmpty ? "(Empty replacement)" : replacement, font: font),
      ])
  }
  let card = NativeStack(views: [title, contentDivider(), body])
  prCard(card, in: context)
  card.describeContent("Suggested change")
  return card
}

/// Creates selectable, read-only text for a review comment or suggested change.
public func reviewText(_ text: String, font: NativeFont, color: NativeColor = .primaryText)
  -> NativeView
{
  let view = NativeSelectableText(text, font: font)
  view.textColor = color
  return view
}
