import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated extension MessageTextTypesetMath {
  func cachedInlineMath(for spans: [String], bodySize: CGFloat) -> [String: RenderedRichBlock] {
    var math: [String: RenderedRichBlock] = [:]
    for tex in spans {
      math[tex] = image(
        for: RichBlockRequest(kind: .math(display: false, size: bodySize), source: tex))
    }
    return math
  }
}

nonisolated final class MessageTextPrewarmQueue<Context: Sendable>: Sendable {
  private struct Wanted {
    var text: String
    var position: Double
  }

  private struct State {
    var context: Context?
    var offered: [String] = []
    var pending: [String] = []
    var wanted: [Wanted] = []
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
        wanted.append(Wanted(text: text, position: position))
        if wanted.count > limit { wanted.removeFirst() }
      }
    }
  }

  private struct Work {
    var text: String
    var wanted: Bool
    var context: Context
    var generation: Int
  }

  private let limit: Int
  private let workerLimit: Int
  private let state: Mutex<State>
  private let prepare: @Sendable (String, _ wanted: Bool, Context) -> Void

  init(
    limit: Int, workers: Int = 1,
    prepare: @escaping @Sendable (String, _ wanted: Bool, Context) -> Void
  ) {
    self.limit = limit
    workerLimit = max(1, workers)
    self.prepare = prepare
    state = Mutex(State())
  }

  var context: Context? { state.withLock { $0.context } }

  var pendingTexts: [String] {
    state.withLock { state in
      Self.ordered(state.wanted, focus: state.focus, direction: state.direction).map(\.text)
        + state.pending
    }
  }

  func setContext(_ context: Context, isSame: (Context) -> Bool) {
    let start = state.withLock { state -> Int in
      if let current = state.context, isSame(current) { return 0 }
      state.context = context
      state.pending = state.offered
      state.done = [:]
      state.generation += 1
      return claimWorkers(&state)
    }
    run(start)
  }

  func offer(_ text: String) {
    let start = state.withLock { state -> Int in
      if state.offered.count < limit { state.offered.append(text) }
      guard state.context != nil, state.done[text] == nil, state.pending.count < limit else {
        return 0
      }
      state.pending.append(text)
      return claimWorkers(&state)
    }
    run(start)
  }

  func prioritize(_ texts: [String], at positions: [Double], recheck: Bool = false) {
    guard !texts.isEmpty else { return }
    let start = state.withLock { state -> Int in
      for (text, position) in zip(texts, positions) where recheck || state.done[text] != true {
        state.request(text, at: position, limit: limit)
      }
      return state.context == nil ? 0 : claimWorkers(&state)
    }
    run(start)
  }

  func prioritize(_ texts: [String]) {
    let base = state.withLock { $0.focus }
    prioritize(texts, at: texts.indices.map { base + Double($0) })
  }

  func focus(at position: Double, direction: Int) {
    state.withLock { state in
      state.focus = position
      state.direction = direction
    }
  }

  private static func ordered(_ wanted: [Wanted], focus: Double, direction: Int) -> [Wanted] {
    wanted.sorted { distance($0, focus, direction) < distance($1, focus, direction) }
  }

  private static func distance(_ wanted: Wanted, _ focus: Double, _ direction: Int) -> Double {
    let offset = (wanted.position - focus) * Double(direction == 0 ? 1 : direction)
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

  private func next() -> Work? {
    state.withLock { state in
      guard let context = state.context else {
        state.workers -= 1
        return nil
      }
      if !state.wanted.isEmpty {
        let focus = state.focus
        let direction = state.direction
        var best = 0
        for index in state.wanted.indices.dropFirst()
        where Self.distance(state.wanted[index], focus, direction)
          < Self.distance(state.wanted[best], focus, direction)
        { best = index }
        let text = state.wanted.remove(at: best).text
        state.running.insert(text)
        return Work(text: text, wanted: true, context: context, generation: state.generation)
      }
      while state.offeredWorkers == 0, !state.pending.isEmpty {
        let text = state.pending.removeFirst()
        guard state.done[text] == nil, !state.running.contains(text) else { continue }
        state.running.insert(text)
        state.offeredWorkers += 1
        return Work(text: text, wanted: false, context: context, generation: state.generation)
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
      {
        state.request(text, at: position, limit: limit)
      }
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
      storage = stack.storage
      manager = stack.manager
      container = stack.container
      manager.ensureLayout(for: manager.documentRange)
      self.width = width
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

    private struct Store: Sendable {
      let documents: MessageTextDocuments
      let rasters: MessageTextRasters
      let sizes: MessageTextSizes
    }

    static let workers: Int = {
      let asked = UserDefaults.standard.integer(forKey: "omnigent:message-text-prewarm-workers")
      return asked > 0 ? asked : min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))
    }()

    private let store: Store
    private let queue: MessageTextPrewarmQueue<Context>
    private let drawing = DispatchQueue(label: "omnigent.message-text.raster", qos: .utility)
    private let drawingKeys = Mutex<Set<MessageTextRasterKey>>([])

    init(
      limit: Int, documents: MessageTextDocuments? = nil, rasters: MessageTextRasters = .shared,
      sizes: MessageTextSizes = .shared, workers: Int = MessageTextPrewarm.workers
    ) {
      let store = Store(
        documents: documents ?? MessageTextDocuments(limit: limit), rasters: rasters, sizes: sizes)
      self.store = store
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        Self.prepare(text, draws: draws, context: context, store: store)
      }
    }

    func note(
      palette: MessageTextPalette, width: CGFloat, scale: CGFloat = 0,
      raster: MessageTextRasterStyle? = nil
    ) {
      queue.setContext(Context(palette: palette, width: width, scale: scale, raster: raster)) {
        current in
        guard current.width == width, current.palette.style == palette.style else { return false }
        return raster == nil || (current.raster != nil && current.scale == scale)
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
        guard ifNeeded?() != false, !store.rasters.contains(key) else { return }
        let raster = MessageTextRaster.make(document.run, width: width, scale: scale, style: style)
        store.rasters.store(raster, for: key)
        store.sizes.store(raster.size, document: document.serial, width: width)
      }
    }

    private static func prepare(_ text: String, draws: Bool, context: Context, store: Store) {
      let style = context.palette.style
      let split = MessageTextSplit(MarkdownCache.shared.blocks(for: text), ramp: style.ramp)
      guard split.cited.isEmpty else { return }
      for piece in split.pieces {
        guard case .text(let blocks) = piece.content else { continue }
        let math = MessageTextTypesetMath.shared.cachedInlineMath(
          for: piece.inlineMath, bodySize: style.ramp.body)
        let key = MessageTextDocumentKey(
          text: text, piece: piece.id, style: style, linked: [], math: math.keys.sorted())
        let document = store.documents.prepare(for: key, forDisplay: draws) {
          var builder = MessageTextBuilder(palette: context.palette)
          builder.typesetMath = math
          let built = builder.document(blocks)
          let layout = MessageTextPreparedLayout(text: built.text, width: context.width)
          store.sizes.store(
            MessageTextSize.measure(layout.manager, width: context.width, topInset: built.topInset),
            document: built.serial, width: context.width)
          built.offer(layout)
          return built
        }
        if draws { drawAhead(document, context: context, store: store) }
      }
    }

    private static func drawAhead(_ document: MessageTextDocument, context: Context, store: Store) {
      guard let style = context.raster, context.scale > 0 else { return }
      let key = MessageTextRasterKey(
        document: document.serial, width: context.width, scale: context.scale)
      guard !store.rasters.contains(key) else { return }
      let raster = MessageTextRaster.make(
        document.run, width: context.width, scale: context.scale, style: style)
      store.rasters.store(raster, for: key)
      store.sizes.store(raster.size, document: document.serial, width: context.width)
    }
  }
#else
  nonisolated final class MessageTextRunPrewarm: Sendable {
    static let answers = MessageTextRunPrewarm(limit: 256, workers: workers)
    static let prompts = MessageTextRunPrewarm(limit: 64, workers: 1)
    static let workers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))

    struct Context: Sendable {
      var palette: MessageTextPalette
      var width: CGFloat
      var scale: CGFloat
      var raster: MessageTextRasterStyle
      var wrapsCode = true
      var separatesWideTables = false
    }

    private struct Store: Sendable {
      let documents: MessageTextDocuments
      let rasters: MessageTextRasters
      let sizes: MessageTextSizes
    }

    private let queue: MessageTextPrewarmQueue<Context>

    init(
      limit: Int, workers: Int, documents: MessageTextDocuments = .shared,
      rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared
    ) {
      let store = Store(documents: documents, rasters: rasters, sizes: sizes)
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        Self.prepare(text, draws: draws, context: context, store: store)
      }
    }

    func note(_ context: Context) {
      queue.setContext(context) { current in
        current.width == context.width && current.scale == context.scale
          && current.palette.style == context.palette.style
          && current.wrapsCode == context.wrapsCode
          && current.separatesWideTables == context.separatesWideTables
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

    private static func prepare(_ text: String, draws: Bool, context: Context, store: Store) {
      let style = context.palette.style
      var split = MessageTextSplit(MarkdownCache.shared.blocks(for: text), ramp: style.ramp)
      guard split.cited.isEmpty else { return }
      if context.separatesWideTables, let minimum = split.inlineTable?.width,
        minimum > context.width + 0.5, let narrow = split.separatingTable(ramp: style.ramp)
      {
        split = narrow
      }
      let pieces = split.separatesTable ? Array(split.pieces.reversed()) : split.pieces
      for piece in pieces {
        guard case .text(let blocks) = piece.content else { continue }
        if split.separatesTable, piece.id != 0 {
          guard draws, piece.inlineMath.isEmpty,
            blocks.allSatisfy({
              MessageTextSplit.drawsAsText($0, ramp: style.ramp, separatesControls: true)
            })
          else { continue }
        }
        let math = MessageTextTypesetMath.shared.cachedInlineMath(
          for: piece.inlineMath, bodySize: style.ramp.body)
        let key = MessageTextDocumentKey(
          text: text, piece: piece.id, style: style, linked: [], math: math.keys.sorted(),
          separatesTable: split.separatesTable)
        let document = store.documents.prepare(for: key, forDisplay: draws) {
          var builder = MessageTextBuilder(palette: context.palette)
          builder.typesetMath = math
          return builder.document(blocks)
        }
        let width = context.width
        let run = document.run
        if draws && !run.needsHorizontalScroll(width: width, wrapsCode: context.wrapsCode) {
          let rasterKey = MessageTextRasterKey(
            document: document.serial, width: width, scale: context.scale)
          guard store.rasters.raster(for: rasterKey) == nil else { continue }
          let raster = MessageTextRaster.make(
            run, width: width, scale: context.scale, style: context.raster)
          store.rasters.store(raster, for: rasterKey)
          store.sizes.store(raster.size, document: document.serial, width: width)
        } else if store.sizes.size(document: document.serial, width: width) == nil {
          store.sizes.store(
            MessageTextSize.measure(run, width: width), document: document.serial, width: width)
        }
      }
    }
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
    private let rasters: MessageTextRasters
    private let sizes: MessageTextSizes
    private let state = Mutex(State())

    init(workers: Int, rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared) {
      workerLimit = max(0, workers)
      self.rasters = rasters
      self.sizes = sizes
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
          let raster = rasters.raster(for: key) ?? draw(request, key: key)
          let landed = finish(key)
          MainRunLoop.perform {
            MainActor.assumeIsolated { for take in landed { take(raster) } }
          }
        }
      }
    }

    private func draw(_ request: Request, key: MessageTextRasterKey) -> MessageTextRaster {
      let raster = MessageTextRaster.make(
        request.document.run, width: key.width, scale: key.scale, style: request.style)
      rasters.store(raster, for: key)
      sizes.store(raster.size, document: key.document, width: key.width)
      return raster
    }

    private func next() -> (MessageTextRasterKey, Request)? {
      state.withLock { state in
        let focus = state.focus
        guard
          let key = state.waiting.min(by: {
            abs($0.value.position - focus) < abs($1.value.position - focus)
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

    private func finish(_ key: MessageTextRasterKey) -> [Landed] {
      state.withLock { $0.running.removeValue(forKey: key) ?? [] }
    }
  }
#endif
