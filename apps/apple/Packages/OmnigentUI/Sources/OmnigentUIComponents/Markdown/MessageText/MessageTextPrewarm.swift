import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated extension MessageTextTypesetMath {
  func cachedInlineMath(for spans: [String], bodySize: CGFloat) -> [String: RenderedRichBlock] {
    Dictionary(uniqueKeysWithValues: spans.compactMap { tex in
      image(for: RichBlockRequest(kind: .math(display: false, size: bodySize), source: tex))
        .map { (tex, $0) }
    })
  }
}

nonisolated private struct MessageTextPrewarmStore: Sendable {
  let documents: MessageTextDocuments
  let rasters: MessageTextRasters
  let sizes: MessageTextSizes
  static let defaultWorkers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))

  func rasterizeIfNeeded(
    _ document: MessageTextDocument, width: CGFloat, scale: CGFloat, style: MessageTextRasterStyle
  ) {
    let key = MessageTextRasterKey(document: document.serial, width: width, scale: scale)
    guard !rasters.contains(key) else { return }
    let raster = MessageTextRaster.make(document.run, width: width, scale: scale, style: style)
    rasters.store(raster, for: key)
    sizes.store(raster.size, document: document.serial, width: width)
  }

  func prepareDocument(
    text: String, piece: MessageTextPiece, blocks: [MarkdownBlock], palette: MessageTextPalette,
    draws: Bool, separatesTable: Bool = false, postBuild: (MessageTextDocument) -> Void = { _ in }
  ) -> MessageTextDocument {
    let style = palette.style
    let math = MessageTextTypesetMath.shared.cachedInlineMath(
      for: piece.inlineMath, bodySize: style.ramp.body)
    let key = MessageTextDocumentKey(
      text: text, piece: piece.id, style: style, linked: [], math: math.keys.sorted(),
      separatesTable: separatesTable)
    return documents.prepare(for: key, forDisplay: draws) {
      var builder = MessageTextBuilder(palette: palette)
      builder.typesetMath = math
      let built = builder.document(blocks)
      postBuild(built)
      return built
    }
  }
}

nonisolated final class MessageTextPrewarmQueue<Context: Sendable>: Sendable {
  private struct State {
    var context: Context?
    var offered: [String] = []
    var pending: [String] = []
    var wanted: [(text: String, position: Double)] = []
    var running: Set<String> = []
    var requestedWhileRunning: [String: Double] = [:]
    var done: [String: Bool] = [:]
    var focus: Double = 0
    var direction = 0
    var workers = 0
    var offeredWorkers = 0
    var generation = 0

    mutating func request(_ text: String, at position: Double, limit: Int) {
      if running.contains(text) {
        requestedWhileRunning[text] = position
      } else if let index = wanted.firstIndex(where: { $0.text == text }) {
        wanted[index].position = position
      } else {
        wanted.append((text, position))
        if wanted.count > limit { wanted.removeFirst() }
      }
    }
  }

  private let limit: Int
  private let workerLimit: Int
  private let state = Mutex(State())
  private let prepare: @Sendable (String, _ wanted: Bool, Context) -> Void

  init(
    limit: Int, workers: Int = 1,
    prepare: @escaping @Sendable (String, _ wanted: Bool, Context) -> Void
  ) {
    (self.limit, workerLimit) = (limit, max(1, workers))
    self.prepare = prepare
  }

  var context: Context? { state.withLock { $0.context } }
  var pendingTexts: [String] {
    state.withLock { state in
      state.wanted.sorted {
        Self.distance($0.position, state.focus, state.direction)
          < Self.distance($1.position, state.focus, state.direction)
      }.map(\.text) + state.pending
    }
  }

  func setContext(_ context: Context, isSame: (Context) -> Bool) {
    run(
      state.withLock { state in
        if let current = state.context, isSame(current) { return 0 }
        (state.context, state.pending, state.done) = (context, state.offered, [:])
        state.generation += 1
        return claimWorkers(&state)
      })
  }

  func offer(_ text: String) {
    run(
      state.withLock { state in
        if state.offered.count < limit { state.offered.append(text) }
        guard state.context != nil, state.done[text] == nil, state.pending.count < limit else {
          return 0
        }
        state.pending.append(text)
        return claimWorkers(&state)
      })
  }

  func prioritize(_ texts: [String], at positions: [Double], recheck: Bool = false) {
    guard !texts.isEmpty else { return }
    run(
      state.withLock { state in
        for (text, position) in zip(texts, positions) where recheck || state.done[text] != true {
          state.request(text, at: position, limit: limit)
        }
        return state.context == nil ? 0 : claimWorkers(&state)
      })
  }

  func prioritize(_ texts: [String]) {
    let base = state.withLock { $0.focus }
    prioritize(texts, at: texts.indices.map { base + Double($0) })
  }

  func focus(at position: Double, direction: Int) {
    state.withLock { ($0.focus, $0.direction) = (position, direction) }
  }

  private static func distance(_ position: Double, _ focus: Double, _ direction: Int) -> Double {
    let offset = (position - focus) * Double(direction == 0 ? 1 : direction)
    return direction == 0 ? abs(offset) : (offset >= 0 ? offset : -offset * 3)
  }

  private func claimWorkers(_ state: inout State) -> Int {
    let offered = !state.pending.isEmpty && state.offeredWorkers == 0 ? 1 : 0
    let start = min(workerLimit - state.workers, state.wanted.count + offered)
    guard start > 0 else { return 0 }
    state.workers += start
    return start
  }

  private func run(_ workers: Int) { for _ in 0..<workers { runNext() } }

  private func runNext() {
    guard let work = next() else { return }
    Task.detached(priority: work.wanted ? .userInitiated : .utility) { [self] in
      prepare(work.text, work.wanted, work.context)
      finish(work.text, wanted: work.wanted, generation: work.generation)
      runNext()
    }
  }

  private func next() -> (text: String, wanted: Bool, context: Context, generation: Int)? {
    state.withLock { state in
      guard let context = state.context else {
        state.workers -= 1
        return nil
      }
      if !state.wanted.isEmpty {
        let best = state.wanted.indices.min {
          Self.distance(state.wanted[$0].position, state.focus, state.direction)
            < Self.distance(state.wanted[$1].position, state.focus, state.direction)
        } ?? 0
        let text = state.wanted.remove(at: best).text
        state.running.insert(text)
        return (text, true, context, state.generation)
      }
      while state.offeredWorkers == 0, !state.pending.isEmpty {
        let text = state.pending.removeFirst()
        guard state.done[text] == nil, !state.running.contains(text) else { continue }
        state.running.insert(text)
        state.offeredWorkers += 1
        return (text, false, context, state.generation)
      }
      state.workers -= 1
      return nil
    }
  }

  private func finish(_ text: String, wanted: Bool, generation: Int) {
    state.withLock { state in
      state.running.remove(text)
      if !wanted { state.offeredWorkers -= 1 }
      if let position = state.requestedWhileRunning.removeValue(forKey: text),
        !wanted || generation != state.generation
      { state.request(text, at: position, limit: limit) }
      guard generation == state.generation else { return }
      if state.done.count >= limit * 4 { state.done = [:] }
      state.done[text] = wanted || state.done[text] == true
    }
  }
}

#if os(macOS)
  nonisolated final class MessageTextPreparedLayout: @unchecked Sendable {
    let storage: NSTextContentStorage
    let manager: NSTextLayoutManager
    let container: NSTextContainer
    let width: CGFloat
    static let unlimitedHeight = MessageTextKit2.unlimitedHeight

    init(text: NSAttributedString, width: CGFloat) {
      let stack = MessageTextKit2.makeStack(text: text, width: width)
      (storage, manager, container, self.width) = (stack.storage, stack.manager, stack.container, width)
      manager.ensureLayout(for: manager.documentRange)
    }
  }

  nonisolated final class MessageTextPrewarm: Sendable {
    static let shared = MessageTextPrewarm(limit: 256, documents: .shared)
    static let prompts = MessageTextPrewarm(limit: 64, documents: .shared, workers: 1)
    static let isEnabled = enabled(in: .standard)
    static func enabled(in defaults: UserDefaults) -> Bool {
      let key = "omnigent:message-text-prewarm"
      return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    struct Context: Sendable {
      var palette: MessageTextPalette
      var width: CGFloat
      var scale: CGFloat = 0
      var raster: MessageTextRasterStyle?
    }

    static let workers: Int = {
      let asked = UserDefaults.standard.integer(forKey: "omnigent:message-text-prewarm-workers")
      return asked > 0 ? asked : MessageTextPrewarmStore.defaultWorkers
    }()

    private let store: MessageTextPrewarmStore
    private let queue: MessageTextPrewarmQueue<Context>
    private let drawing = DispatchQueue(label: "omnigent.message-text.raster", qos: .utility)
    private let drawingKeys = Mutex<Set<MessageTextRasterKey>>([])

    init(
      limit: Int, documents: MessageTextDocuments? = nil, rasters: MessageTextRasters = .shared,
      sizes: MessageTextSizes = .shared, workers: Int = MessageTextPrewarm.workers
    ) {
      let store = MessageTextPrewarmStore(
        documents: documents ?? MessageTextDocuments(limit: limit), rasters: rasters, sizes: sizes)
      self.store = store
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        let split = MessageTextSplit(
          MarkdownCache.shared.blocks(for: text), ramp: context.palette.style.ramp)
        guard split.cited.isEmpty else { return }
        for piece in split.pieces {
          guard case .text(let blocks) = piece.content else { continue }
          let document = store.prepareDocument(
            text: text, piece: piece, blocks: blocks, palette: context.palette, draws: draws
          ) { built in
            let layout = MessageTextPreparedLayout(text: built.text, width: context.width)
            store.sizes.store(
              MessageTextSize.measure(
                layout.manager, width: context.width, topInset: built.topInset),
              document: built.serial, width: context.width)
            built.offer(layout)
          }
          if draws, let rasterStyle = context.raster, context.scale > 0 {
            store.rasterizeIfNeeded(
              document, width: context.width, scale: context.scale, style: rasterStyle)
          }
        }
      }
    }

    func note(
      palette: MessageTextPalette, width: CGFloat, scale: CGFloat = 0,
      raster: MessageTextRasterStyle? = nil
    ) {
      queue.setContext(Context(palette: palette, width: width, scale: scale, raster: raster)) {
        $0.width == width && $0.palette.style == palette.style
          && (raster == nil || ($0.raster != nil && $0.scale == scale))
      }
    }

    func offer(_ text: String) { queue.offer(text) }
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }
    func prioritize(_ texts: [String]) { queue.prioritize(texts) }
    func focus(at position: Double, direction: Int) {
      queue.focus(at: position, direction: direction)
    }
    var pendingTexts: [String] { queue.pendingTexts }
    var drawsAhead: Bool { queue.context?.raster != nil }
    var hasContext: Bool { queue.context != nil }
    func takeDocument(for key: MessageTextDocumentKey) -> MessageTextDocument? {
      store.documents.cached(key)
    }

    func draw(
      _ document: MessageTextDocument, width: CGFloat, scale: CGFloat,
      style: MessageTextRasterStyle, ifNeeded: (@Sendable () -> Bool)? = nil
    ) {
      let key = MessageTextRasterKey(document: document.serial, width: width, scale: scale)
      guard !store.rasters.contains(key),
        ifNeeded != nil || drawingKeys.withLock({ $0.insert(key).inserted })
      else { return }
      drawing.async { [self] in
        defer { if ifNeeded == nil { _ = drawingKeys.withLock { $0.remove(key) } } }
        guard ifNeeded?() != false else { return }
        store.rasterizeIfNeeded(document, width: width, scale: scale, style: style)
      }
    }
  }
#else
  nonisolated final class MessageTextRunPrewarm: Sendable {
    static let answers = MessageTextRunPrewarm(limit: 256, workers: workers)
    static let prompts = MessageTextRunPrewarm(limit: 64, workers: 1)
    static let workers = MessageTextPrewarmStore.defaultWorkers

    struct Context: Sendable {
      var palette: MessageTextPalette
      var width: CGFloat
      var scale: CGFloat
      var raster: MessageTextRasterStyle
      var wrapsCode = true
      var separatesWideTables = false
    }

    private let queue: MessageTextPrewarmQueue<Context>

    init(
      limit: Int, workers: Int, documents: MessageTextDocuments = .shared,
      rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared
    ) {
      let store = MessageTextPrewarmStore(documents: documents, rasters: rasters, sizes: sizes)
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        let ramp = context.palette.style.ramp
        var split = MessageTextSplit(MarkdownCache.shared.blocks(for: text), ramp: ramp)
        guard split.cited.isEmpty else { return }
        if context.separatesWideTables, let minimum = split.inlineTable?.width,
          minimum > context.width + 0.5, let narrow = split.separatingTable(ramp: ramp)
        { split = narrow }
        for piece in split.separatesTable ? Array(split.pieces.reversed()) : split.pieces {
          guard case .text(let blocks) = piece.content else { continue }
          if split.separatesTable, piece.id != 0,
            !(draws && piece.inlineMath.isEmpty
              && blocks.allSatisfy {
                MessageTextSplit.drawsAsText($0, ramp: ramp, separatesControls: true)
              })
          { continue }
          let document = store.prepareDocument(
            text: text, piece: piece, blocks: blocks, palette: context.palette, draws: draws,
            separatesTable: split.separatesTable)
          if draws && !document.run.needsHorizontalScroll(
            width: context.width, wrapsCode: context.wrapsCode)
          {
            store.rasterizeIfNeeded(
              document, width: context.width, scale: context.scale, style: context.raster)
          } else if store.sizes.size(document: document.serial, width: context.width) == nil {
            store.sizes.store(
              MessageTextSize.measure(document.run, width: context.width),
              document: document.serial, width: context.width)
          }
        }
      }
    }

    func note(_ context: Context) {
      queue.setContext(context) {
        $0.width == context.width && $0.scale == context.scale
          && $0.palette.style == context.palette.style && $0.wrapsCode == context.wrapsCode
          && $0.separatesWideTables == context.separatesWideTables
      }
    }

    func offer(_ text: String) { queue.offer(text) }
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }
    func focus(at position: Double, direction: Int) {
      queue.focus(at: position, direction: direction)
    }
    var context: Context? { queue.context }
    var pendingTexts: [String] { queue.pendingTexts }
  }

  nonisolated extension MessageTextSize {
    static func measure(_ run: MessageTextRun, width: CGFloat) -> Self {
      let stack = MessageTextKit2.makeStack(text: run.text(for: width), width: width)
      return withExtendedLifetime(stack.storage) {
        measure(stack.manager, width: width, topInset: run.topInset)
      }
    }
  }

  nonisolated final class MessageTextRunRedraws: Sendable {
    static let shared = MessageTextRunRedraws(workers: MessageTextRunPrewarm.workers)
    typealias Landed = @MainActor @Sendable (MessageTextRaster) -> Void

    private struct Request: Sendable {
      var document: MessageTextDocument
      var style: MessageTextRasterStyle
      var position: Double
      var landed: [Landed]
    }
    private struct State: Sendable {
      var waiting: [MessageTextRasterKey: Request] = [:]
      var running: [MessageTextRasterKey: [Landed]] = [:]
      var focus: Double = 0
      var workers = 0
    }

    private let workerLimit: Int
    private let store: MessageTextPrewarmStore
    private let state = Mutex(State())

    init(workers: Int, rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared) {
      (workerLimit, store) = (
        max(0, workers), MessageTextPrewarmStore(documents: .shared, rasters: rasters, sizes: sizes)
      )
    }

    func draw(
      _ document: MessageTextDocument, as key: MessageTextRasterKey,
      style: MessageTextRasterStyle, at position: Double, landed: @escaping Landed
    ) {
      let starts = state.withLock { state -> Bool in
        if state.running[key] != nil {
          state.running[key]?.append(landed)
          return false
        }
        for stale in state.waiting.keys where stale.document == key.document && stale != key {
          state.waiting[stale] = nil
        }
        if var request = state.waiting[key] {
          request.position = position
          request.landed.append(landed)
          state.waiting[key] = request
          return false
        }
        state.waiting[key] = Request(
          document: document, style: style, position: position, landed: [landed])
        guard state.workers < workerLimit else { return false }
        state.workers += 1
        return true
      }
      if starts { startWorker() }
    }

    func focus(at position: Double) { state.withLock { $0.focus = position } }
    var waitingKeys: [MessageTextRasterKey] {
      state.withLock { state in
        state.waiting.sorted {
          abs($0.value.position - state.focus) < abs($1.value.position - state.focus)
        }.map(\.key)
      }
    }

    private func startWorker() {
      Task.detached(priority: .userInitiated) { [self] in
        while let (key, request) = next() {
          store.rasterizeIfNeeded(
            request.document, width: key.width, scale: key.scale, style: request.style)
          let raster =
            store.rasters.raster(for: key)
            ?? MessageTextRaster.make(
              request.document.run, width: key.width, scale: key.scale, style: request.style)
          let landed = state.withLock { $0.running.removeValue(forKey: key) ?? [] }
          MainRunLoop.perform {
            MainActor.assumeIsolated { for take in landed { take(raster) } }
          }
        }
      }
    }

    private func next() -> (MessageTextRasterKey, Request)? {
      state.withLock { state in
        guard
          let key = state.waiting.min(by: {
            abs($0.value.position - state.focus) < abs($1.value.position - state.focus)
          })?.key,
          let request = state.waiting.removeValue(forKey: key)
        else {
          state.workers -= 1
          return nil
        }
        state.running[key] = request.landed
        return (key, request)
      }
    }
  }
#endif
