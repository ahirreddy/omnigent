import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The delivery state above the composer: an uncertain send (blocking until acknowledged) or a
/// failed one. A failed message that could not return to the field, as the user had typed since,
/// is offered here: Restore puts it back and Discard drops it.
struct DeliveryBanner: View {
  let delivery: DeliveryState
  let acknowledge: (@MainActor () -> Void)?
  let dismiss: (@MainActor () -> Void)?
  /// Puts the offered message back in the field; `nil` when none is offered.
  var restore: (@MainActor () -> Void)?

  var body: some View {
    switch delivery {
    case .idle, .sending:
      EmptyView()
    case .uncertain(let message):
      // The banner grammar of ``StatusBanner``; sending stays blocked until acknowledged.
      if let acknowledge {
        StatusBanner(
          kind: .uncertain, title: "Delivery uncertain", detail: message,
          identifier: "composer-uncertain"
        ) {
          Button("Allow another send", action: acknowledge)
            .buttonStyle(.bordered)
            .help("You checked the conversation; the composer can send again.")
            .accessibilityIdentifier("composer-acknowledge-uncertain")
        }
      } else {
        StatusBanner(
          kind: .uncertain, title: "Delivery uncertain", detail: message,
          identifier: "composer-uncertain")
      }
    case .failed(let message):
      ErrorBanner(
        message: message, title: "Message not sent", dismiss: dismiss, retry: restore,
        dismissTitle: restore == nil ? "Dismiss" : "Discard message",
        retryTitle: "Restore message", identifier: "composer-delivery-error")
    }
  }
}

/// A photo the system picker returned, which the app reads on demand.
protocol PickedPhoto {
  var supportedContentTypes: [UTType] { get }
  func loadData() async throws -> Data?
}

extension PhotosPickerItem: PickedPhoto {
  // coverage:off only the system picker's items load; the flow testPhotosPickerAttachesAPhoto
  func loadData() async throws -> Data? {
    try await loadTransferable(type: Data.self)
  }
  // coverage:on
}

/// The composer's file importer and photo picker. What they return, read or not, goes to `loaded`.
struct ComposerAttachmentPickers: ViewModifier {
  @Binding var isImporting: Bool
  @Binding var isPickingPhotos: Bool
  @Binding var photoItems: [PhotosPickerItem]
  var loadPhotos: @MainActor ([any PickedPhoto]) async -> AttachmentLoading.Result =
    AttachmentLoading.photos
  let loaded: @MainActor (AttachmentLoading.Result) -> Void

  func body(content: Content) -> some View {
    content
      .fileImporter(
        isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true,
        onCompletion: filesPicked
      )
      .photosPicker(
        isPresented: $isPickingPhotos, selection: $photoItems,
        matching: .any(of: [.images, .videos])
      )
      .onChange(of: photoItems) { _, items in photosPicked(items) }
  }

  func filesPicked(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls):
      loaded(AttachmentLoading.Result(inputs: urls.map { .file(url: $0) }))
    case .failure(let error):
      let message = "Could not open the files: \(error.localizedDescription)"
      loaded(AttachmentLoading.Result(failures: [message]))
    }
  }

  private func photosPicked(_ items: [PhotosPickerItem]) {
    guard !items.isEmpty else { return }
    photoItems = []
    Task { loaded(await loadPhotos(items)) }
  }
}

/// Loads picked photos and pasted items into attachment inputs, collecting every failure.
enum AttachmentLoading {
  struct Result {
    var inputs: [ComposerAttachmentInput] = []
    var failures: [String] = []
  }

  static func photos(_ items: [any PickedPhoto]) async -> Result {
    var result = Result()
    for (offset, item) in items.enumerated() {
      let type = item.supportedContentTypes.first ?? .image
      do {
        guard let data = try await item.loadData() else {
          result.failures.append("Photo \(offset + 1) has no data this app can read.")
          continue
        }
        let name = "Photo \(offset + 1).\(type.preferredFilenameExtension ?? "dat")"
        result.inputs.append(.data(data, suggestedName: name, contentType: type))
      } catch {
        result.failures.append("Photo \(offset + 1): \(error.localizedDescription)")
      }
    }
    return result
  }

  /// Why a paste attached nothing: the composer takes no attachments now.
  static func unavailable(_ reason: String?) -> String {
    ["This conversation can't take attachments right now.", reason]
      .compactMap { $0 }.joined(separator: " ")
  }

  static func providers(_ providers: [NSItemProvider]) async -> Result {
    var result = Result()
    for (offset, provider) in providers.enumerated() {
      do {
        result.inputs.append(try await ItemProviderLoader.load(provider, index: offset))
      } catch {
        result.failures.append(error.localizedDescription)
      }
    }
    return result
  }
}

/// A `TextEditor` that grows with its text between `minLines` and `maxLines`, then scrolls, with
/// the draft's command, shell `!` and mentions tinted.
struct GrowingTextEditor: View {
  @Binding var text: String
  let placeholder: String
  let minLines: Int
  let maxLines: Int
  /// The text view's accessibility identifier. Set on the editor alone, so the measuring copy,
  /// the placeholder and the editor's scroll view never carry it.
  let identifier: String
  /// What the draft's tints follow.
  let tokens: ComposerTokenSource
  let arrow: (KeyPress, Bool) -> KeyPress.Result
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric private var lineHeight: CGFloat

  init(
    text: Binding<String>, placeholder: String, minLines: Int, maxLines: Int, identifier: String,
    tokens: ComposerTokenSource = ComposerTokenSource(),
    arrow: @escaping (KeyPress, Bool) -> KeyPress.Result
  ) {
    _text = text
    self.placeholder = placeholder
    self.minLines = minLines
    self.maxLines = maxLines
    self.identifier = identifier
    self.tokens = tokens
    self.arrow = arrow
    _lineHeight = ScaledMetric(wrappedValue: Theme.Typography.editorLineHeight, relativeTo: .body)
  }

  private var inset: EdgeInsets {
    #if os(macOS)
      EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 5)
    #else
      EdgeInsets(top: 8, leading: 5, bottom: 8, trailing: 5)
    #endif
  }

  private var verticalInsets: CGFloat { inset.top + inset.bottom }

  #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var fontSize = Theme.Typography.proseSize
    @ScaledMetric(relativeTo: .body) private var leading = Theme.Typography.leading
  #endif

  private var editor: some View {
    TintedTextEditor(text: $text, source: tokens, arrow: arrow)
      .proseStyle()
      .scrollContentBackground(.hidden)
      .accessibilityIdentifier(identifier)
  }

  private var usesNativeBackdrop: Bool {
    #if os(macOS)
      MacComposerBackdrop.enabled
    #else
      false
    #endif
  }

  private var measuredText: some View {
    Text(verbatim: EditorHeightLayout.measurementText(for: text))
      .proseStyle()
      .lineLimit(maxLines + 1)
      .padding(inset)
      .frame(maxWidth: .infinity, alignment: .leading)
      .hidden()
  }

  @ViewBuilder private var backdrop: some View {
    #if os(macOS)
      if usesNativeBackdrop {
        MacComposerBackdrop(
          draft: text, placeholder: placeholder, fontSize: fontSize, leading: leading,
          inset: inset.leading, maxHeight: lineHeight * CGFloat(maxLines)
        )
        .zIndex(1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      } else {
        measuredText
      }
    #else
      measuredText
    #endif
  }

  var body: some View {
    EditorHeightLayout(
      minHeight: lineHeight * CGFloat(minLines) + verticalInsets,
      maxHeight: lineHeight * CGFloat(maxLines) + verticalInsets
    ) {
      backdrop
      editor
    }
    .animation(
      reduceMotion ? nil : Theme.Motion.feedback,
      value: reduceMotion ? 0 : Theme.lineCount(text, upTo: maxLines)
    )
    .overlay(alignment: .topLeading) {
      if text.isEmpty && !usesNativeBackdrop {
        Text(placeholder)
          .proseStyle()
          .foregroundStyle(.secondary)
          .padding(inset)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }
}

/// The composer card: Liquid Glass over the transcript (``GlassSurface`` makes it solid under
/// Reduce Transparency and bordered under Increase Contrast), with a focus and drop ring.
private struct ComposerSurface: ViewModifier {
  let isTargeted: Bool
  let isFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.composer, style: .continuous)
    content
      .glassSurface(in: shape)
      .overlay {
        if isTargeted || isFocused { shape.strokeBorder(Theme.focus, lineWidth: 1.5) }
      }
      .onHover { isHovered = $0 }
      .overlay {
        shape.strokeBorder(ThemeColor.border.opacity(isHovered && !isFocused ? 1 : 0), lineWidth: 1)
          .allowsHitTesting(false)
      }
      .animation(reduceMotion ? nil : Theme.Motion.feedback, value: isFocused)
  }
}

extension View {
  func composerSurface(isTargeted: Bool, isFocused: Bool) -> some View {
    modifier(ComposerSurface(isTargeted: isTargeted, isFocused: isFocused))
  }
}

/// Tracks whether a drop is hovering, for the composer's highlight. Drop sessions arrived in
/// iOS 27; earlier iOS accepts drops without the highlight.
struct DropTargetTracking: ViewModifier {
  @Binding var isTargeted: Bool

  func body(content: Content) -> some View {
    #if os(macOS)
      tracking(content)
    #else
      if #available(iOS 27.0, *) { tracking(content) } else { content }
    #endif
  }

  @available(iOS 27.0, *)
  private func tracking(_ content: Content) -> some View {
    content.onDropSessionUpdated { session in
      switch session.phase {
      case .entering, .active: isTargeted = true
      default: isTargeted = false
      }
    }
  }
}

/// Sizes to its first subview's ideal height for the proposed width, clamped, and gives every
/// subview that frame.
struct EditorHeightLayout: Layout {
  let minHeight: CGFloat
  let maxHeight: CGFloat

  /// A trailing empty line needs a glyph in the measuring copy to reserve room for the caret.
  nonisolated static func measurementText(for draft: String) -> String {
    guard let last = draft.last else { return " " }
    return last.isNewline ? draft + " " : draft
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 320
    let measured =
      subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? minHeight
    return CGSize(width: width, height: min(max(measured, minHeight), maxHeight))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}
