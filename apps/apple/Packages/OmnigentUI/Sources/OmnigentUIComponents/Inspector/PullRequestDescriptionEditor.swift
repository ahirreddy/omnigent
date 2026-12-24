import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A description being edited: its Markdown, the uploads still landing in it, and the last
/// failure. The detail view keeps it, so it survives a switch to another tab.
nonisolated struct PullRequestDescriptionDraft: Equatable, Sendable {
  /// The text it started from; saving it unchanged just closes the editor.
  var original: String
  /// The Markdown.
  var body: String
  /// Uploads in flight.
  var uploading = 0
  /// Uploads started, for their placeholders.
  var uploads = 0
  /// Why the last upload or save failed.
  var error: String?
  /// Where the next attachment goes, in characters; `nil` puts it at the end.
  var insertion: Range<Int>?

  /// The placeholder an upload shows until it lands, on a line of its own.
  static func placeholder(_ name: String, _ index: Int) -> String {
    "![Uploading \(name.isEmpty ? "file" : name)\u{2026}](#upload-\(index))"
  }

  /// `text` added at the end on a line of its own, as a video address needs.
  mutating func append(_ text: String) {
    if !body.isEmpty, !body.hasSuffix("\n") { body += "\n" }
    body += text
  }

  /// `text` on a line of its own in place of the selection, or at the end without one, as the
  /// web's `insertOnOwnLine`; the next attachment goes after it.
  mutating func insert(_ text: String) {
    let count = body.count
    let start = min(insertion?.lowerBound ?? count, count)
    let end = min(max(insertion?.upperBound ?? start, start), count)
    let from = body.index(body.startIndex, offsetBy: start)
    let to = body.index(body.startIndex, offsetBy: end)
    let before = start > 0 && body[body.index(before: from)] != "\n" ? "\n" : ""
    let after = end < count && body[to] != "\n" ? "\n" : ""
    let inserted = before + text + after
    body.replaceSubrange(from..<to, with: inserted)
    let caret = start + inserted.count
    insertion = caret..<caret
  }
}

/// Bound to the detail's draft so uploads and edits survive switching tabs.
struct PullRequestDescriptionSection {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let draft: NativeValue<PullRequestDescriptionDraft?>

  var canEdit: Bool { state.canEditDetails && extras.actions.editDetails != nil }
  var canAttach: Bool { state.canAttach && extras.actions.attach != nil }

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestDescription(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestDescription)?.show(self, in: context)
  }

  func save(_ current: PullRequestDescriptionDraft) {
    guard current.body != current.original, let edit = extras.actions.editDetails else {
      draft.value = nil
      return
    }
    edit(nil, current.body) { saved in
      if saved, draft.value?.body == current.body { draft.value = nil }
    }
  }

  /// Uploads `file`, showing a placeholder where it goes until it lands.
  func attach(_ file: URL) {
    guard let upload = extras.actions.attach, var current = draft.value else { return }
    current.uploads += 1
    let placeholder = PullRequestDescriptionDraft.placeholder(
      file.lastPathComponent, current.uploads)
    current.insert(placeholder)
    current.uploading += 1
    draft.value = current
    upload(file) { outcome in
      // The editor may have closed, or reopened as a new draft, while it uploaded.
      guard var landing = draft.value, landing.body.contains(placeholder) else { return }
      landing.uploading = max(landing.uploading - 1, 0)
      switch outcome {
      case .attached(let markdown):
        landing.body = landing.body.replacingOccurrences(of: placeholder, with: markdown)
      case .failed(let message):
        landing.body = landing.body.replacingOccurrences(of: placeholder, with: "")
        landing.error = message
      }
      draft.value = landing
    }
  }
}

private final class RequestDescription: NativeSlot {
  private let observation = NativeObservation()
  private let heading = NativeSlot()
  private let body = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [heading, body])
  }

  func show(_ section: PullRequestDescriptionSection, in context: NativeViewContext) {
    observation.bind {
      section.canEdit && section.draft.value != nil
    } update: { [weak self] editing in
      guard let self else { return }
      var edit: NativeView?
      if section.canEdit && !editing {
        edit = ContentAction("Edit description", symbol: "pencil", iconOnly: true, in: context) {
          let text = section.state.body ?? ""
          section.draft.value = PullRequestDescriptionDraft(original: text, body: text)
        }.named("pr-edit-description")
      }
      heading.content = requestSectionHeading("Description", trailing: edit, in: context)
      if editing {
        let editor =
          body.content as? RequestDescriptionEditor
          ?? RequestDescriptionEditor(section, in: context)
        editor.show(section, in: context)
        if body.content !== editor { body.content = editor }
      } else if let text = section.state.body {
        body.content = MarkdownView(text).makeView(in: context)
      } else {
        body.content = contentLabel(
          "No description provided.", font: context.font(.body), color: .secondaryText)
      }
    }
  }
}

private final class RequestDescriptionEditor: NativeSlot {
  private let mode = NativeValue<Int>.local(0)
  private let observation = NativeObservation()
  private let tools = NativeSlot()
  private let field: PullRequestMarkdownField
  private let preview = NativeSlot()
  private let error = NativeSlot()
  private let buttons = NativeSlot()
  private var section: PullRequestDescriptionSection

  /// Don't rebuild controls on every keystroke.
  private struct Display: Equatable {
    let preview: String?
    let error: String?
    let uploading: Int
  }

  init(_ section: PullRequestDescriptionSection, in context: NativeViewContext) {
    self.section = section
    field = PullRequestMarkdownField(
      "Pull request description", text: Self.text(section.draft),
      lines: 9...16, in: context)
    super.init(frame: .zero)
    field.editor.identify("pr-description-field")
    field.editor.setFont(
      .monospacedSystemFont(ofSize: context.font(.callout).pointSize, weight: .regular))
    let body = NativeStack(
      spacing: Theme.Spacing.small, views: [tools, field, preview, error, buttons])
    content = body
    #if os(macOS)
      registerForDraggedTypes([.fileURL])
    #else
      field.addInteraction(UIDropInteraction(delegate: self))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private static func text(_ draft: NativeValue<PullRequestDescriptionDraft?>) -> NativeValue<
    String
  > {
    NativeValue(
      get: { draft.value?.body ?? "" },
      set: { text in
        draft.value?.body = text
        draft.value?.error = nil
      })
  }

  func show(_ section: PullRequestDescriptionSection, in context: NativeViewContext) {
    self.section = section
    field.update(text: Self.text(section.draft), in: context)
    field.editor.setEditable(context.isEnabled && !section.extras.isBusy)
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(
      ContentSegments(
        "Description editor", labels: ["Write", "Preview"], selection: mode, in: context))
    row.appendSpace()
    if section.canAttach {
      row.append(
        ContentAction(
          "Attach images or videos", symbol: "paperclip", iconOnly: true,
          in: context
        ) { [weak self] in self?.chooseFiles() })
    }
    tools.content = row
    observation.bind { [mode] in
      let draft = section.draft.value
      return Display(
        preview: mode.value == 1 ? draft?.body : nil,
        error: draft?.error, uploading: draft?.uploading ?? 0)
    } update: { [weak self] display in
      self?.show(display, in: context)
    }
  }

  private func show(_ display: Display, in context: NativeViewContext) {
    field.isHidden = display.preview != nil
    preview.isHidden = display.preview == nil
    if let text = display.preview {
      let body: NativeView =
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? contentLabel("Nothing to preview.", font: context.font(.body), color: .secondaryText)
        : MarkdownView(text).makeView(in: context)
      let padded = NativeStack(insets: .init(Theme.Spacing.small), views: [body])
      let scroll = NativeScrollPane(content: padded, maximumHeight: 320)
      preview.content = SizedContent(
        scroll,
        height: min(320, max(160, field.preferredSize(in: .init(width: bounds.width)).height)))
    } else {
      preview.content = nil
    }
    error.isHidden = display.error == nil
    error.content = display.error.map {
      contentLabel($0, font: context.font(.callout), color: Theme.failure.resolve(in: context))
    }
    buttons.content = actions(uploading: display.uploading, in: context)
    invalidateMeasurement()
  }

  private func actions(uploading: Int, in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if uploading > 0 {
      row.append(inspectorSpinner(compact: true))
      row.append(
        contentLabel(
          "Uploading \(uploading) \(uploading == 1 ? "file" : "files")…",
          font: context.font(.caption1), color: .secondaryText), share: 1)
    } else {
      row.appendSpace()
    }
    let busy = section.extras.isBusy
    let cancel = ContentAction("Cancel", in: context) { [weak self] in
      guard let self, let current = section.draft.value else { return }
      if current.body == current.original {
        section.draft.value = nil
      } else {
        var anchor = context
        anchor.presentationAnchor = self
        anchor.confirm(
          "Discard your description changes?", message: "", accept: "Discard", destructive: true
        ) { [draft = self.section.draft] in
          draft.value = nil
        }
      }
    }
    let save = ContentAction(busy ? "Saving…" : "Save", in: context) { [weak self] in
      guard let self, let draft = section.draft.value, draft.uploading == 0 else { return }
      section.save(draft)
    }
    save.identify("pr-save-description")
    cancel.isEnabled = context.isEnabled && !busy
    save.isEnabled = cancel.isEnabled && uploading == 0
    row.append(cancel)
    row.append(save)
    return row
  }

  private func attach(_ urls: [URL]) {
    guard section.canAttach, var draft = section.draft.value else { return }
    if let selection = field.lastSelection, let range = Range(selection, in: draft.body) {
      let start = draft.body.distance(from: draft.body.startIndex, to: range.lowerBound)
      draft.insertion = start..<(start + draft.body[range].count)
      section.draft.value = draft
    }
    urls.filter(\.isFileURL).forEach(section.attach)
  }

  private func chooseFiles() {
    #if os(macOS)
      guard let owner = unsafe window else { return }
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = true
      panel.allowedContentTypes = [.image, .movie]
      panel.beginSheetModal(for: owner) { [weak self] result in
        if result == .OK { self?.attach(panel.urls) }
      }
    #else
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .movie])
      picker.allowsMultipleSelection = true
      picker.delegate = self
      containingController?.present(picker, animated: true)
    #endif
  }

  #if os(macOS)
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      section.canAttach && !field.isHidden ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard section.canAttach, !field.isHidden else { return false }
      let files = (sender.draggingPasteboard.pasteboardItems ?? []).compactMap { item -> URL? in
        guard let value = item.string(forType: .fileURL), let url = URL(string: value),
          url.isFileURL
        else { return nil }
        return url
      }
      guard !files.isEmpty else { return false }
      attach(files)
      return true
    }
  #endif
}

#if os(iOS)
  extension RequestDescriptionEditor: UIDocumentPickerDelegate, UIDropInteractionDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      attach(urls)
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      section.canAttach
        && session.hasItemsConforming(toTypeIdentifiers: [UTType.fileURL.identifier])
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    )
      -> UIDropProposal
    {
      UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      let providers = session.items.map(\.itemProvider).filter {
        $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
      }
      Task { [weak self] in
        var files: [URL] = []
        for (index, provider) in providers.enumerated() {
          if case .file(let url) = try? await ItemProviderLoader.load(provider, index: index) {
            files.append(url)
          }
        }
        self?.attach(files)
      }
    }
  }
#endif

// MARK: - PullRequestMarkdownCompletions

/// A choice from the pull request host's Markdown completion search.
public struct PullRequestMarkdownChoice: Hashable, Sendable {
  /// The entire token to insert, including its prefix.
  public let insert: String
  /// The provider display name or title.
  public let title: String

  /// Creates a host-backed choice.
  public init(insert: String, title: String) {
    self.insert = insert
    self.title = title
  }
}

/// A completion source bound to one authenticated pull request.
public struct PullRequestMarkdownSearch: Sendable {
  /// Stable identity for server, account and PR.
  public let scope: String
  /// Search for references after # and people after @.
  public let search: @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]

  /// Creates a search for text entered in this pull request.
  public init(
    scope: String,
    search: @escaping @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]
  ) {
    self.scope = scope
    self.search = search
  }
}

extension NativeViewContext {
  /// Provides mention and reference suggestions for the current pull request.
  public var pullRequestMarkdownSearch: PullRequestMarkdownSearch? {
    get { self[PullRequestMarkdownSearchOption.self] }
    set { self[PullRequestMarkdownSearchOption.self] = newValue }
  }

  private enum PullRequestMarkdownSearchOption: NativeContextKey {
    static let defaultValue: PullRequestMarkdownSearch? = nil
  }
}

struct PullRequestCompletionToken: Hashable {
  let references: Bool
  let query: String
  let range: Range<String.Index>

  static func read(_ text: String, caret: String.Index) -> Self? {
    guard let caret = caret.samePosition(in: text) else { return nil }
    func tokenCharacter(_ character: Character) -> Bool {
      character.isASCII && (character.isLetter || character.isNumber || "_./-".contains(character))
    }
    guard caret == text.endIndex || !tokenCharacter(text[caret]) else { return nil }
    var start = caret
    while start > text.startIndex, tokenCharacter(text[text.index(before: start)]) {
      start = text.index(before: start)
    }
    guard start > text.startIndex else { return nil }
    let sign = text.index(before: start)
    guard text[sign] == "#" || text[sign] == "@" else { return nil }
    if sign > text.startIndex {
      let preceding = text[text.index(before: sign)]
      guard preceding.isWhitespace || "([{\"'>*_~".contains(preceding) else { return nil }
    }
    let lineStart =
      text[..<sign].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
    let line = text[lineStart..<sign]
    guard !line.hasPrefix("    "), !line.drop(while: { $0 == " " }).hasPrefix("```"),
      !line.drop(while: { $0 == " " }).hasPrefix("~~~"),
      line.filter({ $0 == "`" }).count.isMultiple(of: 2)
    else { return nil }
    if let link = line.range(of: "](", options: .backwards), !line[link.upperBound...].contains(")")
    {
      return nil
    }
    let query = String(text[start..<caret])
    let references = text[sign] == "#"
    guard
      references
        ? !query.contains("/")
        : (query.isEmpty
          || query.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(?:\/[A-Za-z0-9_.-]*)?/) != nil)
    else { return nil }
    return Self(references: references, query: query, range: sign..<caret)
  }

  func inserting(_ pick: String, in text: String) -> (text: String, caret: String.Index) {
    let suffix = text[range.upperBound...]
    let space = suffix.first?.isWhitespace == true ? "" : " "
    let prefix = text[..<range.lowerBound]
    let updated = prefix + pick + space + suffix
    return (
      String(updated), updated.index(updated.startIndex, offsetBy: prefix.count + pick.count + 1)
    )
  }
}

/// Retains the text view and selection while remote Markdown completion choices change.
public final class PullRequestMarkdownField: NativeLayoutView {
  /// The text field that owns the selection while suggestions change.
  public let editor: ContentField
  private var text: NativeValue<String>
  private var context: NativeViewContext
  private let column = NativeStack(spacing: 3)
  private let suggestions = NativeStack(spacing: 3)
  private var selection: NSRange?
  private(set) var lastSelection: NSRange?
  private var pending: Task<Void, Never>?
  private var request: Request?

  private struct Request: Equatable {
    let scope: String
    let token: PullRequestCompletionToken
    let original: String
  }

  /// Creates a Markdown editor bound to the draft with a range of visible line counts.
  public init(
    _ prompt: String, text: NativeValue<String>, lines: ClosedRange<Int> = 3...8,
    in context: NativeViewContext
  ) {
    self.text = text
    self.context = context
    editor = ContentField(prompt, text: text, lines: lines, in: context)
    super.init(frame: .zero)
    addSubview(column)
    column.append(editor)
    column.append(suggestions)
    suggestions.isHidden = true
    editor.onSelection = { [weak self] range in
      self?.selection = range
      if let range { self?.lastSelection = range }
      self?.search()
    }
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.selection = nil }
      self?.search()
    }
  }

  /// The field requires a draft binding and cannot be loaded from an archive.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  isolated deinit { pending?.cancel() }

  /// Rebinds the draft and refreshes completions for the current pull request.
  public func update(text: NativeValue<String>, in context: NativeViewContext) {
    self.text = text
    self.context = context
    editor.bind(text)
    search()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    column.preferredSize(in: limit)
  }

  private func current() -> Request? {
    let value = text.value
    guard let source = context.pullRequestMarkdownSearch,
      let selection, selection.length == 0, let range = Range(selection, in: value),
      let token = PullRequestCompletionToken.read(value, caret: range.lowerBound)
    else { return nil }
    return Request(scope: source.scope, token: token, original: value)
  }

  private func search() {
    let next = current()
    guard request != next else { return }
    request = next
    pending?.cancel()
    suggestions.reset()
    suggestions.isHidden = true
    invalidateMeasurement()
    guard let next, let source = context.pullRequestMarkdownSearch else { return }
    pending = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(180))) } catch { return }
      let rows = await source.search(next.token.references, next.token.query)
      guard !Task.isCancelled, let self, self.current() == next else { return }
      self.show(rows, for: next)
    }
  }

  private func show(_ rows: [PullRequestMarkdownChoice], for request: Request) {
    for choice in rows.prefix(8) {
      let label = "\(choice.insert)  \(choice.title)"
      let button = ContentAction(label, in: context) { [weak self] in
        guard let self, self.current() == request else { return }
        let edit = request.token.inserting(choice.insert, in: request.original)
        self.text.value = edit.text
        self.selection = NSRange(edit.caret..<edit.caret, in: edit.text)
        self.search()
        self.editor.focus(selection: self.selection)
      }
      #if os(macOS)
        button.alignment = context.isRightToLeft ? .right : .left
        button.controlSize = .small
      #else
        button.contentHorizontalAlignment = .leading
      #endif
      suggestions.append(button)
    }
    suggestions.isHidden = rows.isEmpty
    invalidateMeasurement()
  }
}
