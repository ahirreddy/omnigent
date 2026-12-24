import Foundation
import ImageIO
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Routes a drop to the composer belonging to this chat or split pane.
final class ChatDropTarget: NativeSlot {
  private var add: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  private var failure: (@MainActor (String) -> Void)?
  private var highlight: NativeView?
  private var context = NativeViewContext()
  var targetChanged: (@MainActor (Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    installDropInteraction()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func configure(
    isEnabled: Bool, in context: NativeViewContext,
    add: (@MainActor ([ComposerAttachmentInput]) -> Void)?,
    failure: (@MainActor (String) -> Void)? = nil
  ) {
    self.context = context
    let enabled = isEnabled && add != nil
    if enabled != (self.add != nil) {
      updateDropRegistration(enabled: enabled)
      if !enabled { mark(false) }
    }
    self.add = enabled ? add : nil
    self.failure = failure
  }

  private var targeted = false

  fileprivate func mark(_ value: Bool) {
    guard value != targeted else { return }
    targeted = value
    if let targetChanged {
      targetChanged(value)
      return
    }
    if value {
      let overlay = ChatDropHighlight().makeView(in: context)
      highlight = overlay
      addSubview(overlay)
      requestLayout()
    } else {
      highlight?.removeFromSuperview()
      highlight = nil
    }
  }

  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    let inset = min(Theme.Spacing.medium, min(rect.width, rect.height) / 2)
    highlight?.place(in: rect.insetBy(dx: inset, dy: inset))
  }

  #if os(macOS)
    private func installDropInteraction() {}

    private func updateDropRegistration(enabled: Bool) {
      if enabled { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let accepts = add != nil && sender.draggingPasteboard.types?.contains(.fileURL) == true
      mark(accepts)
      return accepts ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { mark(false) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      mark(false)
      guard let add else { return false }
      let items = sender.draggingPasteboard.pasteboardItems ?? []
      let files: [ComposerAttachmentInput] = items.compactMap { item in
        guard let string = item.string(forType: .fileURL), let url = URL(string: string),
          url.isFileURL
        else { return nil }
        return .file(url: url)
      }
      guard !files.isEmpty else { return false }
      add(files)
      return true
    }
  #else
    private func installDropInteraction() {
      addInteraction(UIDropInteraction(delegate: self))
    }

    private func updateDropRegistration(enabled: Bool) {}
  #endif
}

#if os(iOS)
  extension ChatDropTarget: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      add != nil
        && session.hasItemsConforming(toTypeIdentifiers: [
          UTType.fileURL.identifier, UTType.image.identifier,
        ])
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      mark(add != nil)
      return UIDropProposal(operation: add != nil ? .copy : .cancel)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { mark(false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { mark(false) }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      mark(false)
      guard let add else { return }
      let providers = session.items.map(\.itemProvider)
      Task { [failure] in
        let result = await AttachmentLoading.providers(providers)
        if !result.inputs.isEmpty { add(result.inputs) }
        if !result.failures.isEmpty { failure?(result.failures.joined(separator: "\n")) }
      }
    }
  }
#endif

struct ChatDropHighlight {
  func makeView(in context: NativeViewContext) -> NativeView {
    let box = NativeStack(.vertical, alignment: .center)
    box.backdrop = ThemeBackdrop(
      .card(tint: .accent.opacity(0.06), stroke: .accent), in: context, radius: Theme.Radius.large)
    box.appendSpace()
    box.append(
      contentCaption(
        "Drop files here", symbol: "arrow.down.doc", in: context, color: context.controlAccent))
    box.appendSpace()
    box.disableTouchInteraction()
    return box.named("chat-drop-target")
  }
}

/// Reads pasted or dropped item providers into attachment inputs.
enum ItemProviderLoader {
  enum LoadError: LocalizedError {
    case unsupported(String)
    case empty(String)
    case unreadableImage(String, reasons: [String])

    var errorDescription: String? {
      switch self {
      case .unsupported(let name): "\(name) is not a file or an image."
      case .empty(let name): "\(name) had no data."
      case .unreadableImage(let name, let reasons):
        "\(name) could not be read as an image: \(reasons.joined(separator: "; "))"
      }
    }
  }

  static func load(_ provider: NSItemProvider, index: Int) async throws -> ComposerAttachmentInput {
    let name = provider.suggestedName ?? "Pasted item \(index + 1)"
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let data = try await data(from: provider, type: .fileURL)
      guard let url = URL(dataRepresentation: data, relativeTo: nil) else {
        throw LoadError.empty(name)
      }
      return .file(url: url)
    }
    let types = PastedImage.readingOrder(provider.registeredContentTypes)
    let canLoadImage = provider.canLoadObject(ofClass: PlatformImage.self)
    guard !types.isEmpty || canLoadImage else { throw LoadError.unsupported(name) }
    // A pasteboard can list a representation its source then fails to give ("Cannot load
    // representation of type public.png"), so each one is tried before the image object.
    var reasons: [String] = []
    for type in types {
      do {
        let image = try PastedImage.normalized(
          try await data(from: provider, type: type), type: type)
        return .data(image.data, suggestedName: image.fileName(name), contentType: image.type)
      } catch {
        reasons.append(error.localizedDescription)
      }
    }
    if canLoadImage {
      do {
        let image = try await image(from: provider)
        return .data(image.data, suggestedName: image.fileName(name), contentType: image.type)
      } catch {
        reasons.append(error.localizedDescription)
      }
    }
    throw LoadError.unreadableImage(name, reasons: reasons)
  }

  private static func data(from provider: NSItemProvider, type: UTType) async throws -> Data {
    guard let value = try await optionalData(from: provider, type: type) else {
      throw LoadError.empty(provider.suggestedName ?? "The item")
    }
    return value
  }

  static func optionalData(from provider: NSItemProvider, type: UTType) async throws -> Data? {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadDataRepresentation(for: type) { data, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: data)
        }
      }
    }
  }

  /// The provider's image object as PNG, encoded inside the callback so the image never
  /// crosses threads.
  private static func image(from provider: NSItemProvider) async throws -> PastedImage {
    let name = provider.suggestedName ?? "The image"
    return try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadObject(ofClass: PlatformImage.self) { object, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let image = object as? PlatformImage {
          continuation.resume(with: Result { try PastedImage.png(image) })
        } else {
          continuation.resume(throwing: LoadError.empty(name))
        }
      }
    }
  }
}

typealias PlatformImage = NativeImage

/// Pasted image bytes in a format the server reads as an image (PNG, JPEG, GIF or WebP); other
/// formats (TIFF, HEIC, BMP...) are re-encoded as PNG.
nonisolated struct PastedImage: Sendable {
  /// The formats sent as they are.
  static let sentAsIs: [UTType] = [.png, .jpeg, .gif, .webP]

  let data: Data
  let type: UTType

  /// The image representations of `registered` to try, the formats sent as they are first,
  /// each group in the provider's order.
  static func readingOrder(_ registered: [UTType]) -> [UTType] {
    let images = registered.filter { $0.conforms(to: .image) }
    let direct = images.filter { isSentAsIs($0) }
    return direct + images.filter { !isSentAsIs($0) }
  }

  /// `data`, said to be `type`, as it is when the server reads that format, else as PNG.
  /// - Throws: ``ConversionError`` when the bytes are not an image ImageIO can decode.
  static func normalized(_ data: Data, type: UTType) throws -> Self {
    if isSentAsIs(type) { return Self(data: data, type: type) }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw ConversionError.undecodable(type.localizedDescription ?? type.identifier) }
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil)
    else { throw ConversionError.unencodable }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw ConversionError.unencodable }
    return Self(data: output as Data, type: .png)
  }

  /// A platform image as PNG.
  /// - Throws: ``ConversionError`` when it has no bitmap to encode.
  static func png(_ image: PlatformImage) throws -> Self {
    #if canImport(UIKit)
      guard let data = image.pngData() else { throw ConversionError.unencodable }
      return Self(data: data, type: .png)
    #else
      guard let tiff = image.tiffRepresentation else { throw ConversionError.unencodable }
      return try normalized(tiff, type: .tiff)
    #endif
  }

  /// The attachment's file name: `base` with this format's extension.
  func fileName(_ base: String) -> String {
    "\(base).\(type.preferredFilenameExtension ?? "png")"
  }

  private static func isSentAsIs(_ type: UTType) -> Bool {
    sentAsIs.contains { type.conforms(to: $0) }
  }

  enum ConversionError: LocalizedError {
    case undecodable(String)
    case unencodable

    var errorDescription: String? {
      switch self {
      case .undecodable(let format): "the \(format) data is not an image this device can decode"
      case .unencodable: "the image could not be converted to PNG"
      }
    }
  }
}

/// A large plain-text paste offered as an attachment. Unaccepted pastes stay in the editor.
nonisolated struct PastedTextAttachment: Equatable {
  let filename: String
  let data: Data

  init?(_ original: String, names: [String]) {
    let text = original.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    if text.utf16.count < 4_000 {
      let counted = text.last == "\n" ? text.dropLast() : text[...]
      guard counted.lazy.filter({ $0 == "\n" }).prefix(39).count == 39 else { return nil }
    }
    var name = "pasted-text.txt"
    var suffix = 2
    while names.contains(name) {
      name = "pasted-text (\(suffix)).txt"
      suffix += 1
    }
    filename = name
    data = Data(text.utf8)
  }
}

/// References belong only to this mounted editor. Its tray owns the files sent to the agent.
@Observable
final class ComposerPasteReferences {
  private var owner: ObjectIdentifier?
  private var files: [String: String] = [:]
  @ObservationIgnored private var deleted: [String: (name: String, previousText: String)] = [:]
  @ObservationIgnored private var lastText = ""

  func load(_ providers: [NSItemProvider], target: ComposerPasteTarget?, state: ComposerViewState)
    async -> AttachmentLoading.Result
  {
    #if os(macOS)
      if let target {
        let insertion = caret()
        let result = await AttachmentLoading.providers(providers)
        return AttachmentLoading.Result(
          failures: result.failures
            + stage(result.inputs, at: insertion, target: target, state: state))
      }
    #endif
    return await AttachmentLoading.providers(providers)
  }

  func names(in tray: [DraftAttachment], target: ComposerPasteTarget?) -> [String] {
    guard owner == target?.owner, !files.isEmpty else { return [] }
    return tray.compactMap { files[$0.id] }
  }

  func reset() {
    files = [:]
    owner = nil
    deleted = [:]
    lastText = ""
  }

  func retainFiles(_ ids: [String]) {
    let present = Set(ids)
    if !files.keys.allSatisfy(present.contains) {
      files = files.filter { present.contains($0.key) }
    }
    deleted = deleted.filter { present.contains($0.key) }
  }

  func edited(_ value: String, isUndoOrRedo: Bool) {
    guard value != lastText || isUndoOrRedo, !files.isEmpty || !deleted.isEmpty else { return }
    for (id, name) in files where ComposerTokens.mentions(in: value, paths: [name]).isEmpty {
      deleted[id] = (name, lastText)
      files[id] = nil
    }
    for (id, point) in deleted where value == point.previousText {
      if isUndoOrRedo { files[id] = point.name }
      deleted[id] = nil
    }
    lastText = value
  }

  #if os(macOS)
    @ObservationIgnored weak var editor: NSTextView?
    @ObservationIgnored var pasteOwner: ObjectIdentifier? {
      didSet { if oldValue != pasteOwner { reset() } }
    }

    struct Caret {
      weak var editor: NSTextView?
      let range: NSRange
      let value: String
    }

    var activeEditor: NSTextView? {
      guard let editor, unsafe editor.window?.firstResponder === editor,
        editor.isEditable
      else { return nil }
      return editor
    }

    func caret() -> Caret? {
      guard let editor = activeEditor else { return nil }
      return Caret(editor: editor, range: editor.selectedRange(), value: editor.string)
    }

    func stage(
      _ inputs: [ComposerAttachmentInput], at caret: Caret?, target: ComposerPasteTarget,
      state: ComposerViewState, largeText: Bool = false
    ) -> [String] {
      let original = caret?.value ?? ""
      var reserved = Set(state.attachments.map(\.title) + state.mentions)
      var staged: [String: String] = [:]
      var names: [String] = []
      var failures: [String] = []
      for input in inputs {
        do {
          let file = try input.contents()
          let name = Self.availableName(
            file.name, reserved: reserved,
            text: ([original] + state.quotes.map(\.before)).joined(separator: "\n"))
          guard let id = target.stage(name, file.mediaType, file.data, largeText) else {
            failures.append("Could not attach \(name).")
            continue
          }
          reserved.insert(name)
          names.append(name)
          staged[id] = name
        } catch {
          failures.append(error.localizedDescription)
        }
      }
      guard !names.isEmpty, let caret, let editor = caret.editor, activeEditor === editor,
        pasteOwner == target.owner,
        editor.string == original, editor.selectedRange() == caret.range,
        let selected = Range(caret.range, in: original)
      else { return failures }
      if owner != target.owner { files = [:] }
      owner = target.owner
      lastText = original
      files.merge(staged) { _, new in new }
      let prefix = original[..<selected.lowerBound].last.map { $0.isWhitespace ? "" : " " } ?? ""
      let suffix = original[selected.upperBound...].first?.isWhitespace == true ? "" : " "
      let tokens = names.map { "@" + $0 }.joined(separator: " ")
      editor.breakUndoCoalescing()
      let replacement = prefix + tokens + suffix
      editor.insertText(replacement, replacementRange: caret.range)
      lastText = editor.string
      editor.setSelectedRange(
        NSRange(location: caret.range.location + replacement.utf16.count, length: 0))
      editor.breakUndoCoalescing()
      return failures
    }

    static func availableName(_ suggested: String, reserved: Set<String>, text: String) -> String {
      let cleaned = suggested.components(separatedBy: .controlCharacters.union(.newlines))
        .joined(separator: " ").split(separator: " ").joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let original = cleaned.isEmpty ? "pasted-file" : cleaned
      let dot =
        original.lastIndex(of: ".").flatMap { $0 == original.startIndex ? nil : $0 }
        ?? original.endIndex
      var name = original
      var number = 2
      while reserved.contains(name) || !ComposerTokens.mentions(in: text, paths: [name]).isEmpty {
        name = "\(original[..<dot]) (\(number))\(original[dot...])"
        number += 1
      }
      return name
    }

    func backspace() -> Bool {
      let names = Array(files.values)
      guard !names.isEmpty, let caret = caret(), let editor = caret.editor, caret.range.length == 0,
        let insertion = Range(caret.range, in: caret.value)?.lowerBound
      else { return false }
      let characters = caret.value
      let offset = characters.distance(from: characters.startIndex, to: insertion)
      let afterSpace = characters[..<insertion].last == " "
      guard
        let token = ComposerTokens.mentions(in: characters, paths: names).first(where: {
          $0.upperBound == offset || (afterSpace && $0.upperBound == offset - 1)
        })
      else { return false }
      let start = characters.index(characters.startIndex, offsetBy: token.lowerBound)
      editor.breakUndoCoalescing()
      let replacement = NSRange(start..<insertion, in: characters)
      lastText = caret.value
      editor.insertText("", replacementRange: replacement)
      edited(editor.string, isUndoOrRedo: false)
      editor.setSelectedRange(NSRange(location: replacement.location, length: 0))
      editor.breakUndoCoalescing()
      return true
    }
  #endif
}

#if os(macOS)
  /// Images on a Mac pasteboard, for ⌘V in the composer: its editor is plain text and cannot
  /// paste an image, so the composer attaches one instead.
  enum PasteboardImages {
    /// Whether ⌘V should attach rather than paste text: some item holds an image, and any text
    /// is no more than a link (Safari copies an image with its address).
    static func shouldAttach(_ pasteboard: NSPasteboard) -> Bool {
      let items = pasteboard.pasteboardItems ?? []
      guard items.contains(where: { !imageTypes($0).isEmpty }) else { return false }
      let text = pasteboard.string(forType: .string)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
      guard let text, !text.isEmpty else { return true }
      return URL(string: text)?.scheme != nil && !text.contains(where: \.isWhitespace)
    }

    /// One provider per item holding an image, offering its image representations as read now.
    /// One another app promised but did not give fails to load, naming its format.
    static func providers(_ pasteboard: NSPasteboard) -> [NSItemProvider] {
      (pasteboard.pasteboardItems ?? []).compactMap { item in
        let types = imageTypes(item)
        guard !types.isEmpty else { return nil }
        let provider = NSItemProvider()
        for (pasteboardType, type) in types {
          let data = item.data(forType: pasteboardType)
          provider.registerDataRepresentation(for: type, visibility: .all) { completion in
            if let data {
              completion(data, nil)
            } else {
              completion(nil, MissingRepresentation(format: type.identifier))
            }
            return nil
          }
        }
        return provider
      }
    }

    struct MissingRepresentation: LocalizedError {
      let format: String
      var errorDescription: String? { "the pasteboard did not give its \(format) data" }
    }

    private static func imageTypes(
      _ item: NSPasteboardItem
    ) -> [(NSPasteboard.PasteboardType, UTType)] {
      item.types.compactMap { pasteboardType in
        guard let type = UTType(pasteboardType.rawValue), type.conforms(to: .image) else {
          return nil
        }
        return (pasteboardType, type)
      }
    }

    static func handlePaste(
      from pasteboard: NSPasteboard, paste: ([NSItemProvider]) -> Void, pasteText: (String) -> Bool
    ) -> Bool {
      let files = (pasteboard.pasteboardItems ?? []).compactMap { item -> NSItemProvider? in
        guard let value = item.string(forType: .fileURL), let url = URL(string: value),
          url.isFileURL
        else { return nil }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .fileURL, visibility: .all) { completion in
          completion(url.dataRepresentation, nil)
          return nil
        }
        return provider
      }
      if !files.isEmpty {
        paste(files)
        return true
      }
      if Self.shouldAttach(pasteboard) {
        paste(Self.providers(pasteboard))
        return true
      }

      guard let text = pasteboard.string(forType: .string) else { return false }
      return pasteText(text)
    }
  }

  extension ComposerDraftInput {
    func paste(from pasteboard: NSPasteboard) -> Bool {
      PasteboardImages.handlePaste(from: pasteboard, paste: pasteProviders) { text in
        guard state.acceptsAttachments,
          let file = PastedTextAttachment(
            text, names: actions.extras.pasteTarget == nil ? state.attachments.map(\.title) : [])
        else { return false }
        if let target = actions.extras.pasteTarget {
          return pasted.stage(
            [.data(file.data, suggestedName: file.filename, contentType: .plainText)],
            at: pasted.caret(), target: target, state: state, largeText: true
          ).isEmpty
        }
        return actions.extras.stagePastedText?(file.filename, file.data) == true

      }
    }
  }
#endif
