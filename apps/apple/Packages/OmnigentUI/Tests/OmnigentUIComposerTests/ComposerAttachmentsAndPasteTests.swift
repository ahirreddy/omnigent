import enum OmnigentCoreFFI.AttachmentKind
import struct OmnigentCoreFFI.Attachment
import struct OmnigentCoreFFI.SlashCommand
import CoreGraphics
import Foundation
import ImageIO
import OmnigentPlatform
import Testing
import UniformTypeIdentifiers

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("Uploaded image previews")
@MainActor
struct AttachmentPreviewTests {
  static let bytes = Data([1, 2, 3])

  private final class Reads {
    var references: [String] = []
  }

  @Test("each reference is read once, cached, invalidated on reader swap, and retried on failure")
  func cachingAndInvalidation() async throws {
    let reads = Reads()
    let previews = AttachmentPreviews { reference in
      reads.references.append(reference)
      return Self.bytes
    }
    async let first = previews.data(for: "file_1")
    async let second = previews.data(for: "file_1")
    let (firstData, secondData) = try await (first, second)
    #expect(firstData == Self.bytes && secondData == Self.bytes)
    _ = try await previews.data(for: "file_1")
    #expect(reads.references == ["file_1"])

    previews.invalidate()
    await #expect(throws: CancellationError.self) { try await previews.data(for: "file_1") }

    struct Offline: Error {}
    let failedReads = Reads()
    let failing = AttachmentPreviews { reference in
      failedReads.references.append(reference)
      throw Offline()
    }
    await #expect(throws: Offline.self) { try await failing.data(for: "file_1") }
    await #expect(throws: Offline.self) { try await failing.data(for: "file_1") }
    #expect(failedReads.references.count == 2)
  }

  @Test("images with a session reference preview while unresolvable files and images stay chips")
  func previewable() {
    #expect(
      Attachment(id: "a", kind: .image, title: "a.png", reference: "file_1").previewableImage
        == "file_1")
    #expect(
      Attachment(id: "b", kind: .image, title: "b.png", isEmbedded: true).previewableImage == nil)
    #expect(
      Attachment(id: "d", kind: .image, title: "d.png", reference: "message-image/msg_a/2",
        isEmbedded: true).previewableImage == "message-image/msg_a/2")
    #expect(
      Attachment(id: "c", kind: .file, title: "c.pdf", reference: "file_2").previewableImage == nil)
  }
}

@Suite("Pasted images become image attachments")
struct PastedImageTests {
  private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47])
  private static let pixel = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="
  )

  private static func encodedImage(_ type: UTType) throws -> Data {
    let png = try #require(pixel)
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private static func provider(
    _ types: [UTType], failing: Set<UTType>, data: @escaping @Sendable (UTType) -> Data
  ) -> NSItemProvider {
    let provider = NSItemProvider()
    for type in types {
      provider.registerDataRepresentation(for: type, visibility: .all) { completion in
        if failing.contains(type) {
          completion(nil, CocoaError(.fileReadUnknown))
        } else {
          completion(data(type), nil)
        }
        return nil
      }
    }
    return provider
  }

  @Test("Reading order, format normalization and undecodable bytes")
  func normalization() throws {
    #expect(
      PastedImage.readingOrder([.tiff, .plainText, .jpeg, .heic, .png])
        == [.jpeg, .png, .tiff, .heic])

    let png = try Self.encodedImage(.png)
    let kept = try PastedImage.normalized(png, type: .png)
    #expect(kept.data == png && kept.type == .png)

    for type in [UTType.tiff, .heic] {
      let converted = try PastedImage.normalized(try Self.encodedImage(type), type: type)
      #expect(converted.type == .png && converted.data.prefix(4) == Self.pngSignature)
    }

    #expect(throws: PastedImage.ConversionError.self) {
      try PastedImage.normalized(Data("not an image".utf8), type: .tiff)
    }
  }

  @Test("Failing representations fall back and total failure reports each reason")
  func fallbackAndFailure() async throws {
    let tiff = try Self.encodedImage(.tiff)
    let fallback = Self.provider([.png, .tiff], failing: [.png]) { _ in tiff }
    let input = try await ItemProviderLoader.load(fallback, index: 0)
    guard case .data(let data, let name, let type) = input else {
      Issue.record("expected image data, got \(input)")
      return
    }
    #expect(type == .png && name == "Pasted item 1.png" && data.prefix(4) == Self.pngSignature)

    let broken = Self.provider([.png, .jpeg], failing: [.png, .jpeg]) { _ in Data() }
    do {
      let unexpected = try await ItemProviderLoader.load(broken, index: 2)
      Issue.record("expected a failure, got \(unexpected)")
    } catch {
      let message = error.localizedDescription
      #expect(message.hasPrefix("Pasted item 3 could not be read as an image"))
      #expect(message.components(separatedBy: ";").count == 3)
    }
  }
}

#if os(macOS)
  @Suite("Composer: attachments, paths, quotes and notices", .serialized)
  @MainActor
  struct ComposerAccessoryTests {
    private let log = ComposerActionLog()

    private func open(
      draft: String = "", _ change: (inout ComposerViewState) -> Void
    ) -> OffscreenWindow<NSView> {
      var state = ComposerViewState()
      change(&state)
      return openComposer(ComposerScreenModel(draft: draft, state: state), log.actions)
    }

    @Test("attachments show states, can be removed/retried, and alone allow sending")
    func attachmentLifecycle() throws {
      let screen = open {
        $0.attachments = [
          DraftAttachment(id: "ready", title: "ready.png", kind: .image, state: .ready),
          DraftAttachment(id: "up", title: "a", kind: .file, state: .uploading(progress: 0.25)),
          DraftAttachment(id: "bad", title: "b", kind: .file, state: .failed(message: "Refused")),
        ]
      }
      defer { screen.close() }
      for id in ["draft-attachment-remove-up", "draft-attachment-retry-bad"] {
        let frame = try screen.withAccessibilityTree { try screen.accessibilityFrame(id) }
        try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      }
      #expect(log.events == ["removeAttachment:up", "retryAttachment:bad"])

      log.events = []
      let readyScreen = open {
        $0.attachments = [DraftAttachment(id: "a", title: "a.png", kind: .image, state: .ready)]
      }
      defer { readyScreen.close() }
      try readyScreen.pressReturn()
      #expect(log.events == ["send"])
    }

    @Test("an @ path chip can be removed and is enough to send")
    func mentions() throws {
      let screen = open { $0.mentions = ["src/main.swift", "docs/"] }
      defer { screen.close() }
      #expect(try screen.shows("src/main.swift"))
      try screen.tapButton(1)
      #expect(log.events == ["removeMention:docs/"])
      try screen.pressReturn()
      #expect(log.events.last == "send")
    }

    @Test("quotes can be removed and edited when available, and stay disabled when unavailable")
    func quotes() throws {
      let screen = open {
        $0.quotes = [ComposerQuote(text: "quoted"), ComposerQuote(before: "lead", text: "again")]
      }
      defer { screen.close() }
      #expect(try screen.shows("quoted"))
      try screen.tapButton(0)
      #expect(log.events == ["removeQuote:0"])
      log.events = []
      try screen.type("x", intoField: 0)
      #expect(log.events.first?.hasPrefix("lead:1:") == true)

      let locked = open {
        $0.quotes = [ComposerQuote(text: "quoted")]
        $0.availability = .unavailable(reason: "Archived")
      }
      defer { locked.close() }
      let buttons = locked.allViews.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }
      #expect(!buttons.isEmpty && buttons.allSatisfy { !$0.isEnabled })
    }

    @Test("command notices dismiss on click or Esc before stopping, and broken streams offer Reconnect")
    func noticesAndConnection() throws {
      var state = ComposerViewState()
      state.isRunning = true
      state.commandNotice = "Usage: /help"
      let model = ComposerScreenModel(state: state)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressEscape()
      #expect(log.events == ["dismissNotice"])
      model.state.commandNotice = nil
      screen.settle()
      try screen.pressEscape()
      #expect(log.events == ["dismissNotice", "stop"])

      log.events = []
      let failed = open {
        $0.connection = ComposerConnectionNotice(message: "Disconnected", isFailure: true)
      }
      defer { failed.close() }
      #expect(try failed.shows("Disconnected"))
      try failed.tapButton(1)
      #expect(log.events == ["reconnect"])
    }
  }

  @Suite("Composer: paste", .serialized)
  @MainActor
  struct ComposerPasteTests {
    private let log = ComposerActionLog()

    private static func png() throws -> Data {
      let image = NSImage(size: CGSize(width: 2, height: 2), flipped: false) { rect in
        NSColor.red.setFill()
        rect.fill()
        return true
      }
      let tiff = try #require(image.tiffRepresentation)
      let bitmap = try #require(NSBitmapImageRep(data: tiff))
      return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    private func pressCommandV(_ screen: OffscreenWindow<NSView>) async throws {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
          windowNumber: screen.window.windowNumber, context: nil, characters: "v",
          charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
      NSApp.sendEvent(event)
      await screen.drainTasks()
    }

    private func clipboard(
      _ data: Data?, type: NSPasteboard.PasteboardType = .png, text: String? = nil
    ) {
      SystemSideEffects.reset()
      let pasteboard = SystemSideEffects.pasteboard
      pasteboard.clearContents()
      let item = NSPasteboardItem()
      if let data { item.setData(data, forType: type) }
      if let text { item.setString(text, forType: .string) }
      pasteboard.writeObjects([item])
    }

    @Test("Command-V attaches clipboard images, reports unreadable/disallowed pastes, and leaves text")
    func pasteFlows() async throws {
      let screen = openComposer(ComposerScreenModel(state: ComposerViewState()), log.actions)
      defer { screen.close() }
      clipboard(try Self.png())
      try await pressCommandV(screen)
      #expect(log.attachments.count == 1)

      log.attachments = []
      clipboard(Data([1, 2, 3]), type: .tiff)
      try await pressCommandV(screen)
      #expect(try log.attachments.isEmpty && screen.shows("could not be read as an image"))
      try screen.tapButton(1)
      #expect(try !screen.shows("could not be read as an image"))

      var locked = ComposerViewState()
      locked.acceptsAttachments = false
      let lockedScreen = openComposer(ComposerScreenModel(state: locked), log.actions)
      defer { lockedScreen.close() }
      clipboard(try Self.png())
      try await pressCommandV(lockedScreen)
      #expect(try log.attachments.isEmpty && lockedScreen.shows("can't take attachments right now."))
    }

    @Test("Pasteboard image decision, large text file staging, and item provider loading")
    func pasteHelpers() async throws {
      let png = try Self.png()
      clipboard(png, text: "a whole sentence here")
      #expect(!PasteboardImages.shouldAttach(SystemSideEffects.pasteboard))
      clipboard(png, text: "https://example.com/a.png")
      #expect(PasteboardImages.shouldAttach(SystemSideEffects.pasteboard))

      let lines = String(repeating: "word\r\n", count: 39)
      #expect(PastedTextAttachment(lines, names: []) == nil)
      let file = try #require(
        PastedTextAttachment(
          lines + "last", names: ["pasted-text.txt", "pasted-text (2).txt"]))
      #expect(file.filename == "pasted-text (3).txt")

      let url = URL(filePath: "/tmp/a.txt")
      let provider = NSItemProvider()
      provider.registerDataRepresentation(for: .fileURL, visibility: .all) { done in
        done(url.dataRepresentation, nil)
        return nil
      }
      if case .file(let loaded) = try await ItemProviderLoader.load(provider, index: 0) {
        #expect(loaded == url)
      } else {
        Issue.record("expected file URL")
      }
    }
  }

  @Suite("Composer: queue", .serialized)
  @MainActor
  struct ComposerQueueTests {
    private let log = ComposerActionLog()
    private static let two = [
      QueuedMessage(id: "one", text: "first"), QueuedMessage(id: "two", text: "second"),
    ]

    private func open(
      _ queue: [QueuedMessage], running: Bool = true, canSteer: Bool = true
    ) -> OffscreenWindow<NSView> {
      let state = ComposerViewState(isRunning: running, queue: queue, canSteer: canSteer)
      return openComposer(ComposerScreenModel(state: state), log.actions)
    }

    private func center(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    @Test("Send now, Remove, Retry, Waiting and Sending row controls follow message and turn state")
    func rowControlsAndStates() throws {
      let screen = open(Self.two)
      defer { screen.close() }
      #expect(try screen.shows("2 messages"))
      try screen.tapButton(4)
      try screen.tapButton(5)
      try screen.tapButton(1)
      #expect(log.events == ["sendNow:two", "remove:two", "sendNow:one"])

      log.events = []
      let mixed = open([
        QueuedMessage(id: "bad", text: "b", state: .failed(message: "Offline")),
        QueuedMessage(id: "wait", text: "w", state: .waitingForHost),
      ])
      defer { mixed.close() }
      #expect(try mixed.shows("Retry") && mixed.shows("Waiting for host"))
      try mixed.tapButton(1)
      #expect(log.events == ["sendNow:bad"])

      let sending = open([QueuedMessage(id: "going", text: "g", state: .sending)])
      defer { sending.close() }
      #expect(try sending.shows("Sending") && !(try sending.shownText().contains("Remove")))

      let blocked = open(Self.two, canSteer: false)
      defer { blocked.close() }
      #expect(try !blocked.shows("Send now"))
      let idle = open(Self.two, running: false, canSteer: false)
      defer { idle.close() }
      #expect(try idle.shows("Send now"))
    }

    @Test("Inline queue edit saves trimmed text on button or Return, cancels on Esc, and allows file-only messages")
    func inlineEdit() throws {
      let screen = open([QueuedMessage(id: "one", text: "first")])
      defer { screen.close() }
      try screen.clickElement("queued-edit-one")
      try screen.type("  more ", intoField: 0)
      try screen.clickElement("queued-edit-save-one")
      #expect(log.events.count == 1 && log.events.first?.hasPrefix("edit:one:") == true)
      #expect(log.events.first?.hasSuffix(" ") == false)

      log.events = []
      var state = ComposerViewState()
      state.queue = [QueuedMessage(id: "one", text: "first")]
      let model = ComposerScreenModel(draft: "draft", state: state)
      let escScreen = openComposer(model, log.actions)
      defer { escScreen.close() }
      try escScreen.tapButton(0)
      try escScreen.pressEscape()
      #expect(log.events.isEmpty && model.draft == "draft")

      let files = open([
        QueuedMessage(
          id: "two", text: "",
          files: [QueuedMessage.File(name: "a.png", isImage: true)], mentions: ["main.swift"])
      ])
      defer { files.close() }
      try files.tapButton(0)
      try files.pressReturn()
      #expect(log.events == ["edit:two:"])
    }

    @Test("Queue context menu reorders messages and omits move actions when unavailable")
    func contextMenuReorder() throws {
      let screen = open(Self.two)
      defer { screen.close() }
      let frames = screen.buttons
      let first = try #require(try screen.contextMenu(at: center(frames[0])))
      #expect(first.items.first { $0.title == "Move Up" }?.isEnabled == false)
      try screen.choose("Move Down", in: first)
      let second = try #require(try screen.contextMenu(at: center(frames[3])))
      #expect(second.items.first { $0.title == "Move Down" }?.isEnabled == false)
      try screen.choose("Move Up", in: second)
      #expect(log.events == ["move:[0]:2", "move:[1]:0"])

      var actions = log.actions
      actions.extras.moveQueued = nil
      let noMove = openComposer(ComposerScreenModel(state: ComposerViewState(queue: Self.two)), actions)
      defer { noMove.close() }
      let menu = try #require(try noMove.contextMenu(at: center(noMove.buttons[0])))
      #expect(!menuTitles(menu).contains("Move Up") && menuTitles(menu).contains("Remove"))
    }
  }
#endif
