import Foundation
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private typealias Store = MessageTextPrewarmStore

nonisolated extension MessageTextTypesetMath {
  func cachedInlineMath(for spans: [String], bodySize: CGFloat) -> [String: RichImg] {
    Dictionary(
      uniqueKeysWithValues: spans.compactMap { tex in
        image(for: .init(kind: .math(display: false, size: bodySize), source: tex)).map {
          (tex, $0)
        }
      })
  }
}
nonisolated private struct MessageTextPrewarmStore: Sendable {
  let documents: MessageTextDocuments
  let rasters: MessageTextRasters
  let sizes: MessageTextSizes
  static let defaultWorkers = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount / 3))
  @discardableResult func rasterizeIfNeeded(
    _ doc: MsgDoc, width: CGFloat, scale: CGFloat, style: MTRasterStyle
  ) -> MTRaster {
    let key = MTRasterKey(document: doc.serial, width: width, scale: scale)
    if let cached = rasters.raster(for: key) { return cached }
    let raster = MTRaster.make(doc.run, width: width, scale: scale, style: style)
    rasters.store(raster, for: key)
    sizes.store(raster.size, document: doc.serial, width: width)
    return raster
  }
  func prepareDocument(
    text: String, piece: MTPiece, blocks: [MDBlock], palette: MTPalette, draws: Bool,
    separatesTable: Bool = false, postBuild: (MsgDoc) -> Void = { _ in }
  ) -> MsgDoc {
    let style = palette.style
    let math = MessageTextTypesetMath.shared.cachedInlineMath(
      for: piece.inlineMath, bodySize: style.ramp.body)
    let key = MsgDocKey(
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
    var (context, offered, pending) = (nil as Context?, [] as [String], [] as [String])
    var (wanted, running) = ([] as [(text: String, position: Double)], Set<String>())
    var (requestedWhileRunning, done) = ([:] as [String: Double], [:] as [String: Bool])
    var (focus, direction, workers, offeredWorkers, generation) = (0.0, 0, 0, 0, 0)
    mutating func request(_ text: String, at pos: Double, limit: Int) {
      if running.contains(text) {
        requestedWhileRunning[text] = pos
      } else if let idx = wanted.firstIndex(where: { $0.text == text }) {
        wanted[idx].position = pos
      } else {
        wanted.append((text, pos))
        if wanted.count > limit { wanted.removeFirst() }
      }
    }
  }
  private let limit, workerLimit: Int
  private let state = Mutex(State())
  private let prepare: @Sendable (String, _ wanted: Bool, Context) -> Void
  init(
    limit: Int, workers: Int = 1,
    prepare: @escaping @Sendable (String, _ wanted: Bool, Context) -> Void
  ) { (self.limit, workerLimit, self.prepare) = (limit, max(1, workers), prepare) }
  var context: Context? { state.withLock { $0.context } }
  var pendingTexts: [String] {
    state.withLock { box in
      box.wanted.sorted {
        Self.dist($0.position, box.focus, box.direction)
          < Self.dist($1.position, box.focus, box.direction)
      }.map(\.text) + box.pending
    }
  }
  private func runLocked(_ body: (inout State) -> Int) {
    let count = state.withLock { body(&$0) }
    for _ in 0..<count { runNext() }
  }
  func setContext(_ context: Context, isSame: (Context) -> Bool) {
    runLocked { box in
      if let cur = box.context, isSame(cur) { return 0 }
      (box.context, box.pending, box.done) = (context, box.offered, [:])
      box.generation += 1
      return claimWorkers(&box)
    }
  }
  func offer(_ text: String) {
    runLocked { box in
      if box.offered.count < limit { box.offered.append(text) }
      guard box.context != nil, box.done[text] == nil, box.pending.count < limit else { return 0 }
      box.pending.append(text)
      return claimWorkers(&box)
    }
  }
  func prioritize(_ texts: [String], at positions: [Double], recheck: Bool = false) {
    guard !texts.isEmpty else { return }
    runLocked { box in
      for (text, pos) in zip(texts, positions) where recheck || box.done[text] != true {
        box.request(text, at: pos, limit: limit)
      }
      return box.context == nil ? 0 : claimWorkers(&box)
    }
  }
  func focus(at pos: Double, direction: Int) {
    state.withLock { ($0.focus, $0.direction) = (pos, direction) }
  }
  private static func dist(_ pos: Double, _ focus: Double, _ dir: Int) -> Double {
    let off = (pos - focus) * Double(dir == 0 ? 1 : dir)
    return dir == 0 ? abs(off) : (off >= 0 ? off : -off * 3)
  }
  private func claimWorkers(_ box: inout State) -> Int {
    let offered = !box.pending.isEmpty && box.offeredWorkers == 0 ? 1 : 0
    let start = min(workerLimit - box.workers, box.wanted.count + offered)
    if start > 0 { box.workers += start }
    return max(0, start)
  }
  private func runNext() {
    guard let work = next() else { return }
    Task.detached(priority: work.wanted ? .userInitiated : .utility) { [self] in
      prepare(work.text, work.wanted, work.context)
      state.withLock { box in
        box.running.remove(work.text)
        if !work.wanted { box.offeredWorkers -= 1 }
        if let pos = box.requestedWhileRunning.removeValue(forKey: work.text),
          !work.wanted || work.generation != box.generation
        {
          box.request(work.text, at: pos, limit: limit)
        }
        guard work.generation == box.generation else { return }
        if box.done.count >= limit * 4 { box.done = [:] }
        box.done[work.text] = work.wanted || box.done[work.text] == true
      }
      runNext()
    }
  }
  private func next() -> (text: String, wanted: Bool, context: Context, generation: Int)? {
    state.withLock { box in
      guard let ctx = box.context else {
        box.workers -= 1
        return nil
      }
      if !box.wanted.isEmpty {
        let best =
          box.wanted.indices.min {
            Self.dist(box.wanted[$0].position, box.focus, box.direction)
              < Self.dist(box.wanted[$1].position, box.focus, box.direction)
          } ?? 0
        let text = box.wanted.remove(at: best).text
        box.running.insert(text)
        return (text, true, ctx, box.generation)
      }
      while box.offeredWorkers == 0, !box.pending.isEmpty {
        let text = box.pending.removeFirst()
        guard box.done[text] == nil, !box.running.contains(text) else { continue }
        box.running.insert(text)
        box.offeredWorkers += 1
        return (text, false, ctx, box.generation)
      }
      box.workers -= 1
      return nil
    }
  }
}
#if os(macOS)
  nonisolated final class MessageTextPreparedLayout: @unchecked Sendable {
    let storage: NSTextContentStorage
    let manager: LayoutMgr
    let container: NSTextContainer
    let width: CGFloat
    init(text: AttrStr, width: CGFloat) {
      let stk = MTKit2.makeStack(text: text, width: width)
      (storage, manager, container, self.width) = (stk.storage, stk.manager, stk.container, width)
      manager.ensureLayout(for: manager.documentRange)
    }
  }
  nonisolated final class MessageTextPrewarm: Sendable {
    static let shared = MessageTextPrewarm(limit: 256, documents: .shared)
    static let prompts = MessageTextPrewarm(limit: 64, documents: .shared, workers: 1)
    static let isEnabled =
      UserDefaults.standard.object(forKey: "omnigent:message-text-prewarm")
      .map { ($0 as? Bool) ?? UserDefaults.standard.bool(forKey: "omnigent:message-text-prewarm") }
      ?? true
    struct Context: Sendable {
      var palette: MTPalette
      var width: CGFloat
      var scale: CGFloat = 0
      var raster: MTRasterStyle?
    }
    static let workers = {
      let asked = UserDefaults.standard.integer(forKey: "omnigent:message-text-prewarm-workers")
      return asked > 0 ? asked : Store.defaultWorkers
    }()
    private let store: Store
    private let queue: MessageTextPrewarmQueue<Context>
    private let drawing = DispatchQueue(label: "omnigent.message-text.raster", qos: .utility)
    private let drawingKeys = Mutex<Set<MTRasterKey>>([])
    init(
      limit: Int, documents: MessageTextDocuments? = nil, rasters: MessageTextRasters = .shared,
      sizes: MessageTextSizes = .shared, workers: Int = MessageTextPrewarm.workers
    ) {
      let store = Store(documents: documents ?? .init(limit: limit), rasters: rasters, sizes: sizes)
      self.store = store
      queue = .init(limit: limit, workers: workers) { text, draws, ctx in
        let split = MTSplit(MarkdownCache.shared.blocks(for: text), ramp: ctx.palette.style.ramp)
        guard split.cited.isEmpty else { return }
        for piece in split.pieces {
          guard case .text(let blocks) = piece.content else { continue }
          let doc = store.prepareDocument(
            text: text, piece: piece, blocks: blocks, palette: ctx.palette, draws: draws
          ) { built in
            let layout = MessageTextPreparedLayout(text: built.text, width: ctx.width)
            let size = MessageTextSize.measure(
              layout.manager, width: ctx.width, topInset: built.topInset)
            store.sizes.store(size, document: built.serial, width: ctx.width)
            built.offer(layout)
          }
          if draws, let style = ctx.raster, ctx.scale > 0 {
            store.rasterizeIfNeeded(doc, width: ctx.width, scale: ctx.scale, style: style)
          }
        }
      }
    }
    func note(
      palette: MTPalette, width: CGFloat, scale: CGFloat = 0, raster: MTRasterStyle? = nil
    ) {
      queue.setContext(.init(palette: palette, width: width, scale: scale, raster: raster)) {
        $0.width == width && $0.palette.style == palette.style
          && (raster == nil || ($0.raster != nil && $0.scale == scale))
      }
    }
    func offer(_ text: String) { queue.offer(text) }
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }
    func focus(at pos: Double, direction: Int) { queue.focus(at: pos, direction: direction) }
    var pendingTexts: [String] { queue.pendingTexts }
    var drawsAhead: Bool { queue.context?.raster != nil }
    var hasContext: Bool { queue.context != nil }
    func takeDocument(for key: MsgDocKey) -> MsgDoc? { store.documents.cached(key) }
    func draw(
      _ doc: MsgDoc, width: CGFloat, scale: CGFloat, style: MTRasterStyle,
      ifNeeded: (@Sendable () -> Bool)? = nil
    ) {
      let key = MTRasterKey(document: doc.serial, width: width, scale: scale)
      guard !store.rasters.contains(key),
        ifNeeded != nil || drawingKeys.withLock({ $0.insert(key).inserted })
      else { return }
      drawing.async { [self] in
        defer { if ifNeeded == nil { _ = drawingKeys.withLock { $0.remove(key) } } }
        if ifNeeded?() != false {
          store.rasterizeIfNeeded(doc, width: width, scale: scale, style: style)
        }
      }
    }
  }
#else
  nonisolated final class MessageTextRunPrewarm: Sendable {
    static let answers = MessageTextRunPrewarm(limit: 256, workers: workers)
    static let prompts = MessageTextRunPrewarm(limit: 64, workers: 1)
    static let workers = Store.defaultWorkers
    struct Context: Sendable {
      var palette: MTPalette
      var width, scale: CGFloat
      var raster: MTRasterStyle
      var wrapsCode = true
      var separatesWideTables = false
    }
    private let queue: MessageTextPrewarmQueue<Context>
    init(
      limit: Int, workers: Int, documents: MessageTextDocuments = .shared,
      rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared
    ) {
      let store = Store(documents: documents, rasters: rasters, sizes: sizes)
      queue = .init(limit: limit, workers: workers) { text, draws, ctx in
        let ramp = ctx.palette.style.ramp
        var split = MTSplit(MarkdownCache.shared.blocks(for: text), ramp: ramp)
        guard split.cited.isEmpty else { return }
        if ctx.separatesWideTables, let minW = split.inlineTable?.width, minW > ctx.width + 0.5,
          let narrow = split.separatingTable(ramp: ramp)
        {
          split = narrow
        }
        for piece in split.separatesTable ? Array(split.pieces.reversed()) : split.pieces {
          guard case .text(let blocks) = piece.content else { continue }
          if split.separatesTable, piece.id != 0,
            !(draws && piece.inlineMath.isEmpty
              && blocks.allSatisfy { MTSplit.drawsAsText($0, ramp: ramp, separatesControls: true) })
          {
            continue
          }
          let doc = store.prepareDocument(
            text: text, piece: piece, blocks: blocks, palette: ctx.palette, draws: draws,
            separatesTable: split.separatesTable)
          if draws && !doc.run.needsHorizontalScroll(width: ctx.width, wrapsCode: ctx.wrapsCode) {
            store.rasterizeIfNeeded(doc, width: ctx.width, scale: ctx.scale, style: ctx.raster)
          } else if store.sizes.size(document: doc.serial, width: ctx.width) == nil {
            store.sizes.store(
              MessageTextSize.measure(doc.run, width: ctx.width), document: doc.serial,
              width: ctx.width)
          }
        }
      }
    }
    func note(_ ctx: Context) {
      queue.setContext(ctx) {
        $0.width == ctx.width && $0.scale == ctx.scale && $0.palette.style == ctx.palette.style
          && $0.wrapsCode == ctx.wrapsCode && $0.separatesWideTables == ctx.separatesWideTables
      }
    }
    func offer(_ text: String) { queue.offer(text) }
    func prioritize(_ texts: [String], at positions: [Double]) {
      queue.prioritize(texts, at: positions, recheck: true)
    }
    func focus(at pos: Double, direction: Int) { queue.focus(at: pos, direction: direction) }
    var context: Context? { queue.context }
  }
  nonisolated extension MessageTextSize {
    static func measure(_ run: MTRun, width: CGFloat) -> Self {
      let stk = MTKit2.makeStack(text: run.text(for: width), width: width)
      return withExtendedLifetime(stk.storage) {
        measure(stk.manager, width: width, topInset: run.topInset)
      }
    }
  }
  nonisolated final class MessageTextRunRedraws: Sendable {
    static let shared = MessageTextRunRedraws(workers: MessageTextRunPrewarm.workers)
    typealias Landed = @MainActor @Sendable (MTRaster) -> Void
    private typealias Req = (doc: MsgDoc, style: MTRasterStyle, pos: Double, landed: [Landed])
    private struct State: Sendable {
      var (waiting, running) = ([:] as [MTRasterKey: Req], [:] as [MTRasterKey: [Landed]])
      var (focus, workers) = (0.0, 0)
    }
    private let workerLimit: Int
    private let store: Store
    private let state = Mutex(State())
    init(workers: Int, rasters: MessageTextRasters = .shared, sizes: MessageTextSizes = .shared) {
      (workerLimit, store) = (
        max(0, workers), Store(documents: .shared, rasters: rasters, sizes: sizes)
      )
    }
    func draw(
      _ doc: MsgDoc, as key: MTRasterKey, style: MTRasterStyle, at pos: Double,
      landed: @escaping Landed
    ) {
      let starts = state.withLock { box -> Bool in
        if box.running[key] != nil {
          box.running[key]?.append(landed)
          return false
        }
        for stale in box.waiting.keys where stale.document == key.document && stale != key {
          box.waiting[stale] = nil
        }
        if var req = box.waiting[key] {
          (req.pos, req.landed) = (pos, req.landed + [landed])
          box.waiting[key] = req
          return false
        }
        box.waiting[key] = (doc, style, pos, [landed])
        guard box.workers < workerLimit else { return false }
        box.workers += 1
        return true
      }
      guard starts else { return }
      Task.detached(priority: .userInitiated) { [self] in
        while let (key, req) = next() {
          let raster = store.rasterizeIfNeeded(
            req.doc, width: key.width, scale: key.scale, style: req.style)
          let landed = state.withLock { $0.running.removeValue(forKey: key) ?? [] }
          MainRunLoop.onMain { for take in landed { take(raster) } }
        }
      }
    }
    func focus(at pos: Double) { state.withLock { $0.focus = pos } }
    private func next() -> (MTRasterKey, Req)? {
      state.withLock { box in
        guard
          let key = box.waiting.min(by: {
            abs($0.value.pos - box.focus) < abs($1.value.pos - box.focus)
          })?.key, let req = box.waiting.removeValue(forKey: key)
        else {
          box.workers -= 1
          return nil
        }
        box.running[key] = req.landed
        return (key, req)
      }
    }
  }
#endif
