import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keeps the runs of a streaming document in place as its open block grows.
final class NativeMarkdownContent: NativeLayoutView {
  let memo = MarkdownRenderMemo()
  private let observation = NativeObservation()
  private var resolution: Task<Void, Never>?
  private var typesetting: Task<Void, Never>?
  private var ready: [RichBlockRequest: RenderedRichBlock] = [:]
  private var requests: [RichBlockRequest] = []
  private var check: LinkCheck?
  private var context = NativeViewContext()
  private var split = MessageTextSplit([], ramp: .init(body: TypeRamp.defaultBody))
  private var source: String?
  private var isStreaming = false
  private var pieces: [Piece] = []
  private var revision = 0

  private struct LinkCheck: Equatable {
    let links: ObjectIdentifier
    let scope: WorkspaceFileLinks.Scope
    let paths: [CitedPath]
  }

  private struct Piece {
    var gap: CGFloat
    var view: NativeView
    var block: MarkdownBlock?
    var open = false
    var revision = 0
  }

  isolated deinit {
    typesetting?.cancel()
    resolution?.cancel()
  }

  func showCLI(_ spec: CLITextSpec, in context: NativeViewContext) {
    observation.cancel()
    checkLinks(nil, paths: [])
    typeset([])
    self.context = context
    let cli = pieces.first?.view as? NativeCLIText ?? NativeCLIText(frame: .zero)
    cli.show(spec, in: context)
    install([Piece(gap: 0, view: cli)])
  }

  func show(
    blocks: [MarkdownBlock], source: String?, previous: MarkdownBlock?,
    isStreaming: Bool, sharesCodeWrapPreference: Bool = false, in context: NativeViewContext
  ) {
    self.source = source
    self.context = context
    self.isStreaming = isStreaming
    revision &+= 1
    let ramp = context.typeRamp
    #if os(macOS)
      // Keep regular messages selectable across code fences. Disclosure panels share wrap settings.
      let separatesControls = sharesCodeWrapPreference
    #else
      let separatesControls = true
    #endif
    if let source, !isStreaming {
      split = MessageTextSplits.shared.split(
        source, ramp: ramp, separatesControls: separatesControls)
    } else {
      split = MessageTextSplit(blocks, ramp: ramp, separatesControls: separatesControls)
    }
    if let previous, let first = blocks.first, let piece = split.pieces.first {
      split.pieces[0] = MessageTextPiece(
        id: piece.id, gapAbove: ramp.spacing(above: first, after: previous),
        content: piece.content, inlineMath: piece.inlineMath)
    }
    if let links = context.workspaceFileLinks {
      self.context.openURL = links.openURLAction(fallback: context.openURL)
    }
    let last = split.pieces.last { piece in
      if case .block(.videos) = piece.content { return false }
      return true
    }?.id
    var math = [RichBlockRequest]()
    for index in split.pieces.indices {
      if isStreaming, index == last, case .text(let blocks) = split.pieces[index].content {
        split.pieces[index].inlineMath = MarkdownBlock.inlineMath(in: blocks.dropLast())
      }
      for tex in split.pieces[index].inlineMath {
        let request = RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
        if !math.contains(request) { math.append(request) }
      }
    }
    typeset(math)
    observation.observe { [weak self] in self?.render(last: last) }
  }

  private func render(last: Int?) {
    let links = isStreaming ? nil : context.workspaceFileLinks
    checkLinks(links, paths: split.cited)
    let linked = links.map { links in split.cited.map { links.link(for: $0) } } ?? []
    let code = MessageCodeFont()
    var rendered: [Piece] = []
    for piece in split.pieces {
      let previous = pieces.indices.contains(piece.id) ? pieces[piece.id] : nil
      let open = isStreaming && piece.id == last
      switch piece.content {
      case .text(let blocks):
        let run = MessageTextBlocksView(
          source: source.map {
            MessageTextSource(
              text: $0, piece: piece.id,
              separatesControls: split.separatesControls && split.pieces.count > 1)
          },
          blocks: blocks, linked: linked, math: readyMath(piece.inlineMath), code: code,
          fillsWidth: context.markdownFillsWidth, isStreaming: isStreaming,
          lastBlockIsOpen: open)
        let view: BoundControl<MessageTextBlocksView>
        if let retained = previous?.view as? BoundControl<MessageTextBlocksView> {
          retained.apply(run, in: context)
          view = retained
        } else {
          view = run.makeView(in: context)
        }
        #if os(macOS)
          view.control.content?.wrappingChanged = { [weak self] in self?.invalidateMeasurement() }
        #endif
        rendered.append(Piece(gap: piece.gapAbove, view: view))
      case .block(let block):
        if let previous, previous.block == block, previous.open == open,
          previous.revision == revision, !(previous.view is TableCardView)
        {
          rendered.append(previous)
        } else {
          let view = MarkdownBlockView(block: block)
            .makeView(in: context.setting(\.markdownBlockIsOpen, open), reusing: previous?.view)
          rendered.append(
            Piece(
              gap: piece.gapAbove, view: view, block: block, open: open, revision: revision))
        }
      }
    }
    install(rendered)
  }

  private func install(_ rendered: [Piece]) {
    for (index, piece) in pieces.enumerated()
    where !rendered.indices.contains(index) || rendered[index].view !== piece.view {
      piece.view.removeFromSuperview()
    }
    for (index, piece) in rendered.enumerated()
    where !pieces.indices.contains(index) || pieces[index].view !== piece.view {
      #if os(macOS)
        if let image = piece.view as? BoundControl<MacPullRequestImage> {
          image.control.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
        }
      #endif
      addSubview(piece.view)
    }
    pieces = rendered
    invalidateMeasurement()
  }

  private func checkLinks(_ links: WorkspaceFileLinks?, paths: [CitedPath]) {
    let next = links.map { LinkCheck(links: ObjectIdentifier($0), scope: $0.scope, paths: paths) }
    guard check != next else { return }
    check = next
    resolution?.cancel()
    guard let links, !paths.isEmpty else { return }
    resolution = Task { await links.check(paths) }
  }

  private func readyMath(_ spans: [String]) -> [String: RenderedRichBlock] {
    var images: [String: RenderedRichBlock] = [:]
    for tex in spans {
      let request = RichBlockRequest(
        kind: .math(display: false, size: context.typeRamp.body), source: tex)
      images[tex] = ready[request] ?? RichBlockRenderer.shared.cached(request)
    }
    return images
  }

  private func typeset(_ math: [RichBlockRequest]) {
    guard math != requests else { return }
    requests = math
    typesetting?.cancel()
    ready = ready.filter { math.contains($0.key) }
    let missing = math.filter { ready[$0] == nil && RichBlockRenderer.shared.cached($0) == nil }
    guard !missing.isEmpty else { return }
    typesetting = Task { [weak self] in
      var completed: [RichBlockRequest: RenderedRichBlock] = [:]
      for request in missing {
        guard !Task.isCancelled else { return }
        // Invalid TeX retains the Unicode text in the document.
        completed[request] = try? await RichBlockRenderer.shared.render(request)
      }
      guard let self, !Task.isCancelled, !completed.isEmpty else { return }
      ready.merge(completed) { _, new in new }
      let last = split.pieces.last { piece in
        if case .block(.videos) = piece.content { return false }
        return true
      }?.id
      observation.observe { [weak self] in self?.render(last: last) }
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, place: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, place: true)
  }

  private func measure(width: CGFloat?, place: Bool) -> CGSize {
    var size = CGSize.zero
    let fillsWidth = context.markdownFillsWidth
    for piece in pieces {
      let content = piece.view.contentSizeThatFits(width: width)
      size.height += piece.gap
      if place {
        let length = fillsWidth ? width ?? content.width : content.width
        let origin = isLayoutRightToLeft ? (width ?? length) - length : 0
        piece.view.place(
          in: CGRect(x: origin, y: size.height, width: length, height: content.height))
      }
      size.width = max(size.width, content.width)
      size.height += content.height
    }
    if fillsWidth, let width { size.width = width }
    return size
  }
}
