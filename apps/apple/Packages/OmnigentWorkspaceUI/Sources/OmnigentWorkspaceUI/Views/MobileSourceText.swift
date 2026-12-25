#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  typealias PlatformSourceView = MobileSourceList
  final class MobileSourceList: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let geometry = MobileSourceLayout()
    private var lines = SourceLines(), viewer: CodeTextView?, font = WorkspaceTheme.code, gutterFont = WorkspaceTheme.gutter
    private var lineHeight: CGFloat = 0, gutter: CGFloat = 0, scheme = InterfaceScheme.light, reveal: Int?
    private var highlighter: SyntaxHighlighter?, marks: [Int: [SourceCommentMark]] = [:], comments: [UInt64: [FileCommentLine]] = [:]
    private weak var selection: MobileSourceCell?
    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      (dataSource, delegate, allowsSelection, contentInsetAdjustmentBehavior) = (self, self, false, .never)
      register(MobileSourceCell.self, forCellWithReuseIdentifier: "line")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: CodeTextView, font nextFont: UIFont, gutterFont nextGutter: UIFont, lineHeight nextHeight: CGFloat, scheme: InterfaceScheme, locale: Locale = .current) {
      let old = viewer, newText = old?.preview.text != next.preview.text, typography = newText || font != nextFont || gutterFont != nextGutter
      let syntax = newText || old?.preview.language != next.preview.language || old?.preview.skipHighlighting != next.preview.skipHighlighting
      let annotation = newText || old?.review?.comments != next.review?.comments || old?.selectedCommentID != next.selectedCommentID
      let (marked, appearance, heightChanged) = (old?.markedLine != next.markedLine, self.scheme != scheme, lineHeight != nextHeight)
      (viewer, font, gutterFont, lineHeight, self.scheme) = (next, nextFont, nextGutter, nextHeight, scheme)
      if newText { lines = SourceLines(next.lines) }
      if syntax { highlighter = next.highlighter }
      if annotation {
        comments = next.review?.commentsByLine ?? [:]
        marks = SourceCommentMark.lines(lines.text, comments: next.review?.comments ?? [], selected: next.selectedCommentID)
      }
      if typography || heightChanged { updateGeometry() }
      if newText {
        reloadData()
        setContentOffset(.zero, animated: false)
      } else if typography || syntax || annotation || marked || appearance {
        for case let cell as MobileSourceCell in visibleCells { if let path = indexPath(for: cell) { configure(cell, index: path.item) } }
      }
      backgroundColor = CodeTextView.backgroundColor(scheme)
      if newText || marked {
        reveal = next.markedIndex(lineCount: lines.text.count)
        setNeedsLayout()
      }
    }
    private func updateGeometry() {
      let measure = PatchLineMeasure(font: font)
      gutter = ceil(gutterFont.pointSize * 0.7 * CGFloat(max(2, String(lines.text.count).count))) + 22
      let widest = lines.text.indices.reduce(CGFloat.zero) { max($0, measure.width(of: String(lines.content($1)))) }
      (geometry.documentWidth, geometry.rowHeight) = (gutter + ceil(widest) + 16, max(lineHeight, ceil(font.lineHeight)))
      geometry.invalidateLayout()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard let reveal, bounds.height > 0 else { return }
      self.reveal = nil
      scrollToItem(at: IndexPath(item: reveal, section: 0), at: .centeredVertically, animated: false)
    }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { lines.text.count }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
      let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "line", for: path)
      if let cell = cell as? MobileSourceCell { configure(cell, index: path.item) }
      return cell
    }
    private func configure(_ cell: MobileSourceCell, index: Int) {
      guard let viewer else { return }
      let (number, source) = (UInt64(index + 1), String(lines.content(index)))
      let value = NSMutableAttributedString(string: source, attributes: [.font: font, .foregroundColor: UIColor.label])
      for span in highlighter?.spans(in: source) ?? [] where span.range.lowerBound >= 0 && span.range.upperBound <= value.length {
        value.addAttribute(.foregroundColor, value: WorkspaceTheme.tokenColor(span.token, scheme), range: NSRange(location: span.range.lowerBound, length: span.range.count))
      }
      let rowMarks = marks[index] ?? []
      for (ordinal, mark) in rowMarks.enumerated().reversed() {
        guard var range = lines.range(for: mark, on: index), let url = SourceCommentMark.link(at: ordinal) else { continue }
        range.location -= lines.offsets[index]
        value.addAttributes([.link: url, .backgroundColor: SourceCommentMark.highlightColor(selected: mark.id == viewer.selectedCommentID)], range: range)
      }
      cell.show(value, number: number, gutter: gutter, gutterFont: gutterFont, commentCount: comments[number]?.count ?? 0)
      cell.contentView.backgroundColor = number == viewer.markedLine ? WorkspaceTheme.matchBackground(scheme) : .clear
      cell.focus = { [weak self] selected in
        self?.selection?.endSelection()
        self?.selection = selected
      }
      (cell.commentMarks, cell.showComment, cell.openComment, cell.reviewActions) = (
        rowMarks, { [weak self] in self?.viewer?.showComment($0) },
        { [weak self] in if let first = self?.comments[number]?.first { self?.viewer?.showComment(first.id) } },
        { [weak self] in self?.reviewActions(for: number) ?? [] })
    }
    func reviewActions(for line: UInt64) -> [UIMenuElement] {
      guard let viewer else { return [] }
      let items = viewer.reviewMenuItems(for: line, comments: comments[line] ?? [])
      return items.isEmpty ? [] : NativeMenu.makeUIMenu(items).children
    }
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
      guard let index = indexPaths.first?.item, viewer?.review != nil else { return nil }
      let actions = reviewActions(for: UInt64(index + 1))
      return actions.isEmpty ? nil : UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: actions) })
    }
  }
  enum MobileCodeSelection {
    static func editor(in frame: CGRect, source: NSAttributedString, lineBreakMode: NSLineBreakMode = .byClipping) -> UITextView {
      let view = UITextView(frame: frame)
      (view.backgroundColor, view.isEditable, view.isScrollEnabled, view.isSelectable, view.textContainerInset,
        view.textContainer.lineFragmentPadding, view.textContainer.maximumNumberOfLines, view.textContainer.lineBreakMode, view.attributedText) = (
        .clear, false, false, true, .zero, 0, 1, lineBreakMode, source)
      return view
    }
    static func activate(_ editor: UITextView) -> Bool {
      editor.becomeFirstResponder()
      editor.selectAll(nil)
      unsafe UIAccessibility.post(notification: .layoutChanged, argument: editor)
      return true
    }
  }
  final class MobileSourceCell: UICollectionViewCell, UITextViewDelegate {
    private let source = SourceLabel(), label = UILabel()
    private var marker: UIButton?, gutter: CGFloat = 0, number: UInt64?
    private(set) var editor: UITextView?
    var commentMarks: [SourceCommentMark] = [], showComment: ((String) -> Void)?, openComment: (() -> Void)?
    var reviewActions: (() -> [UIMenuElement])?, focus: ((MobileSourceCell) -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (isAccessibilityElement, label.textAlignment, label.isAccessibilityElement, source.lineBreakMode, source.owner) = (false, .right, false, .byClipping, self)
      contentView.addSubviews([label, source])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ value: NSAttributedString, number: UInt64, gutter: CGFloat, gutterFont: UIFont, commentCount: Int) {
      if self.number != number || source.attributedText?.string != value.string { endSelection() }
      (self.number, self.gutter, label.text, label.font, label.textColor) = (number, gutter, String(number), gutterFont, commentCount == 0 ? .tertiaryLabel : .secondaryLabel)
      updateMarker(count: commentCount, number: number)
      if source.attributedText != value {
        source.attributedText = value
        if let editor {
          let selection = editor.selectedRange
          (editor.attributedText, editor.selectedRange) = (value, selection)
        }
      }
      (source.accessibilityIdentifier, source.accessibilityLabel) = ("workspace.code.line.\(number)", value.string)
      setNeedsLayout()
    }
    private func updateMarker(count: Int, number: UInt64) {
      guard count > 0 else {
        contentView.installChild(&marker, nil)
        return
      }
      let button = contentView.reuseChild(&marker) {
        let created = UIButton(type: .system)
        created.setImage(UIImage(systemName: "text.bubble.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9)), for: .normal)
        created.contentHorizontalAlignment = .left
        created.addAction(UIAction { [weak self] _ in self?.openComment?() }, for: .primaryActionTriggered)
        return created
      }
      (button.accessibilityLabel, button.accessibilityIdentifier) = ("\(count) comments on line \(number)", "workspace.code.comment.\(number)")
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      let (bounds, rtl) = (contentView.bounds, effectiveUserInterfaceLayoutDirection == .rightToLeft)
      label.frame = CGRect(x: rtl ? bounds.width - gutter + 10 : 0, y: 0, width: gutter - 10, height: bounds.height)
      marker?.frame = CGRect(x: rtl ? bounds.width - gutter + 4 : 0, y: 0, width: gutter - 4, height: bounds.height)
      source.frame = CGRect(x: rtl ? 0 : gutter, y: 0, width: max(0, bounds.width - gutter), height: bounds.height)
      editor?.frame = editorFrame
    }
    private var editorFrame: CGRect {
      let height = ceil(source.font.lineHeight)
      return CGRect(x: source.frame.minX, y: floor((bounds.height - height) / 2), width: source.frame.width, height: height)
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      if event?.type == .touches, editor == nil, source.frame.contains(point) { _ = beginSelection() }
      return super.hitTest(point, with: event)
    }
    fileprivate func beginSelection() -> UITextView {
      if let editor { return editor }
      focus?(self)
      let editor = MobileCodeSelection.editor(in: editorFrame, source: source.attributedText ?? NSAttributedString())
      (editor.delegate, editor.linkTextAttributes, editor.accessibilityIdentifier, source.isHidden) = (self, [:], source.accessibilityIdentifier, true)
      contentView.installChild(&self.editor, editor)
      return editor
    }
    func endSelection() {
      contentView.installChild(&editor, nil)
      source.isHidden = false
    }
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      guard let id = comment(for: url, range: textItem.range, in: textView) else { return nil }
      return UIAction { [weak self, weak textView] _ in
        if let self, let textView, comment(for: url, range: textItem.range, in: textView) == id { showComment?(id) }
      }
    }
    private func comment(for url: URL, range: NSRange, in sender: UITextView) -> String? {
      guard editor === sender, let source = sender.attributedText, range.location >= 0, range.location < source.length,
        range.length > 0, range.length <= source.length - range.location,
        unsafe source.attribute(.link, at: range.location, effectiveRange: nil) as? URL == url else { return nil }
      return SourceCommentMark.comment(for: url, in: commentMarks)
    }
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
      UIMenu(children: suggestedActions + (reviewActions?() ?? []))
    }
    private final class SourceLabel: UILabel {
      weak var owner: MobileSourceCell?
      override func accessibilityActivate() -> Bool { owner.map { MobileCodeSelection.activate($0.beginSelection()) } ?? false }
    }
  }
  final class MobileSourceLayout: UICollectionViewLayout {
    var rowHeight: CGFloat = 17, documentWidth: CGFloat = 0, inset: CGFloat = 6, rowEdges: [CGFloat] = []
    override var collectionViewContentSize: CGSize {
      guard let collectionView else { return .zero }
      return CGSize(width: max(collectionView.bounds.width, documentWidth),
        height: 2 * inset + (rowEdges.last ?? CGFloat(collectionView.numberOfItems(inSection: 0)) * rowHeight))
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes] {
      guard let collectionView, !rect.isNull else { return [] }
      let count = collectionView.numberOfItems(inSection: 0)
      let (first, last): (Int, Int) = if !rowEdges.isEmpty {
        (min(count, row(at: rect.minY - inset)), min(count, row(at: rect.maxY - inset) + 1))
      } else {
        (Int(min(CGFloat(count), max(0, floor((rect.minY - inset) / rowHeight)))), Int(min(CGFloat(count), max(0, ceil((rect.maxY - inset) / rowHeight)))))
      }
      return (first..<max(first, last)).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      guard rowEdges.isEmpty || rowEdges.indices.contains(path.item + 1) else { return nil }
      let item = UICollectionViewLayoutAttributes(forCellWith: path), top = rowEdges.isEmpty ? CGFloat(path.item) * rowHeight : rowEdges[path.item]
      item.frame = CGRect(x: 0, y: inset + top, width: collectionViewContentSize.width, height: rowEdges.isEmpty ? rowHeight : rowEdges[path.item + 1] - top)
      return item
    }
    func row(at ordinate: CGFloat) -> Int { rowEdges.edgeIndex(for: ordinate) }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { collectionView?.bounds.size != newBounds.size }
  }
#endif
