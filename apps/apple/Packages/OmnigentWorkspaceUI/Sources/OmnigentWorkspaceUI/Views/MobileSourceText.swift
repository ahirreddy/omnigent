#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  final class MobileSourceList: UICollectionView, UICollectionViewDataSource,
    UICollectionViewDelegate
  {
    private let geometry = MobileSourceLayout()
    private var lines = SourceLines()
    private var state: SourcePresentation?
    private var scheme = InterfaceScheme.light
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

    func show(_ next: SourcePresentation, scheme: InterfaceScheme) {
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

    private func updateGeometry(_ next: SourcePresentation) {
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
          .foregroundColor, value: WorkspaceTheme.tokenColor(span.token, scheme),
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
        ? WorkspaceTheme.matchBackground(scheme) : .clear
      cell.focus = { [weak self] selected in
        self?.selection?.endSelection()
        self?.selection = selected
      }
      cell.commentMarks = rowMarks
      cell.showComment = { [weak self] id in self?.state?.viewer.showComment(id) }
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
      guard let commands = viewer.reviewCommands(for: line) else { return actions }
      actions += commands.actions.map { command in
        UIAction(
          title: String(localized: command.title), image: UIImage(systemName: command.symbol),
          identifier: .init(command.id)
        ) { _ in command.perform() }
      }
      actions.append(
        UIAction(title: "Copy Line", image: UIImage(systemName: "doc.on.doc")) { _ in
          Pasteboard.copy(commands.span.text)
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

  // MARK: - Selection

  /// Read-only code acquires UIKit's native selection and link handling on the first touch.
  enum MobileCodeSelection {
    static func editor(
      in frame: CGRect, source: NSAttributedString, lineBreakMode: NSLineBreakMode = .byClipping
    ) -> UITextView {
      let view = UITextView(frame: frame)
      view.backgroundColor = .clear
      view.isEditable = false
      view.isScrollEnabled = false
      view.isSelectable = true
      view.textContainerInset = .zero
      view.textContainer.lineFragmentPadding = 0
      view.textContainer.maximumNumberOfLines = 1
      view.textContainer.lineBreakMode = lineBreakMode
      view.attributedText = source
      return view
    }
  }

  final class MobileSourceCell: UICollectionViewCell, UITextViewDelegate {
    private let source = SourceLabel()
    private let label = UILabel()
    private var marker: UIButton?
    private(set) var editor: UITextView?
    private var gutter: CGFloat = 0
    private var number: UInt64?
    var commentMarks: [SourceCommentMark] = []
    var showComment: ((String) -> Void)?
    var openComment: (() -> Void)?
    var reviewActions: (() -> [UIMenuElement])?
    var focus: ((MobileSourceCell) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = false
      label.textAlignment = .right
      label.isAccessibilityElement = false
      source.lineBreakMode = .byClipping
      source.owner = self
      contentView.addSubview(label)
      contentView.addSubview(source)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(
      _ value: NSAttributedString, number: UInt64, gutter: CGFloat, gutterFont: UIFont,
      commentCount: Int
    ) {
      if self.number != number || source.attributedText?.string != value.string { endSelection() }
      self.number = number
      self.gutter = gutter
      label.text = String(number)
      label.font = gutterFont
      label.textColor = commentCount == 0 ? .tertiaryLabel : .secondaryLabel
      updateMarker(count: commentCount, number: number)
      if source.attributedText != value {
        source.attributedText = value
        if let editor {
          let selection = editor.selectedRange
          editor.attributedText = value
          editor.selectedRange = selection
        }
      }
      source.accessibilityIdentifier = "workspace.code.line.\(number)"
      source.accessibilityLabel = value.string
      setNeedsLayout()
    }

    private func updateMarker(count: Int, number: UInt64) {
      guard count > 0 else {
        marker?.removeFromSuperview()
        marker = nil
        return
      }
      let button = marker ?? UIButton(type: .system)
      if marker == nil {
        button.setImage(
          UIImage(
            systemName: "text.bubble.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9)), for: .normal)
        button.contentHorizontalAlignment = .left
        button.addAction(
          UIAction { [weak self] _ in self?.openComment?() }, for: .primaryActionTriggered)
        marker = button
        contentView.addSubview(button)
      }
      button.accessibilityLabel = "\(count) comments on line \(number)"
      button.accessibilityIdentifier = "workspace.code.comment.\(number)"
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      label.frame = CGRect(
        x: rtl ? bounds.width - gutter + 10 : 0, y: 0, width: gutter - 10, height: bounds.height)
      marker?.frame = CGRect(
        x: rtl ? bounds.width - gutter + 4 : 0, y: 0, width: gutter - 4, height: bounds.height)
      source.frame = CGRect(
        x: rtl ? 0 : gutter, y: 0, width: max(0, bounds.width - gutter), height: bounds.height)
      editor?.frame = editorFrame
    }

    private var editorFrame: CGRect {
      let height = ceil(source.font.lineHeight)
      return CGRect(
        x: source.frame.minX, y: floor((bounds.height - height) / 2), width: source.frame.width,
        height: height)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, editor == nil, source.frame.contains(point) {
        _ = beginSelection()
      }
      return super.hitTest(point, with: event)
    }

    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      focus?(self)
      let editor = MobileCodeSelection.editor(
        in: editorFrame, source: source.attributedText ?? NSAttributedString())
      editor.delegate = self
      editor.linkTextAttributes = [:]
      editor.accessibilityIdentifier = source.accessibilityIdentifier
      contentView.addSubview(editor)
      source.isHidden = true
      self.editor = editor
      return editor
    }

    func endSelection() {
      editor?.removeFromSuperview()
      editor = nil
      source.isHidden = false
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return linkAction(url, range: textItem.range, in: textView)
    }

    func linkAction(_ url: URL, range: NSRange, in sender: UITextView) -> UIAction? {
      guard let id = comment(for: url, range: range, in: sender) else { return nil }
      return UIAction { [weak self, weak sender] _ in
        guard let self, let sender, comment(for: url, range: range, in: sender) == id else {
          return
        }
        showComment?(id)
      }
    }

    private func comment(for url: URL, range: NSRange, in sender: UITextView) -> String? {
      guard editor === sender, let source = sender.attributedText,
        range.location >= 0, range.location < source.length, range.length > 0,
        range.length <= source.length - range.location,
        unsafe source.attribute(.link, at: range.location, effectiveRange: nil) as? URL == url
      else { return nil }
      return SourceCommentMark.comment(for: url, in: commentMarks)
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      UIMenu(children: suggestedActions + (reviewActions?() ?? []))
    }

    private final class SourceLabel: UILabel {
      weak var owner: MobileSourceCell?

      override func accessibilityActivate() -> Bool {
        guard let editor = owner?.beginSelection() else { return false }
        editor.becomeFirstResponder()
        editor.selectAll(nil)
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
        return true
      }
    }
  }

  // MARK: - Document

  /// Two-axis document geometry. A diff supplies row edges for its taller hunk headers.
  final class MobileSourceLayout: UICollectionViewLayout {
    var rowHeight: CGFloat = 17
    var documentWidth: CGFloat = 0
    var inset: CGFloat = 6
    var rowEdges: [CGFloat] = []

    override var collectionViewContentSize: CGSize {
      guard let collectionView else { return .zero }
      return CGSize(
        width: max(collectionView.bounds.width, documentWidth),
        height: 2 * inset
          + (rowEdges.last ?? CGFloat(collectionView.numberOfItems(inSection: 0)) * rowHeight))
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard let collectionView, !rect.isNull else { return [] }
      let count = collectionView.numberOfItems(inSection: 0)
      if !rowEdges.isEmpty {
        let first = min(count, row(at: rect.minY - inset))
        let last = min(count, row(at: rect.maxY - inset) + 1)
        return (first..<max(first, last)).compactMap {
          layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
        }
      }
      let first = Int(min(CGFloat(count), max(0, floor((rect.minY - inset) / rowHeight))))
      let last = Int(
        min(CGFloat(count), max(CGFloat(first), ceil((rect.maxY - inset) / rowHeight))))
      return (first..<last).compactMap {
        layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
      }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      guard rowEdges.isEmpty || rowEdges.indices.contains(path.item + 1) else { return nil }
      let item = UICollectionViewLayoutAttributes(forCellWith: path)
      let top = rowEdges.isEmpty ? CGFloat(path.item) * rowHeight : rowEdges[path.item]
      let height = rowEdges.isEmpty ? rowHeight : rowEdges[path.item + 1] - top
      item.frame = CGRect(
        x: 0, y: inset + top, width: collectionViewContentSize.width, height: height)
      return item
    }

    func row(at ordinate: CGFloat) -> Int {
      var lower = 0
      var upper = rowEdges.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if rowEdges[middle] <= ordinate { lower = middle + 1 } else { upper = middle }
      }
      return max(0, lower - 1)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      collectionView?.bounds.size != newBounds.size
    }
  }
#endif
