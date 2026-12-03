import OmnigentWorkspaceUI
public import SwiftUI

/// Renders markdown text: paragraphs, headings, lists and task lists, block quotes, GFM tables,
/// syntax-highlighted fenced code with a copy button, rules, math, and workspace and `data:`
/// images. Text is selectable; links open only for `http(s)`, `mailto` and, with
/// ``WorkspaceFileLinks`` in the environment, workspace files that exist.
public struct MarkdownView: View {
  private let text: String
  private let isStreaming: Bool
  private let linkedText: LinkedChatText?
  private var findQuery: String?
  @Environment(\.markdownOutputRendering) private var rendering
  @State private var memo = MarkdownRenderMemo()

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

  /// The rendered blocks, or agent output in its Plain or Styled rendering.
  public var body: some View {
    rendered.countsRenders("markdown")
  }

  @ViewBuilder private var rendered: some View {
    let markdown = linkedText?.markdown ?? text
    switch findQuery == nil ? rendering : .rich {
    case .plain:
      CLISourceText(text: text, isStreaming: isStreaming, referenceSpans: linkedText?.spans ?? [])
    case .styled: CLIStyledMarkdown(text: markdown, isStreaming: isStreaming)
    case .rich:
      let blocks = memo.blocks(for: markdown, isStreaming: isStreaming)
      let marked = findQuery.map { query in blocks.map { $0.highlighting(query) } } ?? blocks
      MarkdownBlocksView(blocks: marked, lastIsOpen: isStreaming)
        .readingProseStyle()
        .tint(Theme.link)
        .modifier(WorkspacePathLinking(paths: isStreaming ? [] : memo.citedPaths(for: markdown)))
    }
  }
}

/// Checks the workspace paths a message cites and routes in-app file links, when the host
/// provided ``WorkspaceFileLinks``.
struct WorkspacePathLinking: ViewModifier {
  private struct Check: Equatable {
    let paths: [CitedPath]
    let scope: WorkspaceFileLinks.Scope
  }
  let paths: [CitedPath]
  @Environment(\.workspaceFileLinks) private var links
  @Environment(\.openURL) private var openURL

  func body(content: Content) -> some View {
    if let links {
      content
        .environment(\.openURL, links.openURLAction(fallback: openURL))
        .task(id: Check(paths: paths, scope: links.scope)) { await links.check(paths) }
    } else {
      content
    }
  }
}

extension EnvironmentValues {
  @Entry var markdownFillsWidth = true
  /// The block below is the one a stream is still writing.
  @Entry var markdownBlockIsOpen = false
}

struct MarkdownBlocksView: View {
  let blocks: [MarkdownBlock]
  /// The preceding block when rendering a group from a longer document.
  var precedingBlock: MarkdownBlock?
  /// The last block is still being streamed.
  var lastIsOpen = false
  @Environment(\.markdownFillsWidth) private var fillsWidth

  var body: some View {
    let openIndex = lastIsOpen ? blocks.lastSourceIndex : nil
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
        MarkdownBlockView(block: block)
          .transformEnvironment(\.markdownBlockIsOpen) { isOpen in
            if index == openIndex { isOpen = true }
          }
          .padding(
            .top,
            TypeRamp.spacing(above: block, after: index > 0 ? blocks[index - 1] : precedingBlock))
      }
    }
    .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
  }
}

/// One block of markdown, as ``MarkdownBlocksView`` stacks them.
struct MarkdownBlockView: View {
  let block: MarkdownBlock
  @Environment(\.markdownFillsWidth) private var fillsWidth
  @Environment(\.typeRamp) private var ramp
  @Environment(\.workspaceFileLinks) private var links

  var body: some View {
    switch block {
    case .paragraph(let text) where text.isQuestionReplyQuote:
      QuestionReplyQuoteLine(line: String(text.characters))
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
    case .paragraph(let text):
      MarkdownParagraphText(
        text: ramp.sizingMath(
          in: ramp.sizingCode(in: linked(text), size: ramp.code), size: ramp.body)
      )
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
    case .heading(let level, let text):
      let size = ramp.heading(level)
      let sized = ramp.sizingCode(
        in: linked(text), size: (size * TypeRamp.codeScale).rounded(.down))
      Text(sized)
        .font(.system(size: size, weight: .semibold))
        .lineHeight(.exact(points: ramp.headingLineHeight(level)))
        .linkPointer(LinkGeometry.spans(in: sized))
        .fileCitationMenu(LinkGeometry.fileCitations(in: sized))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
    case .code(let language, let code):
      if CodeHighlighting.fenceName(language) == "mermaid" {
        MermaidBlockView(source: code)
      } else {
        CodeBlockView(code: code, language: language)
      }
    case .quote(let blocks):
      MarkdownGutterLayout(gutter: .fullHeightRule, spacing: Theme.Spacing.medium) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(.tertiary)
          .frame(width: 3)
        MarkdownBlocksView(blocks: blocks)
          .foregroundStyle(.secondary)
      }
    case .list(let ordered, let start, let items):
      MarkdownListView(ordered: ordered, start: start, items: items)
    case .table(let table):
      MarkdownTableBlock(table: table)
    case .rule:
      Divider().padding(.vertical, Theme.Spacing.extraSmall)
    case .html(let raw):
      Text(verbatim: raw)
        .font(CodeTypography.shared.font(size: ramp.code))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case .image(let source, let alt):
      MarkdownImageView(source: source, alt: alt)
        .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
    case .math(let tex):
      MathBlockView(tex: tex)
    case .videos(let videos):
      MarkdownVideoRow(videos: videos)
    }
  }

  /// `text` with the workspace files it cites linked, once they are known to exist.
  private func linked(_ text: AttributedString) -> AttributedString {
    links?.linking(text) ?? text
  }
}

private struct MarkdownListView: View {
  let ordered: Bool
  let start: Int
  let items: [MarkdownListItem]

  var body: some View {
    VStack(alignment: .leading, spacing: TypeRamp.listSpacing) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        MarkdownGutterLayout(gutter: .baselineMarker, spacing: Theme.Spacing.small) {
          marker(index: index, item: item)
            .frame(minWidth: ordered ? 22 : 12, alignment: .trailing)
          MarkdownBlocksView(blocks: item.blocks)
        }
      }
    }
  }

  @ViewBuilder
  private func marker(index: Int, item: MarkdownListItem) -> some View {
    if item.task != .none {
      let checked = item.task == .checked
      Image(systemName: checked ? "checkmark.square.fill" : "square")
        .foregroundStyle(checked ? ThemeColor.primary : ThemeColor.secondary)
        .accessibilityLabel(checked ? "Done" : "Not done")
    } else if ordered {
      Text(verbatim: "\(start + index).")
        .monospacedDigit()
        .foregroundStyle(.secondary)
    } else {
      Text(verbatim: "\u{2022}")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
  }
}

struct MarkdownTableView: View {
  let table: MarkdownTable
  @Environment(\.workspaceFileLinks) private var links
  @Environment(\.typeRamp) private var ramp

  /// Above and below a cell's text.
  static let rowPadding: CGFloat = 10

  var body: some View {
    SidewaysScrollView {
      // Open rows set apart by rules: no frame, fill or stripes. The header's rule is the
      // stronger one.
      Grid(alignment: .leading, horizontalSpacing: MessageTableColumns.spacing, verticalSpacing: 0)
      {
        GridRow {
          ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
            cellView(cell, column: column)
              .font(.system(size: ramp.body, weight: .semibold))
          }
        }
        rule(ThemeColor.border)
        ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
          if index > 0 { rule(ThemeColor.hover) }
          GridRow {
            ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
              cellView(cell, column: column)
                .font(.system(size: ramp.body))
            }
          }
        }
      }
    }
    .scrollIndicators(.automatic)
  }

  private func rule(_ color: ThemeColor) -> some View {
    Rectangle().fill(color).frame(height: 1).gridCellUnsizedAxes(.horizontal)
  }

  private func cellView(_ text: AttributedString, column: Int) -> some View {
    let alignment = column < table.alignments.count ? table.alignments[column] : .leading
    let linked = links?.linking(text) ?? text
    return Text(linked)
      .linkPointer(LinkGeometry.spans(in: linked))
      .fileCitationMenu(LinkGeometry.fileCitations(in: linked))
      .textSelection(.enabled)
      .multilineTextAlignment(textAlignment(alignment))
      .frame(
        minWidth: MessageTableColumns.minimum, maxWidth: MessageTableColumns.maximum,
        alignment: frameAlignment(alignment)
      )
      .padding(.vertical, Self.rowPadding)
      .gridColumnAlignment(horizontalAlignment(alignment))
  }

  private func textAlignment(_ alignment: MarkdownAlignment) -> TextAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  private func frameAlignment(_ alignment: MarkdownAlignment) -> Alignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }

  private func horizontalAlignment(_ alignment: MarkdownAlignment) -> HorizontalAlignment {
    switch alignment {
    case .leading: .leading
    case .center: .center
    case .trailing: .trailing
    }
  }
}

/// Where the choice to wrap long code lines is kept (the web's key).
let codeBlockWordWrapKey = "omnigent:code-block-word-wrap"

/// Selectable code with a language header, wrap control and copy confirmation.
struct CodeBlockView: View {
  let code: String
  let language: String?
  var maxLines: Int?
  /// One choice for every block, kept across sessions and launches, as the web's
  /// `codeWrapPreferences`.
  @AppStorage(codeBlockWordWrapKey) private var wrapsLines = true
  @Environment(\.typeRamp) private var ramp
  @Environment(\.colorScheme) private var scheme
  @Environment(\.markdownBlockIsOpen) private var isOpen

  @Environment(\.layoutDirection) private var direction

  var body: some View {
    #if os(macOS)
      if let maxLines, direction == .leftToRight {
        MacBoundedCodeBlock(
          code: code, language: language, maxLines: maxLines, wraps: $wrapsLines,
          isOpen: isOpen, codeFont: MessageCodeFont())
      } else {
        codeBlock
      }
    #elseif os(iOS)
      mobileBlock(wraps: $wrapsLines, isOpen: isOpen) { codeBlock }
    #else
      codeBlock
    #endif
  }

  private var codeBlock: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Theme.Spacing.small) {
        Text(verbatim: CodeLanguageName.label(for: language))
          .font(Theme.Typography.section)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .layoutPriority(1)
        Spacer(minLength: Theme.Spacing.small)
        #if os(iOS)
          CodeWrapControl(wraps: $wrapsLines)
            .frame(width: Theme.Control.target, height: Theme.Control.target)
        #else
          Toggle(isOn: $wrapsLines) {
            Image(systemName: "text.word.spacing")
          }
          .toggleStyle(.button)
          .buttonStyle(.borderless)
          .frame(minWidth: Theme.Control.target, minHeight: Theme.Control.target)
          .foregroundStyle(.secondary)
          .help(wrapsLines ? "Scroll long lines" : "Wrap long lines")
          .accessibilityLabel("Wrap code lines")
        #endif
        CodeBlockDownloadButton(code: code, language: language)
        CopyButton(text: code, label: "Copy code", showsLabel: true)
      }
      .padding(.horizontal, Theme.Spacing.medium)
      .padding(.vertical, Theme.Spacing.extraSmall)
      .background(ThemeColor.hover)
      Divider()
      if let maxLines {
        BoundedScrollView(
          maxHeight: ramp.codeLineHeight * CGFloat(maxLines) + Theme.Spacing.extraLarge
        ) {
          codeBody
        }
      } else {
        codeBody
      }
    }
    .background(ThemeColor.codeSurface)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.Radius.large).strokeBorder(ThemeColor.border)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Code block, \(CodeLanguageName.label(for: language))")
  }

  @ViewBuilder private var codeBody: some View {
    if wrapsLines {
      codeText.frame(maxWidth: .infinity, alignment: .leading)
    } else {
      SidewaysScrollView {
        codeText.fixedSize(horizontal: true, vertical: true)
      }
    }
  }

  /// The code, colored unless its block is still streaming (it colors once, when it closes).
  private var codeText: some View {
    let highlighted =
      isOpen ? nil : CodeHighlightCache.shared.attributed(code, language: language, scheme: scheme)
    return Text(highlighted ?? AttributedString(code))
      .font(CodeTypography.shared.font(size: ramp.code))
      .lineHeight(.exact(points: ramp.codeLineHeight))
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .padding(Theme.Spacing.large)
  }
}
