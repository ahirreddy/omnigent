#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileSourceText: UIViewRepresentable {
    let viewer: CodeTextView
    let font: UIFont
    let gutterFont: UIFont
    let lineHeight: CGFloat
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> MobileSourceList { MobileSourceList() }

    func updateUIView(_ list: MobileSourceList, context: Context) {
      list.show(self, scheme: scheme)
    }
  }

  final class MobileSourceList: UICollectionView, UICollectionViewDataSource,
    UICollectionViewDelegate
  {
    private let geometry = MobileSourceLayout()
    private var lines = SourceLines()
    private var state: MobileSourceText?
    private var scheme = ColorScheme.light
    private var highlighter: SyntaxHighlighter?
    private var marks: [Int: [SourceCommentMark]] = [:]
    private var comments: [UInt64: [FileCommentLine]] = [:]
    private var gutter: CGFloat = 0
    private weak var selection: MobileSourceCell?
    private var reveal: Int?

    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      dataSource = self
      delegate = self
      allowsSelection = false
      contentInsetAdjustmentBehavior = .never
      register(MobileSourceCell.self, forCellWithReuseIdentifier: "line")
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ next: MobileSourceText, scheme: ColorScheme) {
      let old = state
      let viewer = next.viewer
      let newText = old?.viewer.preview.text != viewer.preview.text
      let typography = newText || old?.font != next.font || old?.gutterFont != next.gutterFont
      let syntax =
        newText || old?.viewer.preview.language != viewer.preview.language
        || old?.viewer.preview.skipHighlighting != viewer.preview.skipHighlighting
      let annotation =
        newText || old?.viewer.review?.comments != viewer.review?.comments
        || old?.viewer.selectedCommentID != viewer.selectedCommentID
      let marked = old?.viewer.markedLine != viewer.markedLine
      let appearance = self.scheme != scheme
      state = next
      self.scheme = scheme
      if newText { lines = SourceLines(viewer.lines) }
      if syntax {
        highlighter =
          viewer.preview.skipHighlighting
          ? nil : viewer.preview.language.map(SyntaxHighlighter.init(language:))
      }
      if annotation {
        comments = viewer.review?.commentsByLine ?? [:]
        marks = SourceCommentMark.lines(
          lines.text, comments: viewer.review?.comments ?? [], selected: viewer.selectedCommentID)
      }
      if typography || old?.lineHeight != next.lineHeight { updateGeometry(next) }
      if newText {
        reloadData()
        setContentOffset(.zero, animated: false)
      } else if typography || syntax || annotation || marked || appearance {
        for case let cell as MobileSourceCell in visibleCells {
          if let path = indexPath(for: cell) { configure(cell, index: path.item) }
        }
      }
      backgroundColor = scheme == .dark ? UIColor.black.withAlphaComponent(0.15) : .white
      if newText || marked {
        reveal = viewer.markedLine.flatMap { Int(exactly: $0) }.flatMap { number in
          number > 0 && number <= lines.text.count ? number - 1 : nil
        }
        setNeedsLayout()
      }
    }

    private func updateGeometry(_ next: MobileSourceText) {
      let measure = PatchLineMeasure(font: next.font)
      gutter =
        ceil(next.gutterFont.pointSize * 0.7 * CGFloat(max(2, String(lines.text.count).count)))
        + 22
      geometry.documentWidth =
        gutter
        + ceil(
          lines.text.indices.reduce(CGFloat.zero) { width, index in
            max(width, measure.width(of: String(lines.content(index))))
          }) + 16
      geometry.rowHeight = max(next.lineHeight, ceil(next.font.lineHeight))
      geometry.invalidateLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let reveal, bounds.height > 0 else { return }
      self.reveal = nil
      scrollToItem(
        at: IndexPath(item: reveal, section: 0), at: .centeredVertically, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    { lines.text.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath)
      -> UICollectionViewCell
    {
      let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "line", for: path)
      if let cell = cell as? MobileSourceCell { configure(cell, index: path.item) }
      return cell
    }

    private func configure(_ cell: MobileSourceCell, index: Int) {
      guard let state else { return }
      let number = UInt64(index + 1)
      let source = String(lines.content(index))
      let value = NSMutableAttributedString(
        string: source, attributes: [.font: state.font, .foregroundColor: UIColor.label])
      for span in highlighter?.spans(in: source) ?? []
      where span.range.lowerBound >= 0 && span.range.upperBound <= value.length {
        value.addAttribute(
          .foregroundColor, value: UIColor(WorkspaceTheme.tokenColor(span.token, scheme)),
          range: NSRange(location: span.range.lowerBound, length: span.range.count))
      }
      let rowMarks = marks[index] ?? []
      for (ordinal, mark) in rowMarks.enumerated().reversed() {
        guard var range = lines.range(for: mark, on: index),
          let url = SourceCommentMark.link(at: ordinal)
        else { continue }
        range.location -= lines.offsets[index]
        value.addAttributes(
          [
            .link: url,
            .backgroundColor: UIColor.systemYellow.withAlphaComponent(
              mark.id == state.viewer.selectedCommentID ? 0.35 : 0.16),
          ], range: range)
      }
      cell.show(
        value, number: number, gutter: gutter, gutterFont: state.gutterFont,
        commentCount: comments[number]?.count ?? 0)
      cell.contentView.backgroundColor =
        number == state.viewer.markedLine
        ? UIColor(WorkspaceTheme.matchBackground(scheme)) : .clear
      cell.focus = { [weak self] selected in
        self?.selection?.endSelection()
        self?.selection = selected
      }
      cell.openLink = { [weak self] url in
        if let id = SourceCommentMark.comment(for: url, in: rowMarks) {
          self?.state?.viewer.showComment(id)
        }
      }
      cell.openComment = { [weak self] in
        guard let self, let first = self.comments[number]?.first else { return }
        self.state?.viewer.showComment(first.id)
      }
      cell.reviewActions = { [weak self] in self?.reviewActions(for: number) ?? [] }
    }

    func reviewActions(for line: UInt64) -> [UIMenuElement] {
      guard let viewer = state?.viewer else { return [] }
      var actions: [UIMenuElement] = []
      let messages = comments[line] ?? []
      if messages.count > 1 {
        actions.append(
          UIMenu(
            title: "Show Comment",
            children: messages.map { message in
              UIAction(title: message.body) { _ in viewer.showComment(message.id) }
            }))
      }
      guard let review = viewer.review,
        let span = FileTextSpan.line(line, in: viewer.preview.text, path: viewer.path)
      else { return actions }
      if review.canComment {
        actions.append(
          UIAction(
            title: "Comment", image: UIImage(systemName: "text.bubble"),
            identifier: .init("workspace.review.comment")
          ) { _ in viewer.comment(span) })
      }
      if let attach = review.attach {
        actions.append(
          UIAction(
            title: "Attach to Agent", image: UIImage(systemName: "paperclip"),
            identifier: .init("workspace.review.attach")
          ) { _ in attach(span) })
      }
      if let ask = review.ask {
        actions.append(
          UIAction(
            title: "Ask About This", image: UIImage(systemName: "questionmark.bubble"),
            identifier: .init("workspace.review.ask")
          ) { _ in ask(span) })
      }
      actions.append(
        UIAction(title: "Copy Line", image: UIImage(systemName: "doc.on.doc")) { _ in
          WorkspacePlatform.copy(span.text)
        })
      return actions
    }

    func collectionView(
      _ collectionView: UICollectionView,
      contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let index = indexPaths.first?.item, state?.viewer.review != nil else { return nil }
      let actions = reviewActions(for: UInt64(index + 1))
      guard !actions.isEmpty else { return nil }
      return UIContextMenuConfiguration {
        nil
      } actionProvider: { _ in
        UIMenu(children: actions)
      }
    }
  }
#endif
