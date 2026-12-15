import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Renders markdown text: paragraphs, headings, lists and task lists, block quotes, GFM tables,
/// syntax-highlighted fenced code with a copy button, rules, math, and workspace and `data:`
/// images. Text is selectable; links open only for `http(s)`, `mailto` and, with
/// ``WorkspaceFileLinks`` in the environment, workspace files that exist.
@MainActor public struct MarkdownView {
  private let text: String
  private let isStreaming: Bool
  private let linkedText: LinkedChatText?
  private var findQuery: String?
  var sharesCodeWrapPreference = false

  /// Creates the view.
  /// - Parameters:
  ///   - text: Markdown source.
  ///   - isStreaming: The text is still growing: each update parses only its open block.
  ///   - query: The workspace editor’s current Find query.
  public init(_ text: String, isStreaming: Bool = false, highlighting query: String? = nil) {
    self.init(text, isStreaming: isStreaming, linkedText: nil)
    self.findQuery = query
  }

  init(_ text: String, isStreaming: Bool, linkedText: LinkedChatText?) {
    self.linkedText = linkedText
    self.text = text
    self.isStreaming = isStreaming
  }

  /// Creates a selectable document that can be updated in place as the answer streams.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = NativeMarkdownContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the retained document with the newest text, appearance and link destinations.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? NativeMarkdownContent else { return }
    let markdown = linkedText?.markdown ?? text
    switch findQuery == nil ? context.markdownOutputRendering : .rich {
    case .plain:
      let spans = linkedText?.spans ?? []
      view.showCLI(spans.isEmpty ? .plain(text) : .linkedPlain(text, spans), in: context)
    case .styled:
      if isStreaming {
        let blocks = view.memo.blocks(for: markdown, isStreaming: true)
        view.showCLI(.blocks(CLIStyledMarkdown.withCursor(blocks)), in: context)
      } else {
        view.showCLI(.styled(markdown), in: context)
      }
    case .rich:
      let blocks = view.memo.blocks(for: markdown, isStreaming: isStreaming)
      let marked = findQuery.map { query in blocks.map { $0.highlighting(query) } } ?? blocks
      view.show(
        blocks: marked, source: findQuery == nil ? markdown : nil, previous: nil,
        isStreaming: isStreaming, sharesCodeWrapPreference: sharesCodeWrapPreference, in: context)
    }
  }
}

extension NativeViewContext {
  var markdownFillsWidth: Bool {
    get { self[MarkdownFillsWidthOption.self] }
    set { self[MarkdownFillsWidthOption.self] = newValue }
  }

  private enum MarkdownFillsWidthOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
  /// The block below is the one a stream is still writing.
  var markdownBlockIsOpen: Bool {
    get { self[MarkdownBlockIsOpenOption.self] }
    set { self[MarkdownBlockIsOpenOption.self] = newValue }
  }

  private enum MarkdownBlockIsOpenOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

struct MarkdownBlocksView {
  let blocks: [MarkdownBlock]
  /// The preceding block when rendering a group from a longer document.
  var precedingBlock: MarkdownBlock?
  /// The last block is still being streamed.
  var lastIsOpen = false
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = NativeMarkdownContent(frame: .zero)
    view.show(
      blocks: blocks, source: nil, previous: precedingBlock,
      isStreaming: lastIsOpen || context.markdownBlockIsOpen, in: context)
    return view
  }
}

struct MarkdownBlockView {
  let block: MarkdownBlock

  func makeView(in context: NativeViewContext, reusing previous: NativeView? = nil) -> NativeView {
    switch block {
    case .code(let language, let code):
      if CodeHighlighting.fenceName(language) == "mermaid" {
        return MermaidBlockView(source: code).makeView(in: context)
      }
      let configuration = CodeBlockView(code: code, language: language)
      if let panel = previous as? MarkdownCodePanel {
        configuration.update(panel, in: context)
        return panel
      }
      return configuration.makeView(in: context)
    case .quote(let blocks):
      return MarkdownGutterLayout(
        gutter: .fullHeightRule, spacing: 10,
        marker: ThemeBackdrop(.card(tint: .border), in: context, radius: 1),
        content: MarkdownBlocksView(blocks: blocks).makeView(in: context))
    case .list(let ordered, let start, let items):
      return list(ordered: ordered, start: start, items: items, in: context)
    case .table(let table):
      return MarkdownTableBlock(table: table).makeView(in: context, reusing: previous)
    case .image(let source, let alt):
      return MarkdownImageView(source: source, alt: alt).makeView(in: context, reusing: previous)
    case .math(let tex):
      return MathBlockView(tex: tex).makeView(in: context)
    case .videos(let videos):
      return MarkdownVideoRow(videos: videos).makeView(in: context)
    case .paragraph, .heading, .rule, .html:
      return MarkdownBlocksView(blocks: [block]).makeView(in: context)
    }
  }
  private func list(
    ordered: Bool, start: Int, items: [MarkdownListItem], in context: NativeViewContext
  ) -> NativeView {
    let list = NativeStack(spacing: 4)
    for (index, item) in items.enumerated() {
      let task = item.task != .none
      let mark = task ? (item.task == .checked ? "☑" : "☐") : ordered ? "\(start + index)." : "•"
      let font = NativeFont.monospacedDigitSystemFont(
        ofSize: context.typeRamp.body, weight: .regular)
      let marker = contentLabel(mark, font: font, color: .secondaryText, lines: 1)
      if task {
        let description = item.task == .checked ? "Done" : "Not done"
        #if os(macOS)
          marker.setAccessibilityLabel(description)
        #else
          marker.accessibilityLabel = description
        #endif
      }
      var itemContext = context
      itemContext.markdownBlockIsOpen = context.markdownBlockIsOpen && index == items.count - 1
      list.append(
        MarkdownGutterLayout(
          gutter: .baselineMarker, spacing: 6, marker: marker,
          content: MarkdownBlocksView(blocks: item.blocks).makeView(in: itemContext),
          baseline: (context.typeRamp.bodyLineHeight - font.ascender + font.descender) / 2
            + font.ascender))
    }
    return list
  }
}

let codeBlockWordWrapKey = "omnigent:code-block-word-wrap"

struct CodeBlockView {
  let code: String
  let language: String?
  var maxLines: Int?

  func makeView(in context: NativeViewContext) -> NativeView {
    let panel = MarkdownCodePanel(frame: .zero)
    update(panel, in: context)
    return panel
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? MarkdownCodePanel)?.show(self, context)
  }
}

private final class MarkdownCodePanel: NativeLayoutView {
  #if os(macOS)
    private typealias Panel = MacCodeBlock
  #else
    private typealias Panel = MobileBoundedCodeBlock
  #endif
  private var control: BoundControl<Panel>?
  private var defaults = UserDefaults.standard
  private var observer: NativeDefaultsObservation?
  private var applyWrap: (() -> Void)?
  private var wraps: Bool {
    get { defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: codeBlockWordWrapKey) }
  }

  func show(_ block: CodeBlockView, _ context: NativeViewContext) {
    if defaults !== context.settingsDefaults {
      observer = nil
      defaults = context.settingsDefaults
    }
    var current = wraps
    render(block, in: context)
    applyWrap = { [weak self] in
      guard let self, current != self.wraps else { return }
      current = self.wraps
      self.render(block, in: context)
    }
    guard observer == nil else { return }
    observer = NativeDefaultsObservation(defaults) { [weak self] in
      self?.applyWrap?()
    }
  }

  private func render(_ block: CodeBlockView, in context: NativeViewContext) {
    let binding = NativeValue(
      get: { [weak self] in self?.wraps ?? true }, set: { [weak self] in self?.wraps = $0 })
    #if os(macOS)
      let cap = block.maxLines
    #else
      let cap = block.maxLines ?? Int.max
    #endif
    let panel = Panel(
      code: block.code, language: block.language, maxLines: cap, wraps: binding,
      isOpen: context.markdownBlockIsOpen, codeFont: MessageCodeFont())
    if let control {
      control.apply(panel, in: context)
    } else {
      let content = panel.makeView(in: context)
      control = content
      addSubview(content)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    control?.preferredSize(in: limit) ?? .zero
  }
}
