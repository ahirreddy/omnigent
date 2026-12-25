import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

extension TranscriptTableRow {
  var systemNotice: Activity? {
    guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
      !row.isStreaming, let act = row.activity, act.kind == .systemNotice
    else { return nil }
    return act
  }
}
#if os(iOS)
  import UIKit


  final class TranscriptCollectionTextView: TranscriptNativeCellView, TranscriptCollectionRowView {
    let (style, bubbleView, linkWatcher): (TranscriptCollectionTextStyle, UIView, TranscriptLinkWatcher)
    private(set) var (kind, message, document, runView, prose, figures, frames) = (
      nil as TranscriptTableCellKind?, nil as TranscriptTableTextMessage?, nil as MessageTextDocument?, nil as MessageTextRunView?,
      nil as TranscriptCollectionLiveProse?, nil as TranscriptCollectionFigures?, nil as TranscriptCollectionTextFrames?
    )
    var (
      messageStatus, actionFooter, fileCards, promptButton, mentionChips, avatarView, workedLabel
    ) = (
      nil as TranscriptCollectionMessageStatus?, nil as TranscriptCollectionAnswerFooter?,
      nil as TranscriptFileCards?, nil as UIButton?, nil as TranscriptMentionChips?,
      nil as TranscriptAvatarView?, nil as NativeLabel?
    )
    var (sizeChanged, drawingLanded, cannotDraw, redrawPosition):
      (
        ((TranscriptCollectionTextView) -> Void)?, ((TranscriptCollectionTextView) -> Void)?,
        ((String) -> Void)?, ((String) -> Double?)?
      ) = (nil, nil, nil, nil)
    var awaitedWidth: CGFloat?
    private var (styleSerial, shownRow, typesetting) = (
      -1, nil as TranscriptTableRow?, nil as Task<Void, Never>?
    )
    init(style: TranscriptCollectionTextStyle) {
      (self.style, bubbleView, linkWatcher) = (style, UIView(), TranscriptLinkWatcher())
      super.init(frame: .zero)
      bubbleView.isHidden = true
      bubbleView.setInteractionEnabled(false)
      bubbleView.setSurface(cornerRadius: Theme.Radius.bubble)
      addSubview(bubbleView)
      addInteraction(UIContextMenuInteraction(delegate: self))
      configureSemanticGroup()
    }
    required init?(coder: NSCoder) { nil }
    func detach<View: UIView>(_ slot: inout View?) {
      if detachView(&slot) { accessibilityElements = nil }
    }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      figures?.prepareForMeasurement()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let isRestyle = next == shown && (styleSerial != style.serial || style.promptChanged(message))
      guard next != shown || isRestyle || runView?.isReleased == true else { return }
      if next == shown, !isRestyle, takeBitmapBack() { return }
      guard let msg = style.message(for: row, version: version) else {
        releaseContent()
        return
      }
      let (isNewRow, sameAnswer) = (
        next.id != shown?.id || next.version != shown?.version, shownRow?.id == row.id
      )
      if !sameAnswer { runView?.endSelecting() }
      shownRow = row
      let keepEditor =
        sameAnswer && prose != nil && msg.supportsProseEditor
        && (message?.row.isStreaming == true || (prose?.textView.selectedRange.length ?? 0) > 0)
      if msg.usesProseEditor || keepEditor {
        showProse(msg, next: next, sameAnswer: sameAnswer, isRestyle: isRestyle)
      } else {
        showDrawing(msg, row: row, next: next, isNewRow: isNewRow, isRestyle: isRestyle)
      }
    }
    func adopt(_ doc: MessageTextDocument, raster: MessageTextRaster) {
      if let runView, doc === document {
        if raster !== runView.raster { runView.show(raster) }
        return
      }
      runView?.endSelecting()
      detachView(&runView)
      document = doc
      let view = MessageTextRunView(run: doc.run, raster: raster)
      view.chrome = doc.chrome
      view.openURL = { [weak self] in self?.openLink($0) }
      view.copyFileCitation = { [weak self] in self?.style.environment.values?.copyFileCitation($0)
      }
      view.selectionActions = { [weak self] in self?.selectionMenu(for: $0, range: $1) ?? [] }
      view.accessibilityActions = { [weak self] in self?.messageAccessibilityActions() ?? [] }
      view.makeChrome = { [weak self, weak doc] blk in
        guard let self, let palette = style.palette, let chrome = doc?.chrome[blk] else {
          return nil
        }
        return switch chrome {
        case .code(let code, let lang):
          MessageTextCodeControls(
            code: code, language: lang, palette: palette,
            unwrap: { [style] in style.setCodeWrap(false) })
        case .table(let tbl):
          MessageTextTableControls(table: tbl, environment: style.environment, palette: palette)
        }
      }
      view.refreshChrome()
      addSubview(view)
      runView = view
    }
    func layOut(_ msg: TranscriptTableTextMessage, document doc: MessageTextDocument, raster: MessageTextRaster, width: CGFloat) {
      let drawn = style.runSize(raster.size, of: doc, role: msg.role, textWidth: raster.width)
      let fit = min(1, style.textWidth(of: msg, width: width) / max(1, raster.width))
      let size = cgSize(drawn.width * fit, drawn.height * fit)
      let figH = figures?.height ?? 0
      var frames = style.frames(
        of: msg, runSize: cgSize(size.width, size.height + figH), width: width)
      frames.run.size = size
      figures?.frame = cgRect(
        frames.run.minX, frames.run.maxY, style.metrics(width: width).columnWidth, figH)
      if let runView {
        let origin = frames.run.origin
        runView.transform = .identity
        runView.frame = CGRect(origin: origin, size: cgSize(raster.width, drawn.height))
        if fit < 1 {
          runView.transform = CGAffineTransform(scaleX: fit, y: fit)
          runView.center = cgPoint(
            origin.x + raster.width * fit / 2, origin.y + drawn.height * fit / 2)
        }
        runView.touchWidth = msg.role == .user ? drawn.width : nil
      }
      placeBubble(msg, frames: frames)
      placeMessageFooter(msg, frames: &frames)
      self.frames = frames
      updateAccessibilityOrder()
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }
    override func idealHeight(at width: CGFloat) -> CGFloat { frames?.height ?? 0 }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let prev = frames?.height ?? 0
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if self.shown != nil, abs(prev - (frames?.height ?? 0)) >= 0.5 { sizeChanged?(self) }
    }
    func releaseContent() {
      typesetting?.cancel()
      linkWatcher.stop()
      endFlash()
      runView?.endSelecting()
      detachView(&runView)
      detachView(&prose)
      detach(&figures)
      detach(&avatarView)
      clearMessageStrip()
      detach(&promptButton)
      clearActionFooter()
      detach(&messageStatus)
      (typesetting, document, awaitedWidth, message, shown, shownRow, frames) = (
        nil, nil, nil, nil, nil, nil, nil
      )
      (bubbleView.isHidden, workedLabel?.isHidden) = (true, true)
    }
    override func didLeaveScreen() {
      runView?.releaseBitmap()
      figures?.trailingRun?.releaseBitmap()
      prose?.endSelecting()
      super.didLeaveScreen()
    }
    private func takeBitmapBack() -> Bool {
      guard let runView, let document, figures?.restoreBitmap() != false else { return false }
      return runView.restoreBitmap(document: document.serial)
    }
    override func attachmentChanged() {
      linkWatcher.syncAttachment(
        window != nil, cited: message?.split.cited ?? [],
        links: style.environment.values?.workspaceFileLinks)
    }
  }
  extension TranscriptCollectionTextView {
    private func fallbackToHosted(_ target: TranscriptTableShown) {
      style.keepHosted(target.id, version: target.version)
      releaseContent()
      cannotDraw?(target.id)
    }
    private func finishDisplay(_ msg: TranscriptTableTextMessage, previous: CGFloat?, isRestyle: Bool) {
      a11y(id: "message-\(msg.row.id)", label: msg.speaker)
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
    private func showDrawing(
      _ msg: TranscriptTableTextMessage, row: TranscriptTableRow, next: TranscriptTableShown, isNewRow: Bool, isRestyle: Bool
    ) {
      message = msg
      let (width, textW) = (next.width, style.textWidth(of: msg, width: next.width))
      detachView(&prose)
      detach(&promptButton)
      let linked = linkWatcher.linkedPaths(
        for: msg.split.cited, links: style.environment.values?.workspaceFileLinks,
        onChange: { [weak self] recheck in
          if recheck { self?.restartLinkCheck() }
          self?.showAgain()
        })
      guard let doc = style.document(for: msg, linked: linked),
        style.canDraw(doc, width: textW),
        let ras = drawing(
          of: doc, width: textW, rowID: row.id, standsIn: !isNewRow && !isRestyle),
        ras.size.height * ras.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else {
        fallbackToHosted(next)
        return
      }
      let prev = frames?.height
      (shown, kind, styleSerial) = (next, .text(row.kind), style.serial)
      if isNewRow { restartLinkCheck() }
      typesetting?.cancel()
      typesetting = nil
      if let run = msg.runs.first, let ramp = style.style?.ramp {
        let soFar = TranscriptCollectionTextStyle.typesetMath(run.inlineMath, ramp: ramp)
        typesetting = TranscriptCollectionTextStyle.typesetTask(run.inlineMath.filter { soFar[$0] == nil }, ramp: ramp)
        { [weak self] in if self?.shown == next { self?.showAgain() } }
      }
      if msg.hasTrailingFigures {
        let view = mount(&figures) { TranscriptCollectionFigures(style: style) }
        view.sizeChanged = { [weak self] in
          guard let self, let msg = message, let shown, let doc = document,
            let ras = runView?.raster
          else { return }
          let prev = frames?.height
          layOut(msg, document: doc, raster: ras, width: shown.width)
          if prev != frames?.height { sizeChanged?(self) }
        }
        view.show(msg, version: next.version, width: textW)
      } else {
        figures?.sizeChanged = nil
        detach(&figures)
      }
      adopt(doc, raster: ras)
      layOut(msg, document: doc, raster: ras, width: width)
      runView?.accessibilityIdentifier = msg.role == .answer ? "message-text-\(msg.row.id)" : nil
      finishDisplay(msg, previous: prev, isRestyle: isRestyle)
    }
    private func restartLinkCheck() {
      linkWatcher.restart(
        attached: window != nil, cited: message?.split.cited ?? [],
        links: style.environment.values?.workspaceFileLinks)
    }
    private func showProse(_ msg: TranscriptTableTextMessage, next: TranscriptTableShown, sameAnswer: Bool, isRestyle: Bool) {
      let doc = style.document(for: msg)
      guard doc != nil || msg.isPreparing else { return }
      let appends =
        sameAnswer && styleSerial == style.serial && msg.row.isStreaming
        && message.map { $0.row.isStreaming && msg.markdown.hasPrefix($0.markdown) } == true
      let prev = frames?.height
      (message, shown, styleSerial, kind) = (
        msg, next, style.serial, .text(msg.role == .user ? .userMessage : .answer)
      )
      linkWatcher.stop()
      runView?.endSelecting()
      detachView(&runView)
      (awaitedWidth, bubbleView.isHidden, workedLabel?.isHidden) = (nil, true, true)
      detach(&figures)
      if msg.role == .answer {
        detach(&avatarView)
        clearMentions()
        detach(&promptButton)
        clearActionFooter()
      }
      let editor = mount(&prose) { TranscriptCollectionLiveProse(owner: self) }
      document = doc
      editor.show(
        msg, document: doc, width: style.textWidth(of: msg, width: next.width),
        sameAnswer: sameAnswer, appends: appends)
      if msg.role == .user {
        frames = placeLongPrompt(msg, editor: editor, width: next.width)
      } else {
        let metrics = style.metrics(width: next.width)
        editor.frame.origin = cgPoint(metrics.columnX, 0)
        frames = TranscriptCollectionTextFrames(
          role: .answer, runSize: editor.bounds.size, metrics: metrics, workedHeight: nil)
      }
      if flashingRowID != nil { flashView?.frame = flashFrame }
      finishDisplay(msg, previous: prev, isRestyle: isRestyle)
    }
    func drawing(of doc: MessageTextDocument, width: CGFloat, rowID: String, standsIn: Bool) -> MessageTextRaster? {
      if let kept = style.keptRaster(for: doc, width: width) {
        awaitedWidth = nil
        return kept
      }
      if doc === document, let runView {
        let own =
          runView.isReleased
          ? MessageTextRasters.shared.raster(
            for: MessageTextRasterKey(
              document: doc.serial, width: runView.raster.width, scale: runView.raster.scale))
          : runView.raster
        if let own {
          if abs(own.width - width) < 0.5 {
            awaitedWidth = nil
            return own
          }
          if standsIn,
            style.redraw(
              doc, width: width, at: redrawPosition?(rowID) ?? 0,
              landed: { [weak self, serial = doc.serial] in self?.redrawLanded($0, serial: serial) }
            )
          {
            awaitedWidth = width
            return own
          }
        }
      }
      awaitedWidth = nil
      return style.raster(for: doc, width: width)
    }
    private func redrawLanded(_ ras: MessageTextRaster, serial: UInt64) {
      guard let awaitedWidth, abs(ras.width - awaitedWidth) < 0.5, let document,
        document.serial == serial, let message, let shown
      else { return }
      self.awaitedWidth = nil
      guard ras.size.height * ras.scale <= TranscriptCollectionTextStyle.tallestDrawing else {
        fallbackToHosted(shown)
        return
      }
      let prev = frames?.height ?? 0
      adopt(document, raster: ras)
      layOut(message, document: document, raster: ras, width: shown.width)
      if window == nil { runView?.releaseBitmap() }
      if abs(prev - (frames?.height ?? 0)) >= 0.5 { drawingLanded?(self) }
    }
    func placeBubble(_ msg: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames) {
      bubbleView.isHidden = frames.bubble == nil
      if let bubble = frames.bubble {
        let app = msg.promptBubbleAppearance(in: style.environment.values ?? TabCtx())
        (bubbleView.frame, bubbleView.backgroundColor) = (bubble, style.bubble)
        (bubbleView.layer.borderColor, bubbleView.layer.borderWidth) = (
          app.border?.cgColor, app.borderWidth
        )
      }
      placeMessageStrip(msg, frames: frames)
      guard let author = msg.avatar, let frame = frames.avatar else {
        detach(&avatarView)
        return
      }
      let view = mount(&avatarView) { TranscriptAvatarView(frame: frame) }
      view.frame = frame
      view.show(author: author)
      view.accessibilityCustomActions = messageAccessibilityActions()
    }
    func placeStatus(_ msg: TranscriptTableTextMessage, in parent: UIView, column: CGRect) -> CGFloat {
      guard let acc = msg.messageStatus else {
        detach(&messageStatus)
        return 0
      }
      let status = messageStatus ?? TranscriptCollectionMessageStatus()
      if status.superview !== parent {
        (messageStatus, accessibilityElements) = (status, nil)
        parent.addSubview(status)
      }
      status.show(acc, message: msg, style: style, column: column)
      status.accessibilityCustomActions = messageAccessibilityActions()
      return status.frame.maxY - column.maxY
    }
    func placeLongPrompt(
      _ msg: TranscriptTableTextMessage, editor: TranscriptCollectionLiveProse, width: CGFloat
    ) -> TranscriptCollectionTextFrames {
      let btn = mount(&promptButton) {
        let btn = TouchPrimaryActionButton(type: .system)
        (btn.titleLabel?.numberOfLines, btn.titleLabel?.lineBreakMode) = (0, .byWordWrapping)
        btn.setPrimaryAction { [weak self] in
          guard let self, let msg = message, let fold = msg.promptFold,
            style.environment.unobservedValues?.isEnabled != false
          else { return }
          style.disclosures.choice(msg.row.id).isExpanded = fold == .collapsed
          style.disclosures.changed()
          showAgain()
        }
        return btn
      }
      let (toggle, rtl) = (msg.promptToggle, style.layoutDirection == .rightToLeft)
      btn.isEnabled = style.environment.unobservedValues?.isEnabled ?? true
      btn.identify(toggle?.collapses == false ? "user-prompt-show-more" : nil)
      (btn.contentHorizontalAlignment, btn.titleLabel?.textAlignment, btn.titleLabel?.font) = (
        rtl ? .right : .left, rtl ? .right : .left, RoutingText.font(style)
      )
      btn.setTitle(toggle?.title, for: .normal)
      let textW = editor.bounds.width
      let hgt = max(
        Theme.Control.target,
        ceil(btn.titleLabel?.sizeThatFits(cgSize(textW, .greatestFiniteMagnitude)).height ?? 0))
      var frames = style.frames(
        of: msg, runSize: cgSize(textW, editor.bounds.height + Gap.small + hgt), width: width)
      frames.run.size = editor.bounds.size
      editor.frame = frames.run
      btn.frame = cgRect(frames.run.minX, frames.run.maxY + Gap.small, textW, hgt)
      placeBubble(msg, frames: frames)
      placeMessageFooter(msg, frames: &frames)
      updateAccessibilityOrder()
      return frames
    }
    func placeMessageFooter(_ msg: TranscriptTableTextMessage, frames: inout TranscriptCollectionTextFrames) {
      if msg.messageStatus != nil || messageStatus != nil {
        var col = frames.content
        if frames.bubble == nil { col.size.height = frames.strip?.maxY ?? frames.run.maxY }
        let extra = placeStatus(msg, in: self, column: col)
        frames.worked?.origin.y += extra
        frames.content.size.height += extra
        frames.height = ceil(frames.content.maxY + Gap.row)
      }
      if let worked = msg.decoration.workedFor, let frame = frames.worked {
        let lbl = mount(&workedLabel) {
          let lbl = NativeLabel("", secondary: true)
          lbl.a11y(id: "worked-for")
          return lbl
        }
        (lbl.font, lbl.text, lbl.frame, lbl.isHidden) = (
          style.captionFont, TurnElapsed.worked(worked), frame, false
        )
        lbl.accessibilityCustomActions = messageAccessibilityActions()
      } else {
        workedLabel?.isHidden = true
      }
      let awaiting = msg.row.awaitingAgentSince != nil
      let hasPromptState = msg.role == .user && msg.decoration.promptState != nil
      guard awaiting || hasPromptState || (msg.role == .answer && msg.decoration.showsActions)
      else {
        clearActionFooter()
        return
      }
      setPromptOpacity(awaiting ? 0.9 : 1)
      let footer = mount(&actionFooter) { TranscriptCollectionAnswerFooter(style: style) }
      footer.sizeChanged = { [weak self] in self?.showAgain() }
      let hgt = footer.show(msg.row, decoration: msg.decoration, width: frames.content.width)
      let gap = (awaiting || hasPromptState) ? Gap.extraSmall : Gap.small
      footer.frame = cgRect(
        frames.content.minX, frames.content.maxY + gap, frames.content.width, hgt)
      frames.content.size.height = footer.frame.maxY
      frames.height = ceil(frames.content.maxY + Gap.row)
    }
    func clearActionFooter() {
      actionFooter?.sizeChanged = nil
      actionFooter?.clearSubmission()
      detach(&actionFooter)
      setPromptOpacity(1)
    }
    private func setPromptOpacity(_ opacity: CGFloat) {
      for view: UIView? in [bubbleView, runView, prose, promptButton, fileCards, mentionChips] {
        view?.setOpacity(opacity)
      }
    }
  }
  extension TranscriptCollectionTextView: TranscriptFlashRow,
    UIContextMenuInteractionDelegate, TranscriptCollectionMessageActions
  {
    var flashFrame: CGRect { (frames?.content ?? .zero).insetBy(dx: -Gap.small, dy: -Gap.small) }
    var actionRow: Row? { message?.row }
    var selectionDocument: AttrStr? { document?.text }
    func endMessageSelection() {
      runView?.endSelecting()
      prose?.endSelecting()
    }
    func updateAccessibilityOrder() {
      let (prompt, strip) = (message?.role == .user, fileCards as UIView? ?? mentionChips)
      guard
        strip != nil || actionFooter != nil || messageStatus != nil || promptButton != nil
          || figures != nil || avatarView != nil
      else { return }
      let elems: [UIView?] = [
        prompt ? strip : nil, runView, prose, promptButton, avatarView, figures,
        prompt ? nil : strip, messageStatus, workedLabel, actionFooter,
      ]
      accessibilityElements = elems.compactMap { $0 }.filter { !$0.isHidden }
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation loc: CGPoint
    ) -> UIContextMenuConfiguration? {
      func menuConfig(_ build: @escaping @MainActor () -> UIMenu?) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in build() }
      }
      if let fileCards, let menu = fileCards.menu(at: convert(loc, to: fileCards)) {
        return menuConfig { menu }
      }
      if let runView, let copy = style.environment.values?.copyFileCitation {
        let pos = runView.textPoint(convert(loc, to: runView))
        if let path = runView.raster.fileAreas.first(where: { $0.rect.contains(pos) })?.path {
          return menuConfig { UIMenu(children: [FileCitationMenu.action { copy(path) }]) }
        }
      }
      let onText =
        prose.map { $0.textView.frame.contains(convert(loc, to: $0)) }
        ?? (runView.flatMap { run in
          frames.map { CGRect(origin: run.frame.origin, size: $0.run.size).contains(loc) }
        } ?? false)
      guard message != nil, !onText else { return nil }
      return menuConfig { [weak self] in self.map { UIMenu(children: $0.messageMenu()) } }
    }
  }
  @MainActor protocol TranscriptCollectionMessageActions: TranscriptCollectionRowView
  where Self: UIView {
    var style: TranscriptCollectionTextStyle { get }
    var actionRow: Row? { get }
    var selectionDocument: NSAttributedString? { get }
    func endMessageSelection()
  }
  extension TranscriptCollectionMessageActions {
    func openLink(_ url: URL) { style.environment.openLink(url) }
    func linkPrimaryAction(for textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.openLink(url) }
    }
    func selectionEditMenu(
      for range: NSRange, in text: AttrStr?, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let text, range.length > 0 else { return nil }
      return UIMenu.insertingInline(
        selectionMenu(for: text.messageCopyText(in: range), range: range), into: suggestedActions)
    }
    private static func uiAction(
      _ title: String, _ symbol: String, _ perform: @escaping @MainActor () -> Void
    ) -> UIAction {
      UIAction(title: title, image: NativeImage.symbol(symbol)) { _ in perform() }
    }
    private static func menuAction(_ item: MessageActionItem) -> UIAction {
      let act = uiAction(item.menuTitle, item.systemImage, item.perform)
      if let reason = item.unavailableReason {
        (act.attributes, act.subtitle) = (.disabled, reason)
      }
      return act
    }
    func messageMenu() -> [UIMenuElement] {
      guard let row = actionRow, let ctx = style.environment.values else { return [] }
      let (actions, copy) = (ctx.conversationActions, ctx.copyWithConfirmation)
      func inline(_ items: [UIMenuElement]) -> UIMenu {
        UIMenu(options: .displayInline, children: items)
      }
      var sections: [UIMenuElement] = []
      let quotes = MessageActionItem.quoteItems(for: row, actions: actions).map(Self.menuAction)
      let across = quoteAction()
      if !quotes.isEmpty || across != nil {
        sections.append(inline(quotes + [across].compactMap { $0 }))
      }
      let (text, id) = (row.text, row.id)
      let share = Self.uiAction("Share", "square.and.arrow.up") { [weak self] in
        self?.presentFromFront(
          UIActivityViewController(activityItems: [text], applicationActivities: nil))
      }
      if text.isEmpty { share.attributes = .disabled }
      let main: [UIMenuElement] =
        MessageActionItem.items(for: row, actions: actions, copy: copy).map(Self.menuAction) + [share]
      let copyID = Self.uiAction("Copy Message ID", "number") {
        copy(id, confirmation: "Message ID copied")
      }
      return sections + [inline(main), inline([copyID])]
    }
    private func quoteAction(range: NSRange? = nil) -> UIAction? {
      guard let id = shown?.id, let select = style.environment.values?.selectAcrossMessages else {
        return nil
      }
      return Self.uiAction(TranscriptQuotePicker.actionTitle, "text.cursor") { [weak self] in
        guard let self, shown?.id == id else { return }
        let sel = range.flatMap { rng in
          selectionDocument.map { TranscriptQuoteAnchor(document: $0, range: rng) }
        }
        select(id, sel)
      }
    }
    func selectionMenu(for selected: String, range: NSRange) -> [UIMenuElement] {
      guard let ctx = style.environment.values else { return [] }
      let actions = ctx.conversationActions
      func selAction(_ title: String, _ symbol: String, _ perform: (@MainActor (String) -> Void)?)
        -> UIAction?
      {
        perform.map { run in
          Self.uiAction(title, symbol) { [weak self] in
            self?.endMessageSelection()
            run(selected)
          }
        }
      }
      var own: [UIMenuElement] = [
        selAction("Reply", "arrowshape.turn.up.left", actions.replyWithSelection),
        selAction("Ask in Side Chat", "bubble.left.and.bubble.right", actions.askInSideChat),
        quoteAction(range: range),
      ].compactMap { $0 }
      let menu = messageMenu()
      if !menu.isEmpty {
        own.append(
          UIMenu(title: "Message", image: NativeImage.symbol("text.bubble"), children: menu))
      }
      return own
    }
    func messageAccessibilityActions() -> [UIAccessibilityCustomAction] {
      guard let row = actionRow, let ctx = style.environment.values else { return [] }
      let actions = ctx.conversationActions
      func custom(_ title: String, _ run: @escaping @MainActor () -> Void)
        -> UIAccessibilityCustomAction
      {
        UIAccessibilityCustomAction(name: title) { _ in
          run()
          return true
        }
      }
      let items =
        MessageActionItem.items(for: row, actions: actions, copy: ctx.copyWithConfirmation).filter {
          $0.unavailableReason == nil
        } + MessageActionItem.quoteItems(for: row, actions: actions)
      var result = items.map { custom($0.title, $0.perform) }
      if let select = ctx.selectAcrossMessages, let id = shown?.id {
        result.append(custom(TranscriptQuotePicker.actionTitle) { select(id, nil) })
      }
      return result
    }
  }
  final class TranscriptCollectionMessageStatus: UIView {
    private let (image, label) = (NativeIcon(), NativeLabel("", secondary: true))
    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .staticText, isElement: true)
      addSubviews([image, label])
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ acc: TranscriptTableAccessory, message msg: TranscriptTableTextMessage, style: TranscriptCollectionTextStyle, column: CGRect
    ) {
      guard let info = TranscriptStatusPresentation(acc, rowID: msg.row.id, locale: style.locale)
      else { return }
      label.value = info.title
      a11y(id: info.identifier, label: info.title)
      let ctx = style.environment.values ?? TabCtx()
      let base = info.isInterrupted ? RoutingText.font(style) : style.captionFont
      let font: UIFont =
        ctx.legibilityWeight == .bold
        ? .systemFont(ofSize: base.pointSize, weight: .semibold)
        : (info.isEmphasized ? .systemFont(ofSize: base.pointSize, weight: .medium) : base)
      let tint = info.tint?.resolve(in: ctx) ?? .secondaryLabel
      (label.font, label.textColor, image.tintColor) = (font, tint, tint)
      image.image = UIImage(
        systemName: info.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
      layout(
        in: column, prompt: msg.role == .user, interrupted: info.isInterrupted,
        rtl: style.layoutDirection == .rightToLeft)
    }
    private func layout(in column: CGRect, prompt: Bool, interrupted: Bool, rtl: Bool) {
      let glyph = image.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(
        originX: 0, width: column.width, glyphWidth: glyph.width, rightToLeft: rtl)
      let reserved =
        interrupted
        ? column.width - indent.captionWidth : min(column.width, ceil(glyph.width) + Gap.small)
      let avail = column.width - reserved
      let measured = label.sizeThatFits(cgSize(max(1, avail), .greatestFiniteMagnitude))
      let (textW, hgt) = (
        min(avail, ceil(measured.width)), ceil(max(glyph.height, measured.height))
      )
      let wid = reserved + textW
      frame = cgRect(
        (prompt ? rtl : !rtl) ? column.minX : column.maxX - wid,
        column.maxY + (prompt ? Gap.extraSmall : Gap.small), wid, hgt)
      image.frame = CGRect.rtl(
        leading: 0, top: 0, width: interrupted ? indent.glyphWidth : min(glyph.width, wid),
        height: hgt, in: wid, rtl: rtl)
      label.align(rtl ? .right : .left)
      label.frame = CGRect.rtl(
        leading: reserved, top: 0, width: textW, height: hgt, in: wid, rtl: rtl)
    }
  }
  final class TranscriptCollectionAnswerFooter: UIView {
    private let (style, caption, timestamp, changes):
      (TranscriptCollectionTextStyle, NativeLabel, NativeLabel, NativeObservation)
    private var (buttons, row, decoration, columnWidth, submitButton) = (
      [:] as [MessageActionItem.Kind: AnswerActionButton], nil as Row?, MessageDecoration(), CGFloat(0),
      nil as TouchPrimaryActionButton?
    )
    var sizeChanged: (() -> Void)?
    init(style: TranscriptCollectionTextStyle) {
      (self.style, caption, timestamp, changes) = (
        style, NativeLabel("", secondary: true), NativeLabel("", secondary: true),
        NativeObservation()
      )
      super.init(frame: .zero)
      for lbl in [caption, timestamp] {
        lbl.numberOfLines = 0
        addSubview(lbl)
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: Row, decoration: MessageDecoration, width: CGFloat) -> CGFloat {
      (self.row, self.decoration, columnWidth) = (row, decoration, max(0, width))
      return refresh()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      changes.cancel()
      if window != nil, row != nil, refresh() != bounds.height { sizeChanged?() }
    }
    fileprivate func clearSubmission() { detachView(&submitButton) }
    private func refresh() -> CGFloat {
      guard let row else { return 0 }
      let read: @MainActor () -> (values: TabCtx?, submission: PendingSubmission?) = { [style] in
        let ctx = style.environment.values
        return (
          ctx,
          row.awaitingAgentSince == nil ? nil : ctx?.conversationActions.pendingSubmission?(row.id)
        )
      }
      guard window != nil else { return render(row, read()) }
      var initH: CGFloat?
      changes.start(read) { [weak self] state in
        guard let self else { return }
        let hgt = render(row, state)
        if initH == nil { initH = hgt } else if hgt != bounds.height { sizeChanged?() }
      }
      return initH ?? 0
    }
    private func render(_ row: Row, _ state: (values: TabCtx?, submission: PendingSubmission?)) -> CGFloat {
      configureSubmission(state.submission, id: row.id, enabled: state.values?.isEnabled == true)
      guard let ctx = state.values else { return 0 }
      let showsActions = decoration.showsActions || row.awaitingAgentSince != nil
      let items =
        showsActions
        ? MessageActionItem.items(
          for: row, actions: ctx.conversationActions, copy: ctx.copyWithConfirmation) : []
      for kind in buttons.keys where !items.contains(where: { $0.kind == kind }) {
        buttons.removeValue(forKey: kind)?.removeFromSuperview()
      }
      var controls: [UIView] = items.map { item in
        let btn = buttons[item.kind] ?? AnswerActionButton(type: .system)
        if btn.superview == nil {
          buttons[item.kind] = btn
          addSubview(btn)
        }
        btn.show(item, font: style.captionFont, enabled: ctx.isEnabled)
        return btn
      }
      let stamp = (decoration.timestamp ?? row.awaitingAgentSince).map {
        MessageTimestamp.format($0, now: Date())
      }
      (timestamp.font, timestamp.text) = (style.captionFont, showsActions ? stamp : nil)
      timestamp.isHidden = timestamp.text == nil
      if !timestamp.isHidden { controls.append(timestamp) }
      let rtl = ctx.layoutDirection == .rightToLeft
      configureCaption(
        for: row, stamp: stamp, rtl: rtl, reason: state.submission?.unavailableReason)
      setAccessibleElements(
        ([caption.isHidden ? nil : caption, submitButton] as [NativeView?]).compactMap { $0 }
          + controls)
      let pending =
        row.awaitingAgentSince != nil || (row.role == .user && decoration.promptState != nil)
      return place(controls, rtl: rtl, pending: pending)
    }
    private func configureSubmission(_ offer: PendingSubmission?, id: String, enabled: Bool) {
      guard let offer else {
        clearSubmission()
        return
      }
      let btn = mount(&submitButton) {
        let btn = TouchPrimaryActionButton(type: .system)
        (btn.titleLabel?.numberOfLines, btn.titleLabel?.lineBreakMode) = (0, .byWordWrapping)
        (btn.titleLabel?.textAlignment, btn.isPointerInteractionEnabled) = (.center, true)
        btn.setPrimaryAction { [weak self, weak btn] in if let btn { self?.submit(btn) } }
        return btn
      }
      let ident = "message-submit-now-\(id)"
      if btn.accessibilityIdentifier != ident { btn.cancelTracking(with: nil) }
      let title = offer.title(locale: style.locale)
      btn.a11y(id: ident, label: title, help: offer.unavailableReason)
      btn.titleLabel?.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      btn.setTitle(title, for: .normal)
      btn.isEnabled = enabled && offer.isEnabled
    }
    private func submit(_ sender: UIButton) {
      guard sender === submitButton, sender.isEnabled, let row, row.awaitingAgentSince != nil,
        let ctx = style.environment.unobservedValues, ctx.isEnabled,
        let offer = ctx.conversationActions.pendingSubmission?(row.id), offer.isEnabled
      else { return }
      offer.submit()
    }
    private func configureCaption(for row: Row, stamp: String?, rtl: Bool, reason: String?) {
      caption.font = style.captionFont
      if row.awaitingAgentSince != nil || (row.role == .user && decoration.promptState != nil) {
        let ctx = style.environment.values ?? TabCtx()
        let state = decoration.promptState ?? (row.isQueuedPending ? .queued : .submitted)
        caption.attributedText = MessageActionRow.awaitingAttributed(
          state: state, reason: row.awaitingAgentSince != nil ? reason : nil,
          font: style.captionFont, locale: style.locale, in: ctx)
        caption.align(rtl ? .left : .right)
        caption.a11y(
          id: row.awaitingAgentSince != nil ? "awaiting-agent-\(row.id)" : "prompt-state-\(row.id)")
        caption.setToolTip(nil)
      } else {
        (caption.text, caption.textColor, caption.textAlignment) = (
          decoration.workedFor.map(TurnElapsed.worked), .secondaryLabel, .natural
        )
        caption.a11y(id: "worked-for")
        caption.setToolTip(stamp.map { "Finished \($0)" })
      }
      caption.isHidden = caption.text == nil && caption.attributedText == nil
    }
    private func placeSubmission(_ btn: UIButton, captionSize: CGSize, rtl: Bool) -> CGFloat {
      let title =
        btn.titleLabel?.sizeThatFits(cgSize(columnWidth, .greatestFiniteMagnitude)) ?? .zero
      let (wid, hgt) = (
        min(columnWidth, max(Theme.Control.target, ceil(title.width))),
        max(Theme.Control.target, ceil(title.height))
      )
      let (wraps, lineH) = (
        captionSize.width + Gap.small + wid > columnWidth, max(captionSize.height, hgt)
      )
      let inset = wraps ? 0 : wid + Gap.small
      caption.frame = cgRect(
        rtl ? inset : columnWidth - inset - captionSize.width,
        wraps ? 0 : (lineH - captionSize.height) / 2, captionSize.width, captionSize.height)
      btn.frame = cgRect(
        rtl ? 0 : columnWidth - wid, wraps ? captionSize.height + Gap.tiny : (lineH - hgt) / 2, wid,
        hgt)
      return wraps ? btn.frame.maxY : lineH
    }
    private func controlSize(_ view: UIView) -> CGSize {
      let target = max(Theme.Control.target, style.captionHeight)
      let size =
        view is UIButton
        ? cgSize(target, target)
        : view.sizeThatFits(cgSize(columnWidth, .greatestFiniteMagnitude))
      return cgSize(min(columnWidth, ceil(size.width)), ceil(size.height))
    }
    private func place(_ controls: [UIView], rtl: Bool, pending: Bool) -> CGFloat {
      let gap = Gap.medium
      func pos(_ view: UIView, _ size: CGSize, lead: CGFloat, top: CGFloat) {
        view.frame = CGRect.rtl(
          leading: lead, top: top, width: size.width, height: size.height, in: columnWidth, rtl: rtl
        )
      }
      let capSize = caption.isHidden ? .zero : controlSize(caption)
      guard !controls.isEmpty else {
        pos(caption, capSize, lead: pending ? columnWidth - capSize.width : 0, top: 0)
        return capSize.height
      }
      let sizes = controls.map(controlSize)
      let totalW = sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(controls.count - 1) * gap
      let share = !pending && !caption.isHidden && capSize.width + gap + totalW <= columnWidth
      let lineH = max(share ? capSize.height : 0, sizes.map(\.height).max() ?? 0)
      var top: CGFloat = 0
      if let submitButton {
        top = placeSubmission(submitButton, captionSize: capSize, rtl: rtl) + Gap.tiny
      } else if !caption.isHidden {
        pos(
          caption, capSize, lead: pending ? columnWidth - capSize.width : 0,
          top: share ? (lineH - capSize.height) / 2 : 0)
        if !share { top = capSize.height + Gap.tiny }
      }
      var start = 0
      while start < controls.count {
        var (end, wid) = (start + 1, sizes[start].width)
        while end < controls.count && wid + gap + sizes[end].width <= columnWidth {
          wid += gap + sizes[end].width
          end += 1
        }
        var lead = pending || share ? columnWidth - wid : 0
        for idx in start..<end {
          let size = sizes[idx]
          pos(controls[idx], size, lead: lead, top: top + (lineH - size.height) / 2)
          lead += size.width + gap
        }
        if end < controls.count { top += lineH + Gap.tiny }
        start = end
      }
      return top + lineH
    }
  }
  private final class AnswerActionButton: UIButton {
    private var item: MessageActionItem?
    private let copyReset = TranscriptCopyReset()
    override init(frame: CGRect) {
      super.init(frame: frame)
      (tintColor, isPointerInteractionEnabled) = (.secondaryLabel, true)
      setPrimaryAction { [weak self] in self?.press() }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ next: MessageActionItem, font: UIFont, enabled: Bool) {
      let changed = item?.identifier != next.identifier
      if changed { copyReset.cancel() }
      item = next
      a11y(id: next.identifier, help: next.unavailableReason)
      isEnabled = enabled && next.unavailableReason == nil
      setToolTip(next.unavailableReason ?? next.title)
      setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(font: font), forImageIn: .normal)
      if changed { setCopied(false) }
    }
    private func press() {
      guard isEnabled, let item else { return }
      item.perform()
      guard item.kind == .copy else { return }
      setCopied(true)
      copyReset.schedule { [weak self] in self?.setCopied(false) }
    }
    private func setCopied(_ copied: Bool) {
      guard let item else { return }
      setImage(UIImage(systemName: copied ? "checkmark" : item.systemImage), for: .normal)
      a11y(label: copied ? sloc("Copied") : item.title)
    }
  }
#endif
