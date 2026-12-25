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
final class ChatDropTarget: NativeSlot {
  fileprivate var add: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  fileprivate var failure: (@MainActor (String) -> Void)?
  private var highlight: NativeView?
  private var (ctx, targeted): (NativeViewContext, Bool) = (.init(), false)
  var targetChanged: (@MainActor (Bool) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      addInteraction(UIDropInteraction(delegate: self))
    #endif
  }
  func configure(
    isEnabled: Bool, in context: NativeViewContext,
    add: (@MainActor ([ComposerAttachmentInput]) -> Void)?,
    failure: (@MainActor (String) -> Void)? = nil
  ) {
    ctx = context
    let enabled = isEnabled && add != nil
    if enabled != (self.add != nil) {
      #if os(macOS)
        if enabled { registerForDraggedTypes([.fileURL]) } else { unregisterDraggedTypes() }
      #endif
      if !enabled { mark(false) }
    }
    (self.add, self.failure) = (enabled ? add : nil, failure)
  }
  fileprivate func mark(_ value: Bool) {
    guard value != targeted else { return }
    targeted = value
    if let targetChanged {
      targetChanged(value)
      return
    }
    guard value else {
      highlight?.removeFromSuperview()
      highlight = nil
      return
    }
    let box = vCol(0, alignment: .center)
    box.backdrop = ThemeBackdrop(
      .card(tint: .accent.opacity(0.06), stroke: .accent), in: ctx, radius: Theme.Radius.large)
    box.appendSpace()
    box.append(ctx.note("Drop files here", "arrow.down.doc", color: ctx.controlAccent))
    box.appendSpace()
    box.setInteractionEnabled(false)
    let overlay = box.named("chat-drop-target")
    highlight = overlay
    addSubview(overlay)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    content?.place(in: rect)
    let inset = min(Gap.medium, min(rect.width, rect.height) / 2)
    highlight?.place(in: rect.insetBy(dx: inset, dy: inset))
  }
  #if os(macOS)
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
      let files: [ComposerAttachmentInput] = (sender.draggingPasteboard.pasteboardItems ?? [])
        .compactMap { item in
          guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL
          else { return nil }
          return .file(url: url)
        }
      guard !files.isEmpty else { return false }
      add(files)
      return true
    }
  #endif
}
#if os(iOS)
  extension ChatDropTarget: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      let types = [UTType.fileURL.identifier, UTType.image.identifier]
      return add != nil && session.hasItemsConforming(toTypeIdentifiers: types)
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
        let res = await AttachmentLoading.providers(providers)
        if !res.inputs.isEmpty { add(res.inputs) }
        if !res.failures.isEmpty { failure?(res.failures.joined(separator: "\n")) }
      }
    }
  }
#endif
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
      guard let data = try await optionalData(from: provider, type: .fileURL),
        let url = URL(dataRepresentation: data, relativeTo: nil)
      else { throw LoadError.empty(name) }
      return .file(url: url)
    }
    let types = PastedImage.readingOrder(provider.registeredContentTypes)
    let canLoadImage = provider.canLoadObject(ofClass: PlatformImage.self)
    guard !types.isEmpty || canLoadImage else { throw LoadError.unsupported(name) }
    var reasons: [String] = []
    for type in types {
      do {
        guard let bytes = try await optionalData(from: provider, type: type) else {
          throw LoadError.empty(provider.suggestedName ?? "The item")
        }
        let img = try PastedImage.normalized(bytes, type: type)
        return .data(img.data, suggestedName: img.fileName(name), contentType: img.type)
      } catch { reasons.append(error.localizedDescription) }
    }
    if canLoadImage {
      do {
        let img = try await image(from: provider)
        return .data(img.data, suggestedName: img.fileName(name), contentType: img.type)
      } catch { reasons.append(error.localizedDescription) }
    }
    throw LoadError.unreadableImage(name, reasons: reasons)
  }
  static func optionalData(from provider: NSItemProvider, type: UTType) async throws -> Data? {
    try await withCheckedThrowingContinuation { cont in
      _ = provider.loadDataRepresentation(for: type) { data, err in
        if let err { cont.resume(throwing: err) } else { cont.resume(returning: data) }
      }
    }
  }
  private static func image(from provider: NSItemProvider) async throws -> PastedImage {
    let name = provider.suggestedName ?? "The image"
    return try await withCheckedThrowingContinuation { cont in
      _ = provider.loadObject(ofClass: PlatformImage.self) { object, err in
        if let err {
          cont.resume(throwing: err)
        } else if let img = object as? PlatformImage {
          cont.resume(with: Result { try PastedImage.png(img) })
        } else {
          cont.resume(throwing: LoadError.empty(name))
        }
      }
    }
  }
}
typealias PlatformImage = NativeImage
nonisolated struct PastedImage: Sendable {
  static let sentAsIs: [UTType] = [.png, .jpeg, .gif, .webP]
  let data: Data
  let type: UTType
  static func readingOrder(_ registered: [UTType]) -> [UTType] {
    let images = registered.filter { $0.conforms(to: .image) }
    return images.filter(isSentAsIs) + images.filter { !isSentAsIs($0) }
  }
  static func normalized(_ data: Data, type: UTType) throws -> Self {
    if isSentAsIs(type) { return Self(data: data, type: type) }
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
      let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else { throw ConversionError.undecodable(type.localizedDescription ?? type.identifier) }
    let out = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
    else { throw ConversionError.unencodable }
    CGImageDestinationAddImage(dst, img, nil)
    guard CGImageDestinationFinalize(dst) else { throw ConversionError.unencodable }
    return Self(data: out as Data, type: .png)
  }
  static func png(_ image: PlatformImage) throws -> Self {
    #if os(macOS)
      guard let tiff = image.tiffRepresentation else { throw ConversionError.unencodable }
      return try normalized(tiff, type: .tiff)
    #else
      guard let data = image.pngData() else { throw ConversionError.unencodable }
      return Self(data: data, type: .png)
    #endif
  }
  func fileName(_ base: String) -> String { "\(base).\(type.preferredFilenameExtension ?? "png")" }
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
    var (name, suffix) = ("pasted-text.txt", 2)
    while names.contains(name) {
      name = "pasted-text (\(suffix)).txt"
      suffix += 1
    }
    (filename, data) = (name, Data(text.utf8))
  }
}
@Observable final class ComposerPasteReferences {
  private var owner: ObjectIdentifier?
  private var files: [String: String] = [:]
  @ObservationIgnored private var deleted: [String: (name: String, previousText: String)] = [:]
  @ObservationIgnored private var lastText = ""
  #if os(macOS)
    @ObservationIgnored weak var editor: NSTextView?
    @ObservationIgnored var pasteOwner: ObjectIdentifier? {
      didSet { if oldValue != pasteOwner { reset() } }
    }
    var hasMarkedText: Bool { activeEditor?.hasMarkedText() == true }
    struct Caret {
      weak var editor: NSTextView?
      let range: NSRange
      let value: String
    }
    var activeEditor: NSTextView? {
      guard let editor, unsafe editor.window?.firstResponder === editor, editor.isEditable
      else { return nil }
      return editor
    }
    func caret() -> Caret? {
      activeEditor.map { Caret(editor: $0, range: $0.selectedRange(), value: $0.string) }
    }
  #else
    var hasMarkedText: Bool { false }
  #endif
  func names(in tray: [DraftAttachment], target: ComposerPasteTarget?) -> [String] {
    guard owner == target?.owner, !files.isEmpty else { return [] }
    return tray.compactMap { files[$0.id] }
  }
  func reset() { (files, owner, deleted, lastText) = ([:], nil, [:], "") }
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
      (deleted[id], files[id]) = ((name, lastText), nil)
    }
    for (id, point) in deleted where value == point.previousText {
      if isUndoOrRedo { files[id] = point.name }
      deleted[id] = nil
    }
    lastText = value
  }
  func load(_ providers: [NSItemProvider], target: ComposerPasteTarget?, state: ComposerViewState)
    async -> AttachmentLoading.Result
  {
    #if os(macOS)
      guard let target else { return await AttachmentLoading.providers(providers) }
      let (insertion, result) = (caret(), await AttachmentLoading.providers(providers))
      let staged = stage(result.inputs, at: insertion, target: target, state: state)
      return AttachmentLoading.Result(failures: result.failures + staged)
    #else
      await AttachmentLoading.providers(providers)
    #endif
  }
  #if os(macOS)
    func stage(
      _ inputs: [ComposerAttachmentInput], at caret: Caret?, target: ComposerPasteTarget,
      state: ComposerViewState, largeText: Bool = false
    ) -> [String] {
      let original = caret?.value ?? ""
      var reserved = Set(state.attachments.map(\.title) + state.mentions)
      var (staged, names, failures) = ([String: String](), [String](), [String]())
      let combined = ([original] + state.quotes.map(\.before)).joined(separator: "\n")
      for input in inputs {
        do {
          let file = try input.contents()
          let name = Self.availableName(file.name, reserved: reserved, text: combined)
          guard let id = target.stage(name, file.mediaType, file.data, largeText) else {
            failures.append("Could not attach \(name).")
            continue
          }
          reserved.insert(name)
          names.append(name)
          staged[id] = name
        } catch { failures.append(error.localizedDescription) }
      }
      guard !names.isEmpty, let caret, let editor = caret.editor, activeEditor === editor,
        pasteOwner == target.owner, editor.string == original,
        editor.selectedRange() == caret.range, let selected = Range(caret.range, in: original)
      else { return failures }
      if owner != target.owner { files = [:] }
      (owner, lastText) = (target.owner, original)
      files.merge(staged) { _, new in new }
      let prefix = original[..<selected.lowerBound].last.map { $0.isWhitespace ? "" : " " } ?? ""
      let suffix = original[selected.upperBound...].first?.isWhitespace == true ? "" : " "
      let text = prefix + names.map { "@" + $0 }.joined(separator: " ") + suffix
      editor.breakUndoCoalescing()
      editor.insertText(text, replacementRange: caret.range)
      lastText = editor.string
      editor.setSelectedRange(NSRange(location: caret.range.location + text.utf16.count, length: 0))
      editor.breakUndoCoalescing()
      return failures
    }
    static func availableName(_ suggested: String, reserved: Set<String>, text: String) -> String {
      let cleaned = suggested.components(separatedBy: .controlCharacters.union(.newlines))
        .joined(separator: " ").split(separator: " ").joined(separator: " ").trimmed
      let original = cleaned.isEmpty ? "pasted-file" : cleaned
      let dot =
        original.lastIndex(of: ".").flatMap { $0 == original.startIndex ? nil : $0 }
        ?? original.endIndex
      var (name, num) = (original, 2)
      while reserved.contains(name) || !ComposerTokens.mentions(in: text, paths: [name]).isEmpty {
        name = "\(original[..<dot]) (\(num))\(original[dot...])"
        num += 1
      }
      return name
    }
    func backspace() -> Bool {
      let names = Array(files.values)
      guard !names.isEmpty, let caret = caret(), let editor = caret.editor, caret.range.length == 0,
        let insertion = Range(caret.range, in: caret.value)?.lowerBound
      else { return false }
      let chars = caret.value
      let offset = chars.distance(from: chars.startIndex, to: insertion)
      let afterSpace = chars[..<insertion].last == " "
      guard
        let token = ComposerTokens.mentions(in: chars, paths: names).first(where: {
          $0.upperBound == offset || (afterSpace && $0.upperBound == offset - 1)
        })
      else { return false }
      let range = NSRange(
        chars.index(chars.startIndex, offsetBy: token.lowerBound)..<insertion, in: chars)
      editor.breakUndoCoalescing()
      lastText = caret.value
      editor.insertText("", replacementRange: range)
      edited(editor.string, isUndoOrRedo: false)
      editor.setSelectedRange(NSRange(location: range.location, length: 0))
      editor.breakUndoCoalescing()
      return true
    }
  #endif
}
#if os(macOS)
  enum PasteboardImages {
    static func shouldAttach(_ pasteboard: NSPasteboard) -> Bool {
      let items = pasteboard.pasteboardItems ?? []
      guard items.contains(where: { !imageTypes($0).isEmpty }) else { return false }
      guard let text = pasteboard.string(forType: .string)?.trimmed, !text.isEmpty else {
        return true
      }
      return URL(string: text)?.scheme != nil && !text.contains(where: \.isWhitespace)
    }
    private static func register(_ provider: NSItemProvider, type: UTType, data: Data?) {
      provider.registerDataRepresentation(for: type, visibility: .all) { done in
        done(data, data == nil ? MissingRepresentation(format: type.identifier) : nil)
        return nil
      }
    }
    static func providers(_ pasteboard: NSPasteboard) -> [NSItemProvider] {
      (pasteboard.pasteboardItems ?? []).compactMap { item in
        let types = imageTypes(item)
        guard !types.isEmpty else { return nil }
        let provider = NSItemProvider()
        for (pbType, type) in types {
          register(provider, type: type, data: item.data(forType: pbType))
        }
        return provider
      }
    }
    struct MissingRepresentation: LocalizedError {
      let format: String
      var errorDescription: String? { "the pasteboard did not give its \(format) data" }
    }
    private static func imageTypes(_ item: NSPasteboardItem) -> [(
      NSPasteboard.PasteboardType, UTType
    )] {
      item.types.compactMap { pbType in
        UTType(pbType.rawValue).flatMap { $0.conforms(to: .image) ? (pbType, $0) : nil }
      }
    }
    static func handlePaste(
      from pasteboard: NSPasteboard, paste: ([NSItemProvider]) -> Void, pasteText: (String) -> Bool
    ) -> Bool {
      let files = (pasteboard.pasteboardItems ?? []).compactMap { item -> NSItemProvider? in
        guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL
        else { return nil }
        let provider = NSItemProvider()
        register(provider, type: .fileURL, data: url.dataRepresentation)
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
      return pasteboard.string(forType: .string).map(pasteText) ?? false
    }
  }
  extension ComposerEditing {
    func paste(from pasteboard: NSPasteboard) -> Bool {
      PasteboardImages.handlePaste(from: pasteboard, paste: load) { text in
        let names = actions.extras.pasteTarget == nil ? state.attachments.map(\.title) : []
        guard state.acceptsAttachments, let file = PastedTextAttachment(text, names: names)
        else { return false }
        if let target = actions.extras.pasteTarget {
          let input = ComposerAttachmentInput.data(
            file.data, suggestedName: file.filename, contentType: .plainText)
          return pasted.stage(
            [input], at: pasted.caret(), target: target, state: state, largeText: true
          ).isEmpty
        }
        return actions.extras.stagePastedText?(file.filename, file.data) == true
      }
    }
  }
#endif
