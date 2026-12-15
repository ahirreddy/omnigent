import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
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
