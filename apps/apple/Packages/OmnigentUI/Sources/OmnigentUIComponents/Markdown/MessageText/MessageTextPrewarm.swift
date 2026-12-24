import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Lays message texts out off the main actor, in the order they are wanted: those asked for
/// ahead (``prioritize(_:at:)``) nearest the reader first, on a few workers at once, then those
/// offered, newest first, on one, so work far from the reader doesn't crowd the main thread. What laying a text out means and the context it is laid out in (a
/// style, a width, a scale) are the platform's: the Mac's ``MessageTextPrewarm`` builds TextKit
/// documents and draws the texts asked for ahead.
nonisolated final class MessageTextPrewarmQueue<Context: Sendable>: Sendable {
  /// A text asked for ahead, where it is in the list.
  private struct Wanted {
    var text: String
    var position: Double
  }

  private struct State {
    var context: Context?
    /// Texts offered, newest first, to lay out again when the context changes.
    var offered: [String] = []
    /// Offered texts waiting, first to last.
    var pending: [String] = []
    /// Texts asked for ahead, waiting.
    var wanted: [Wanted] = []
    /// Texts being laid out now.
    var running: Set<String> = []
    /// Latest position requested while a worker owns the text.
    var requestedWhileRunning: [String: Double] = [:]
    /// Texts laid out in this context, and whether they were asked for ahead.
    var done: [String: Bool] = [:]
    /// Where the reader is, and which way they move: +1 down the list, -1 up it, 0 still.
    var focus: Double = 0
    var direction = 0
    var workers = 0
    /// Workers laying out an offered text: one at most.
    var offeredWorkers = 0
    /// Raised with each new context, so a text laid out in an old one isn't counted done.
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

  /// One text for a worker: whether it was asked for ahead, and the context it lays out in.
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

  /// - Parameters:
  ///   - limit: How many texts it remembers and queues.
  ///   - workers: How many texts lay out at once.
  ///   - prepare: Lays one text out in a context, off the main actor; `wanted` says it was
  ///     asked for ahead.
  init(
    limit: Int, workers: Int = 1,
    prepare: @escaping @Sendable (String, _ wanted: Bool, Context) -> Void
  ) {
    self.limit = limit
    workerLimit = max(1, workers)
    self.prepare = prepare
    state = Mutex(State())
  }

  /// The context texts lay out in, once one is set.
  var context: Context? { state.withLock { $0.context } }

  /// The texts waiting to lay out, in the order they would go now.
  var pendingTexts: [String] {
    state.withLock { state in
      Self.ordered(state.wanted, focus: state.focus, direction: state.direction).map(\.text)
        + state.pending
    }
  }

  /// Sets the context, unless `isSame` says the current one already is it; a new context lays
  /// out every text offered so far again.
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

  /// Queues a text, behind those already waiting, unless it is laid out.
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

  /// Asks for `texts` ahead of the offered ones, at their `positions` in the list (points from
  /// its top, say): the one nearest the reader goes first. A text asked for again moves.
  /// Pass `recheck` for a returning row whose drawing may have left the cache.
  func prioritize(_ texts: [String], at positions: [Double], recheck: Bool = false) {
    guard !texts.isEmpty else { return }
    let start = state.withLock { state -> Int in
      for (text, position) in zip(texts, positions) where recheck || state.done[text] != true {
        state.request(text, at: position, limit: limit)
      }
      guard state.context != nil else { return 0 }
      return claimWorkers(&state)
    }
    run(start)
  }

  /// Puts `texts` ahead of the rest, the first nearest.
  func prioritize(_ texts: [String]) {
    let base = state.withLock { $0.focus }
    prioritize(texts, at: texts.indices.map { base + Double($0) })
  }

  /// Where the reader is in the list and which way they move: texts asked for ahead of them in
  /// that direction go before those behind.
  func focus(at position: Double, direction: Int) {
    state.withLock { state in
      state.focus = position
      state.direction = direction
    }
  }

  /// `wanted` nearest `focus` first; those behind a moving reader count three times as far.
  private static func ordered(_ wanted: [Wanted], focus: Double, direction: Int) -> [Wanted] {
    wanted.sorted { distance($0, focus, direction) < distance($1, focus, direction) }
  }

  private static func distance(_ wanted: Wanted, _ focus: Double, _ direction: Int) -> Double {
    let offset = (wanted.position - focus) * Double(direction == 0 ? 1 : direction)
    return direction == 0 ? abs(offset) : (offset >= 0 ? offset : -offset * 3)
  }

  /// How many more workers this caller starts: one per text asked for ahead, and one for the
  /// offered texts, up to the limit.
  private func claimWorkers(_ state: inout State) -> Int {
    let offered = !state.pending.isEmpty && state.offeredWorkers == 0 ? 1 : 0
    let start = min(workerLimit - state.workers, state.wanted.count + offered)
    guard start > 0 else { return 0 }
    state.workers += start
    return start
  }

  private func run(_ workers: Int) {
    for _ in 0..<workers { runNext() }
  }

  /// Only the rows the viewport has asked for should compete with interactive work.
  private func runNext() {
    guard let work = next() else { return }
    Task.detached(priority: work.wanted ? .userInitiated : .utility) { [self] in
      prepare(work.text, work.wanted, work.context)
      finish(work.text, wanted: work.wanted, generation: work.generation)
      runNext()
    }
  }

  /// The next text to lay out, whether it was asked for ahead, and its context; `nil` ends the
  /// worker.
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
        {
          best = index
        }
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

  /// Records `text` as laid out, drawn too when it was asked for ahead.
  private func finish(_ text: String, wanted: Bool, generation: Int) {
    state.withLock { state in
      state.running.remove(text)
      if !wanted { state.offeredWorkers -= 1 }
      // An offer measured only, and a drawing at the old width cannot serve the new viewport.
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
  /// A document's text laid out at one width on a TextKit 2 stack of its own, made off the main
  /// actor. A text view takes its container on the main actor, layout and all.
  nonisolated final class MessageTextPreparedLayout: @unchecked Sendable {
    let storage: NSTextContentStorage
    let manager: NSTextLayoutManager
    let container: NSTextContainer
    let width: CGFloat

    /// The container's height: unlimited, as a text view's own.
    static let unlimitedHeight: CGFloat = 10_000_000

    init(text: NSAttributedString, width: CGFloat) {
      storage = NSTextContentStorage()
      manager = NSTextLayoutManager()
      storage.addTextLayoutManager(manager)
      container = NSTextContainer(size: CGSize(width: width, height: Self.unlimitedHeight))
      container.lineFragmentPadding = 0
      container.widthTracksTextView = false
      container.heightTracksTextView = false
      manager.textContainer = container
      storage.textStorage?.setAttributedString(text)
      manager.ensureLayout(for: manager.documentRange)
      self.width = width
    }
  }

  /// Builds and lays out settled answers off the main actor, on a few workers, once a TextKit
  /// answer has shown the style and width answers draw at: a row then only takes its laid-out
  /// text, and a row far from view is measured from its size (``MessageTextSizes``). With a
  /// raster style it also draws the answers asked for ahead (``MessageTextRaster``).
  /// ``MarkdownWarmup`` offers each answer it parses, newest first; the table transcript asks for
  /// those about to scroll into view, which go first, nearest the reader first
  /// (``prioritize(_:at:)``).
  nonisolated final class MessageTextPrewarm: Sendable {
    static let shared = MessageTextPrewarm(limit: 256, documents: .shared)
    /// Users' prompts, at the width of their bubbles: the table transcript asks for those about
    /// to scroll in, one at a time.
    static let prompts = MessageTextPrewarm(limit: 64, documents: .shared, workers: 1)

    /// `omnigent:message-text-prewarm`: `NO` leaves every answer to lay out on the main actor
    /// as its row shows, to measure what laying out ahead saves.
    static let isEnabled = enabled(in: .standard)

    /// Whether `defaults` leave the prewarm on: unless the key says `NO`.
    static func enabled(in defaults: UserDefaults) -> Bool {
      let key = "omnigent:message-text-prewarm"
      return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    /// The style and width answers draw at, and, to draw them ahead, the scale and the layers'
    /// colors.
    struct Context: Sendable {
      var palette: MessageTextPalette
      var width: CGFloat
      var scale: CGFloat = 0
      var raster: MessageTextRasterStyle?
    }

    /// What it builds, shared with the queue's workers.
    private struct Store: Sendable {
      let documents: MessageTextDocuments
      let rasters: MessageTextRasters
      let sizes: MessageTextSizes
    }

    /// `omnigent:message-text-prewarm-workers`: how many answers asked for ahead lay out at
    /// once; by default one per three cores, up to three: more crowd the main thread.
    static let workers: Int = {
      let asked = UserDefaults.standard.integer(forKey: "omnigent:message-text-prewarm-workers")
      if asked > 0 { return asked }
      return min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))
    }()

    private let store: Store
    private let queue: MessageTextPrewarmQueue<Context>
    /// Drawing requests for runs built on the main actor, one at a time.
    private let drawing = DispatchQueue(label: "omnigent.message-text.raster", qos: .utility)
    private let drawingKeys = Mutex<Set<MessageTextRasterKey>>([])

    init(
      limit: Int, documents: MessageTextDocuments? = nil, rasters: MessageTextRasters = .shared,
      sizes: MessageTextSizes = .shared, workers: Int = MessageTextPrewarm.workers
    ) {
      let store = Store(
        documents: documents ?? MessageTextDocuments(limit: limit), rasters: rasters, sizes: sizes)
      self.store = store
      // Answers asked for ahead are drawn as well as laid out: drawing every answer offered
      // would spend the rasters' budget far from the reader.
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        Self.prepare(text, draws: draws, context: context, store: store)
      }
    }

    /// Notes the style and width an answer showed at, and the scale and colors to draw it
    /// ahead at; a change lays out the answers offered so far again.
    func note(
      palette: MessageTextPalette, width: CGFloat, scale: CGFloat = 0,
      raster: MessageTextRasterStyle? = nil
    ) {
      queue.setContext(
        Context(palette: palette, width: width, scale: scale, raster: raster)
      ) { current in
        guard current.width == width, current.palette.style == palette.style else {
          return false
        }
        // A request for layout alone must preserve any drawing requested by a text cell.
        return raster == nil || (current.raster != nil && current.scale == scale)
      }
    }

    /// Queues an answer's text to lay out.
    func offer(_ text: String) {
      queue.offer(text)
    }

    /// Asks for answers about to show, at their places in the transcript: they lay out and draw
    /// before the rest, the one nearest the reader first.
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }

    /// Asks for answers about to show, the first nearest the reader.
    func prioritize(_ texts: [String]) {
      queue.prioritize(texts)
    }

    /// Where the reader is in the transcript and which way they scroll (+1 down, -1 up, 0 still).
    func focus(at position: Double, direction: Int) {
      queue.focus(at: position, direction: direction)
    }

    /// The texts waiting to lay out, in the order they would go now, for tests.
    var pendingTexts: [String] { queue.pendingTexts }

    /// Whether it draws answers ahead as it lays them out.
    var drawsAhead: Bool { queue.context?.raster != nil }

    /// Whether it lays answers out: a row has shown the width they lay out at.
    var hasContext: Bool { queue.context != nil }

    /// The document prepared for `key`, if one was.
    func takeDocument(for key: MessageTextDocumentKey) -> MessageTextDocument? {
      store.documents.cached(key)
    }

    /// Draws `document` at `width` and `scale` off the main actor, unless it is drawn or being
    /// drawn: for a run built on the main actor, which shows as a live text view until then.
    func draw(
      _ document: MessageTextDocument, width: CGFloat, scale: CGFloat,
      style: MessageTextRasterStyle, ifNeeded: (@Sendable () -> Bool)? = nil
    ) {
      let key = MessageTextRasterKey(document: document.serial, width: width, scale: scale)
      // A speculative draw must never prevent an unconditional request for the same width.
      guard !store.rasters.contains(key),
        ifNeeded != nil || drawingKeys.withLock({ $0.insert(key).inserted })
      else { return }
      drawing.async { [self] in
        defer {
          if ifNeeded == nil { _ = drawingKeys.withLock { $0.remove(key) } }
        }
        guard ifNeeded?() != false, !store.rasters.contains(key) else { return }
        let raster = MessageTextRaster.make(
          document.run, width: width, scale: scale, style: style)
        store.rasters.store(raster, for: key)
        store.sizes.store(raster.size, document: document.serial, width: width)
      }
    }

    private static func prepare(_ text: String, draws: Bool, context: Context, store: Store) {
      let style = context.palette.style
      let split = MessageTextSplit(MarkdownCache.shared.blocks(for: text), ramp: style.ramp)
      // Linked paths depend on the main actor's folder listings; those answers build there.
      guard split.cited.isEmpty else { return }
      for piece in split.pieces {
        guard case .text(let blocks) = piece.content else { continue }
        // The inline math typeset so far, as the row shows it.
        var math: [String: RenderedRichBlock] = [:]
        for tex in piece.inlineMath {
          let request = RichBlockRequest(
            kind: .math(display: false, size: style.ramp.body), source: tex)
          math[tex] = MessageTextTypesetMath.shared.image(for: request)
        }
        let key = MessageTextDocumentKey(
          text: text, piece: piece.id, style: style, linked: [], math: math.keys.sorted())
        let document = store.documents.prepare(for: key, forDisplay: draws) {
          var builder = MessageTextBuilder(palette: context.palette)
          builder.typesetMath = math
          let built = builder.document(blocks)
          let layout = MessageTextPreparedLayout(text: built.text, width: context.width)
          store.sizes.store(
            MessageTextSize.measure(
              layout.manager, width: context.width, topInset: built.topInset),
            document: built.serial, width: context.width)
          built.offer(layout)
          return built
        }
        if draws { drawAhead(document, context: context, store: store) }
      }
    }

    /// Draws `document` into a raster when the context asks for one and none is kept.
    private static func drawAhead(
      _ document: MessageTextDocument, context: Context, store: Store
    ) {
      guard let style = context.raster, context.scale > 0 else { return }
      let key = MessageTextRasterKey(
        document: document.serial, width: context.width, scale: context.scale)
      guard !store.rasters.contains(key) else { return }
      // On a stack of its own: the prepared layout's links stay links for the live view.
      let raster = MessageTextRaster.make(
        document.run, width: context.width, scale: context.scale, style: style)
      store.rasters.store(raster, for: key)
      store.sizes.store(raster.size, document: document.serial, width: context.width)
    }
  }
#endif

#if os(iOS)
  /// Builds settled messages' text runs and draws them off the main actor on iPhone and iPad, on
  /// the shared prewarm queue (``MessageTextPrewarmQueue``): the text rows ask for the messages
  /// about to scroll in, which build and draw first, nearest the reader first, and a row then
  /// only takes its drawing (``MessageTextRasters``). ``MarkdownWarmup`` offers each answer it
  /// parses, which only lays out, so a row far from view is measured from its size
  /// (``MessageTextSizes``).
  nonisolated final class MessageTextRunPrewarm: Sendable {
    /// Answers, at the column's width.
    static let answers = MessageTextRunPrewarm(limit: 256, workers: workers)
    /// Users' prompts, at the width inside their bubbles.
    static let prompts = MessageTextRunPrewarm(limit: 64, workers: 1)

    /// How many messages asked for ahead build at once: one per three cores, up to three.
    static let workers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))

    /// The style and width messages build at, and the scale and colors they draw at.
    struct Context: Sendable {
      var palette: MessageTextPalette
      var width: CGFloat
      var scale: CGFloat
      var raster: MessageTextRasterStyle
      var wrapsCode = true
      var separatesWideTables = false
    }

    /// What it builds, shared with the queue's workers.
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
      // Messages asked for ahead are drawn as well as built: drawing every message offered
      // would spend the rasters' budget far from the reader.
      queue = MessageTextPrewarmQueue(limit: limit, workers: workers) { text, draws, context in
        Self.prepare(text, draws: draws, context: context, store: store)
      }
    }

    /// Sets the style, width, scale and colors messages build and draw at; a change builds the
    /// messages offered so far again.
    func note(_ context: Context) {
      queue.setContext(context) { current in
        current.width == context.width && current.scale == context.scale
          && current.palette.style == context.palette.style
          && current.wrapsCode == context.wrapsCode
          && current.separatesWideTables == context.separatesWideTables
      }
    }

    /// Queues an answer's text to lay out, behind those asked for.
    func offer(_ text: String) {
      queue.offer(text)
    }

    /// Asks for messages about to show, at their places in the transcript: they build and draw
    /// before the rest, the one nearest the reader first.
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }

    /// Where the reader is in the transcript and which way they scroll (+1 down, -1 up, 0 still).
    func focus(at position: Double, direction: Int) {
      queue.focus(at: position, direction: direction)
    }

    /// The context messages build in, once one is set.
    var context: Context? { queue.context }

    /// The texts waiting, in the order they would go now, for tests.
    var pendingTexts: [String] { queue.pendingTexts }

    private static func prepare(_ text: String, draws: Bool, context: Context, store: Store) {
      let style = context.palette.style
      var split = MessageTextSplit(MarkdownCache.shared.blocks(for: text), ramp: style.ramp)
      // Linked paths depend on the main actor's folder listings; those messages build there.
      guard split.cited.isEmpty else { return }
      if context.separatesWideTables, let minimum = split.inlineTable?.width,
        minimum > context.width + 0.5, let narrow = split.separatingTable(ramp: style.ramp)
      {
        split = narrow
      }
      // The primary drawing signals readiness. Finish any prose below a scrolling table first.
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
        // The inline math typeset so far, as the row shows it.
        var math: [String: RenderedRichBlock] = [:]
        for tex in piece.inlineMath {
          let request = RichBlockRequest(
            kind: .math(display: false, size: style.ramp.body), source: tex)
          math[tex] = MessageTextTypesetMath.shared.image(for: request)
        }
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
        // Sideways blocks mount their own views. Only their layout is reusable.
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
            MessageTextSize.measure(run, width: width), document: document.serial,
            width: width)
        }
      }
    }
  }

  nonisolated extension MessageTextSize {
    /// The size `run` lays out at `width` on a TextKit stack of its own, as its raster would.
    static func measure(_ run: MessageTextRun, width: CGFloat) -> Self {
      let storage = NSTextContentStorage()
      let manager = NSTextLayoutManager()
      storage.addTextLayoutManager(manager)
      let container = NSTextContainer(size: CGSize(width: width, height: 10_000_000))
      container.lineFragmentPadding = 0
      manager.textContainer = container
      storage.textStorage?.setAttributedString(run.text(for: width))
      return measure(manager, width: width, topInset: run.topInset)
    }
  }

  /// Draws runs that rows show already at a new width, off the main actor, the one nearest the
  /// reader first, and hands each drawing to the main actor. A row keeps its old drawing until
  /// its new one lands, so a width change (a rotation, iPad's sidebar) draws nothing on the main
  /// thread.
  nonisolated final class MessageTextRunRedraws: Sendable {
    static let shared = MessageTextRunRedraws(workers: MessageTextRunPrewarm.workers)

    /// Takes a drawing on the main actor.
    typealias Landed = @MainActor @Sendable (MessageTextRaster) -> Void

    /// A run to draw, where its row is in the transcript, and who takes the drawing.
    private struct Request: Sendable {
      var document: MessageTextDocument
      var style: MessageTextRasterStyle
      var position: Double
      var landed: [Landed]
    }

    private struct State: Sendable {
      var waiting: [MessageTextRasterKey: Request] = [:]
      /// Drawings under way, and who takes them.
      var running: [MessageTextRasterKey: [Landed]] = [:]
      /// Where the reader is in the transcript.
      var focus: Double = 0
      var workers = 0
    }

    private let workerLimit: Int
    private let rasters: MessageTextRasters
    private let sizes: MessageTextSizes
    private let state = Mutex(State())

    /// - Parameters:
    ///   - workers: How many runs draw at once; with none, requests only wait, for tests.
    ///   - rasters: Where drawings are kept.
    ///   - sizes: Where their sizes are kept.
    init(workers: Int, rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared) {
      workerLimit = max(0, workers)
      self.rasters = rasters
      self.sizes = sizes
    }

    /// Draws `document` at the width and scale of `key` in `style`, then hands the drawing to
    /// `landed` on the main actor. The run's row is at `position` in the transcript; a request
    /// for another width of the same run, which the row no longer wants, goes.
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

    /// Where the reader is in the transcript: the drawing nearest goes next.
    func focus(at position: Double) {
      state.withLock { $0.focus = position }
    }

    /// The drawings waiting, nearest the reader first, for tests.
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
            MainActor.assumeIsolated {
              for take in landed { take(raster) }
            }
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

    /// The waiting drawing nearest the reader, now under way; `nil` ends the worker.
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

    /// Who takes the drawing for `key`, which is no longer under way.
    private func finish(_ key: MessageTextRasterKey) -> [Landed] {
      state.withLock { $0.running.removeValue(forKey: key) ?? [] }
    }
  }
#endif
