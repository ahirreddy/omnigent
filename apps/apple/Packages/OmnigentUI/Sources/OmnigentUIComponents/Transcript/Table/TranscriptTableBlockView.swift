import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor protocol TranscriptTablePieceContent {
  var width: CGFloat { get }
  func makeView(reusing previous: NativeView?) -> NativeView
}

/// Render with the captured context so observing the child never subscribes it to every delta.
protocol TranscriptFigureContent: TranscriptTablePieceContent {
  var isFigure: Bool { get }
  var figureContext: NativeViewContext? { get }
  func makeView(in context: NativeViewContext, reusing previous: NativeView?) -> NativeView
}

extension TranscriptFigureContent {
  func makeView(reusing previous: NativeView?) -> NativeView {
    makeView(in: figureContext ?? NativeViewContext(), reusing: previous)
  }
}

extension MarkdownView {
  func reusing(_ previous: NativeView?, in context: NativeViewContext) -> NativeView {
    guard let view = previous as? NativeMarkdownContent else { return makeView(in: context) }
    update(view, in: context)
    return view
  }
}

/// The conversation relays actions to their latest handlers. A fresh context with
/// the same controls must leave a pending answer and its first responder in place.
private struct RequestPresentation: Equatable {
  let values: NativeViewContext
  let code = MessageCodeFont()

  static func == (lhs: Self, rhs: Self) -> Bool {
    let left = lhs.values
    let right = rhs.values
    return lhs.code == rhs.code && left.omnigentTheme == right.omnigentTheme
      && left.transcriptAppearance == right.transcriptAppearance
      && left.typeRamp == right.typeRamp && left.dynamicTypeSize == right.dynamicTypeSize
      && left.isDark == right.isDark && left.isRightToLeft == right.isRightToLeft
      && left.locale == right.locale && left.colorSchemeContrast == right.colorSchemeContrast
      && left.layoutWidth == right.layoutWidth && left.hasDeviceHinge == right.hasDeviceHinge
      && left.isEnabled == right.isEnabled && left.decisionIDPrefix == right.decisionIDPrefix
      && left.decisionDrafts === right.decisionDrafts
      && left.decisionSurfaces === right.decisionSurfaces
      && left.transcriptTableViewport === right.transcriptTableViewport
      && left.decisionShortcutCardID == right.decisionShortcutCardID
      && left.decisionShortcutIsLive == right.decisionShortcutIsLive
      && left.decisionCodeLayout == right.decisionCodeLayout
      && (left.answerSessionDirectory != nil) == (right.answerSessionDirectory != nil)
      && (left.openDecisionBrowser != nil) == (right.openDecisionBrowser != nil)
      && left.conversationActions.menuSignature == right.conversationActions.menuSignature
  }
}

/// A rich answer can stay selectable while the conversation publishes a newer turn.
private struct AnswerPresentation: Equatable {
  let actions: TranscriptActionSource
  let values: NativeViewContext
  let code = MessageCodeFont()

  init?(_ context: NativeViewContext?) {
    guard let context, let source = context[TranscriptActionSource.self],
      context.pullRequestImageReader == nil
    else { return nil }
    actions = source
    values = context
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    let left = lhs.values
    let right = rhs.values
    #if os(iOS)
      guard left.selectAcrossMessages == right.selectAcrossMessages else { return false }
    #endif
    return lhs.actions == rhs.actions && lhs.code == rhs.code
      && TranscriptTableMetrics(left) == TranscriptTableMetrics(right)
      && left.omnigentTheme == right.omnigentTheme && left.typeRamp == right.typeRamp
      && left.displayScale == right.displayScale && left.isDark == right.isDark
      && left.isRightToLeft == right.isRightToLeft && left.locale == right.locale
      && left.colorSchemeContrast == right.colorSchemeContrast && left.isEnabled == right.isEnabled
      && left.accessibilityVoiceOverEnabled == right.accessibilityVoiceOverEnabled
      && left.markdownBlockIsOpen == right.markdownBlockIsOpen
      && left.accessibilityReduceMotion == right.accessibilityReduceMotion
      && left.accessibilityReduceTransparency == right.accessibilityReduceTransparency
      && left.settingsDefaults === right.settingsDefaults
      && left.transcriptFocus === right.transcriptFocus
      && left.workspaceFileLinks === right.workspaceFileLinks
      && left.copyWithConfirmation == right.copyWithConfirmation
      && left.chatPullRequestScope == right.chatPullRequestScope
  }
}

/// Re-measure only after a native child reports a change. A cell being reused never
/// receives the previous document’s pending height report.
final class TranscriptPieceSlot: NativeSlot {
  private let observation = NativeObservation()
  private var measured: CGSize?
  private var offeredWidth: CGFloat = 0
  private var revision = 0
  private var pending = false
  var sizeChanged: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    sizeDidChange = { [weak self] in self?.scheduleMeasurement() }
  }

  private func prepare(width: CGFloat, reuse: Bool) {
    revision &+= 1
    pending = false
    measured = nil
    offeredWidth = max(0, width)
    if !reuse { content = nil }
  }

  func show(
    _ row: TranscriptTableRow, width: CGFloat, reuse: Bool,
    environment: @escaping @MainActor () -> NativeViewContext?
  ) {
    prepare(width: width, reuse: reuse)
    let render: @MainActor (NativeViewContext?) -> Void = { [weak self] values in
      guard let self else { return }
      content = TranscriptTableRowContent(row: row).makeView(
        in: values ?? NativeViewContext(), reusing: content)
    }
    if row.showsPendingRequest {
      // A card observes its own draft and viewport. Tracking those reads here would
      // detach the card on every edit or visibility report and start another layout.
      observation.bind {
        environment().map { RequestPresentation(values: $0) }
      } update: { presentation in
        render(presentation?.values)
      }
    } else if case .segment(let entry) = row.content,
      case .item(.message(let message)) = entry.segment,
      message.role == .assistant, message.attachments.isEmpty, message.activity == nil
    {
      observeAnswer(environment, render: render)
    } else {
      observation.observe { render(environment()) }
    }
  }

  // Keep the content's own observations live even when a context update is redundant.
  private func observeAnswer(
    _ environment: @escaping @MainActor () -> NativeViewContext?,
    render: @escaping @MainActor (NativeViewContext?) -> Void
  ) {
    let contentWatch = NativeObservation()
    var previous: AnswerPresentation?
    observation.start {
      let context = environment()
      return (context, AnswerPresentation(context))
    } deliver: { context, presentation in
      if let presentation, presentation == previous { return }
      previous = presentation
      contentWatch.observe { render(context) }
    }
  }

  func show(_ root: some TranscriptTablePieceContent, reuse: Bool = true) {
    prepare(width: root.width, reuse: reuse)
    if let figure = root as? any TranscriptFigureContent, figure.isFigure {
      observeAnswer {
        figure.figureContext
      } render: { [weak self] context in
        guard let self else { return }
        content = figure.makeView(in: context ?? NativeViewContext(), reusing: content)
      }
      return
    }
    observation.observe { [weak self] in
      guard let self else { return }
      content = root.makeView(reusing: content)
    }
  }

  func size(at width: CGFloat? = nil) -> CGSize {
    if let width { offeredWidth = max(0, width) }
    let result = contentSizeThatFits(width: offeredWidth)
    measured = result
    return result
  }

  private func scheduleMeasurement() {
    guard measured != nil, !pending else { return }
    pending = true
    let revision = revision
    Task { @MainActor [weak self] in
      guard let self, revision == self.revision else { return }
      pending = false
      guard let previous = measured, size() != previous else { return }
      sizeChanged?()
    }
  }
}

#if os(macOS)
  struct TranscriptTableBlockRoot: TranscriptFigureContent {
    var block: MarkdownBlock?
    var width: CGFloat
    let environment: TranscriptTableEnvironment
    var gridMeasurement: MacMarkdownTable.Measurement?
    var imageFailure: String?
    var mermaid: MermaidBlockView?

    var isFigure: Bool {
      switch block {
      case .math: true
      case .code(let language, _): CodeHighlighting.fenceName(language) == "mermaid"
      default: false
      }
    }

    var figureContext: NativeViewContext? { environment.values }

    func makeView(in values: NativeViewContext, reusing previous: NativeView?) -> NativeView {
      var context = values
      if let links = context.workspaceFileLinks {
        context.openURL = links.openURLAction(fallback: context.openURL)
      }
      if let imageFailure, case .image(let source, let alt) = block {
        return MarkdownImageView(source: source, alt: alt, failure: imageFailure).makeView(
          in: context)
      } else if let mermaid {
        return mermaid.makeView(in: context)
      } else if case .table(let table) = block {
        return MarkdownTableBlock(table: table, measurement: gridMeasurement)
          .makeView(in: context, reusing: previous)
      } else if let block {
        return MarkdownBlockView(block: block).makeView(in: context, reusing: previous)
      }
      return NativeSlot(frame: .zero)
    }
  }

  class TranscriptTablePieceView<Root: TranscriptTablePieceContent>: NativeLayoutView {
    var sizeChanged: (() -> Void)?
    private(set) var rootView: Root
    private let contents = TranscriptPieceSlot(frame: .zero)

    init(rootView: Root) {
      self.rootView = rootView
      super.init(frame: .zero)
      addSubview(contents)
      contents.sizeChanged = { [weak self] in self?.sizeChanged?() }
      contents.show(rootView)
    }

    func present(_ root: Root) {
      rootView = root
      contents.show(root)
    }

    // The owner places the piece at its measured size and handles any subsequent changes.
    override var intrinsicContentSize: CGSize {
      CGSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    var idealSize: CGSize { contents.size() }
    var idealHeight: CGFloat { idealSize.height }
  }

  protocol TranscriptTableBlockSurface: NSView {
    var piece: Int { get }
    var markdownTable: MarkdownTable? { get }
    var idealHeight: CGFloat { get }
    var sizeChanged: (() -> Void)? { get set }
  }

  /// A reusable container for a Markdown block that needs its own view.
  final class TranscriptTableBlockView: TranscriptTablePieceView<TranscriptTableBlockRoot>,
    TranscriptTableBlockSurface
  {
    /// The piece of the message it shows.
    private(set) var piece = -1

    var markdownTable: MarkdownTable? {
      if case .table(let table) = rootView.block { return table }
      return nil
    }

    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableBlockView {
      TranscriptTableBlockView(
        rootView: TranscriptTableBlockRoot(block: nil, width: 0, environment: environment))
    }

    /// Shows piece `piece`'s `block` at `width`, unless it shows it already.
    func show(
      _ block: MarkdownBlock, piece: Int, width: CGFloat, mermaid: MermaidBlockView? = nil,
      imageFailure: String? = nil
    ) {
      guard
        imageFailure != rootView.imageFailure || block != rootView.block || width != rootView.width
          || piece != self.piece
          || mermaid?.presentation?.key != rootView.mermaid?.presentation?.key
          || mermaid?.presentation?.showsCode != rootView.mermaid?.presentation?.showsCode
      else {
        return
      }
      self.piece = piece
      var root = TranscriptTableBlockRoot(
        block: block, width: width, environment: rootView.environment, imageFailure: imageFailure,
        mermaid: mermaid)
      if case .table = block {
        root.gridMeasurement = rootView.gridMeasurement ?? MacMarkdownTable.Measurement()
      }
      present(root)
    }
  }
#endif
