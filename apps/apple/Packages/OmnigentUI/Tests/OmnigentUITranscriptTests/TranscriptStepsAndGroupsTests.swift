#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Whether the turn is still on a fold's steps.
  @MainActor @Observable
  private final class FoldTurn {
    var isLive = true
  }

  /// The sizes two reveals took.
  @MainActor
  private final class RevealedSizes {
    var half: CGSize?
    var empty: CGSize?
  }

  private struct FoldHost: View {
    let turn: FoldTurn
    let item: TranscriptItem

    var body: some View {
      WorkedFold(items: [item], isLive: turn.isLive, duration: nil, decorations: [:])
    }
  }

  @Suite("Worked folds, diffs and sub-agents", .serialized)
  @MainActor
  struct TranscriptStepsAndGroupsTests {
    private let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    // MARK: Worked folds

    @Test("Clicking a settled turn's Worked header opens its steps, and again folds them")
    func workedFold() throws {
      let item = TranscriptItem.activity(TranscriptFixture.activityRow(.error, title: "A step"))
      let screen = transcriptScreen(
        WorkedFold(items: [item], isLive: false, duration: 12, decorations: [:]))
      defer { screen.close() }
      #expect(try !screen.shows("A step"))
      try screen.clickControl(at: 0)
      #expect(try screen.shows("A step"))
      try screen.clickControl(at: 0)
      #expect(try !screen.shows("A step"))
    }

    @Test("Steps the turn has finished close by themselves; ones the reader opened stay open")
    func foldFollowsTheTurnUnlessTheReaderChose() async throws {
      let item = TranscriptItem.activity(TranscriptFixture.activityRow(.error, title: "A step"))
      let turn = FoldTurn()
      let screen = transcriptScreen(FoldHost(turn: turn, item: item))
      defer { screen.close() }
      #expect(try screen.shows("A step"), "open while the turn is on these steps")

      turn.isLive = false
      #expect(try await screen.waitUntil { try !screen.shows("A step") }, "closed once done")

      try screen.clickControl(at: 0)
      #expect(try await screen.waitUntil { try screen.shows("A step") })
      turn.isLive = true
      turn.isLive = false
      try await letTasksRun(screen, milliseconds: 400)
      #expect(try screen.shows("A step"), "the reader's choice outlasts the turn's")
    }

    @Test("A reveal shows its content by height, a part at a time")
    func revealLayout() {
      var layout = RevealLayout(progress: 0.25)
      #expect(layout.animatableData == 0.25)
      layout.animatableData = 0.5
      let sizes = RevealedSizes()
      let screen = OffscreenWindow(
        VStack {
          layout { Color.clear.frame(width: 100, height: 80) }
            .onGeometryChange(for: CGSize.self) {
              $0.size
            } action: {
              sizes.half = $0
            }
          RevealLayout(progress: 1) {}
            .onGeometryChange(for: CGSize.self) {
              $0.size
            } action: {
              sizes.empty = $0
            }
        }, width: 200, height: 200)
      defer { screen.close() }
      screen.settle()
      #expect(sizes.half == CGSize(width: 100, height: 40))
      #expect(sizes.empty == .zero)
    }

    // MARK: Diffs

    private func longDiff(_ count: Int) -> DiffSummary {
      DiffSummary(
        files: ["a.swift"], added: count, removed: 0,
        lines: (0..<count).map { DiffSummary.Line(kind: .added, text: "+line \($0)") })
    }

    @Test("A long diff stops at the limit and says how much is left, or offers the rest")
    func longDiffFolds() throws {
      let named = transcriptScreen(DiffView(diff: longDiff(5), maxLines: 2))
      defer { named.close() }
      #expect(try named.shows("3 more lines"))
      #expect(try !named.shows("+line 2"))

      let log = self.log
      let offered = transcriptScreen(
        DiffView(diff: longDiff(5), maxLines: 2, showAll: { log.add("show all") }))
      defer { offered.close() }
      try offered.clickElement("preview-show-all")
      #expect(log.entries == ["show all"])
      try offered.withAccessibilityTree {
        let element = try offered.accessibilityElement("preview-show-all")
        let button = try #require(element as? NSButtonCell)
        #expect(button.accessibilityPerformPress())
      }
      #expect(log.entries == ["show all", "show all"])

      let wrapped = transcriptScreen(DiffView(diff: longDiff(1), wrapsLines: true).fixedSize())
      defer { wrapped.close() }
      let lines = try #require(wrapped.allViews.compactMap { $0 as? InnerScrollView }.first)
      #expect(lines.bounds.width > 0 && lines.bounds.height > 0)
      #expect(try wrapped.shows("+line 0"))
    }

    @Test("A diff keeps an exact multiline selection across wrapping and copies its entire patch")
    func diffSelectionAndCopy() throws {
      let lines: [DiffSummary.Line] = [
        .init(kind: .header, text: "@@ changes @@"), .init(kind: .removed, text: "-old 🧪"),
        .init(kind: .added, text: "+new value"), .init(kind: .context, text: ""),
        .init(kind: .context, text: " omitted context"),
      ]
      let diff = DiffSummary(files: ["sample.swift"], added: 1, removed: 1, lines: lines)
      let screen = OffscreenWindow(
        DiffView(diff: diff, maxLines: 4, codeFont: .system(size: 19, design: .monospaced)),
        width: 370, height: 220)
      defer { screen.close() }
      let text = try #require(
        screen.allViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "transcript-diff-lines"
        })
      #expect(text.isSelectable && !text.isEditable)
      #expect(text.accessibilityValue() == text.string)
      #expect(text.string == lines.prefix(4).map(\.text).joined(separator: "\n"))
      let value = unsafe text.attributedString().attribute(.font, at: 0, effectiveRange: nil)
      let font = try #require(value as? NSFont)
      #expect(abs(font.pointSize - 19) < 0.01)
      let selected = "-old 🧪\n+new"
      let selectedRange = try #require(text.string.range(of: selected))
      let range = NSRange(selectedRange, in: text.string)
      #expect(screen.window.makeFirstResponder(text))
      text.setSelectedRange(range)
      let pasteboard = SystemSideEffects.pasteboard
      #expect(text.writeSelection(to: pasteboard, types: text.writablePasteboardTypes))
      #expect(pasteboard.string(forType: .string) == selected)
      screen.host.rootView = DiffView(
        diff: diff, maxLines: 4, codeFont: .system(size: 21), wrapsLines: true)
      screen.settle()
      #expect(text.selectedRange() == range)
      #expect(screen.window.firstResponder === text)
      try screen.withAccessibilityTree {
        let element = try screen.accessibilityElement("copy-diff")
        let button = try #require(element as? NSButtonCell)
        #expect(button.accessibilityPerformPress())
      }
      #expect(pasteboard.string(forType: .string) == lines.map(\.text).joined(separator: "\n"))
    }

    @Test("Wide diff lines own horizontal scrolls and vertical scrolls reach the transcript")
    func diffWheelAndWrapping() throws {
      let text = "+" + String(repeating: "identifier ", count: 28)
      let diff = DiffSummary(
        files: [], added: 1, removed: 0, lines: [.init(kind: .added, text: text)])
      let screen = OffscreenWindow(DiffView(diff: diff), width: 300, height: 180)
      defer { screen.close() }
      let view = try #require(
        screen.allViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "transcript-diff-lines"
        })
      let inner = try #require(view.enclosingScrollView as? InnerScrollView)
      func wheel(_ across: Int32, _ down: Int32) throws -> NSEvent {
        let event = try #require(
          CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
            wheel2: across,
            wheel3: 0))
        return try #require(NSEvent(cgEvent: event))
      }
      let short = inner.bounds.height
      #expect(view.bounds.width > inner.contentView.bounds.width + 50)
      #expect(inner.accepts(try wheel(-40, 0)))
      #expect(try !inner.accepts(wheel(0, -40)))
      screen.host.rootView = DiffView(diff: diff, wrapsLines: true)
      screen.settle()
      #expect(!inner.hasHorizontalScroller)
      #expect(view.bounds.width <= inner.contentView.bounds.width + 0.5)
      #expect(inner.bounds.height > short + 5)
      #expect(try !inner.accepts(wheel(-40, 0)))
    }

    @Test("The diff tints both gutters of added and removed lines and leaves context clear")
    func diffBandColors() throws {
      let lines: [DiffSummary.Line] = [
        .init(kind: .added, text: "+new"), .init(kind: .removed, text: "-old"),
        .init(kind: .context, text: " context"),
      ]
      let diff = DiffSummary(files: [], added: 1, removed: 1, lines: lines)
      let screen = OffscreenWindow(DiffView(diff: diff, wrapsLines: true), width: 300, height: 160)
      defer { screen.close() }
      let text = try #require(
        screen.allViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "transcript-diff-lines"
        })
      let bitmap = try #require(text.bitmapImageRepForCachingDisplay(in: text.bounds))
      text.cacheDisplay(in: text.bounds, to: bitmap)
      let layoutManager = unsafe text.layoutManager
      let textContainer = unsafe text.textContainer
      let layout = try #require(layoutManager)
      let container = try #require(textContainer)
      func tint(of line: DiffSummary.Line, pixel: Int) throws -> NSColor {
        let match = try #require(text.string.range(of: line.text))
        let characters = NSRange(match, in: text.string)
        let glyphs = unsafe layout.glyphRange(
          forCharacterRange: characters, actualCharacterRange: nil)
        let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
        let fraction = (text.textContainerOrigin.y + bounds.midY) / text.bounds.height
        return try #require(
          bitmap.colorAt(x: pixel, y: Int(fraction * CGFloat(bitmap.pixelsHigh)))?.usingColorSpace(
            .sRGB))
      }
      for pixel in [2, bitmap.pixelsWide - 3] {
        let added = try tint(of: lines[0], pixel: pixel)
        let removed = try tint(of: lines[1], pixel: pixel)
        let context = try tint(of: lines[2], pixel: pixel)
        #expect(
          added.greenComponent > added.redComponent && added.alphaComponent > context.alphaComponent
        )
        #expect(
          removed.redComponent > removed.greenComponent
            && removed.alphaComponent > context.alphaComponent)
      }
    }

    @Test("A write's arguments show as the file's diff instead of raw arguments")
    func editDiffStandsIn() throws {
      let arguments = #"{"file_path":"a.txt","content":"hello"}"#
      let call = TranscriptFixture.toolCall(
        "call", title: "Write",
        details: [DetailSection(id: "arguments", title: "Arguments", text: arguments, isCode: true)]
      )
      let result = TranscriptFixture.toolResult(
        "result", callID: "call", output: #"{"created": true}"#)
      let screen = transcriptScreen(ToolRowView(entry: ToolEntry(call: call, result: result)))
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(try screen.shows("+hello"))
      #expect(try !screen.shows("Arguments"))
    }

    @Test("The step's context menu copies its input and output")
    func toolContextMenu() throws {
      let entry = ToolEntry(
        call: TranscriptFixture.toolCall("call", summary: "ls -la"),
        result: TranscriptFixture.toolResult("result", callID: "call", output: "total 0"))
      let screen = transcriptScreen(ToolRowView(entry: entry))
      defer { screen.close() }
      let menu = try #require(try screen.firstContextMenu())
      try screen.choose("Copy Input", in: menu)
      #expect(copiedText() == "ls -la")
      let again = try #require(try screen.firstContextMenu())
      try screen.choose("Copy Output", in: again)
      #expect(copiedText() == "total 0")
    }

    @Test("A cancelled step isn't drawn as finished")
    func cancelledStep() throws {
      let screen = transcriptScreen(
        ActivityStatusView(isRunning: false, isFailure: false, status: "Cancelled"))
      defer { screen.close() }
      #expect(screen.controlFrames.isEmpty)
    }

    // MARK: Sub-agents

    @Test("A sub-agent's request shows inline with the parent's own")
    func subagentRequestInline() throws {
      let state = PreviewData.subagentConversation
      let screen = transcriptScreen(
        TranscriptView(state: state, actions: ConversationActions(respond: { _, _ in })),
        height: 900)
      defer { screen.close() }
      screen.settle(0.3)
      #expect(try screen.shows("migrate --check"), "the blocked child's request")
    }
  }
#endif
