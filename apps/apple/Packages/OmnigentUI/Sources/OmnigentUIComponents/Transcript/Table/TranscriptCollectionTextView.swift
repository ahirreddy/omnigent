import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

extension TranscriptTableRow {
  var systemNotice: Activity? {
    guard case .segment(let entry) = content, case .item(.activity(let row)) = entry.segment,
      !row.isStreaming, let activity = row.activity, activity.kind == .systemNotice
    else { return nil }
    return activity
  }
}
#if os(iOS)
  import UIKit

  final class TranscriptCollectionTextView: TranscriptNativeCellView, TranscriptCollectionRowView {
    let style: TranscriptCollectionTextStyle
    private(set) var kind: TranscriptTableCellKind?
    private(set) var message: TranscriptTableTextMessage?
    private(set) var document: MessageTextDocument?
    private(set) var runView: MessageTextRunView?
    private(set) var prose: TranscriptCollectionLiveProse?
    private(set) var figures: TranscriptCollectionFigures?
    var messageStatus: TranscriptCollectionMessageStatus?
    var actionFooter: TranscriptCollectionAnswerFooter?
    var fileCards: TranscriptFileCards?
    var promptButton: UIButton?
    var mentionChips: TranscriptMentionChips?
    var avatarView: TranscriptAvatarView?
    let bubbleView = UIView()
    var workedLabel: NativeLabel?
    private(set) var frames: TranscriptCollectionTextFrames?
    var sizeChanged: ((TranscriptCollectionTextView) -> Void)?
    var drawingLanded: ((TranscriptCollectionTextView) -> Void)?
    var cannotDraw: ((String) -> Void)?
    var redrawPosition: ((String) -> Double?)?
    var awaitedWidth: CGFloat?
    private var styleSerial = -1
    private var shownRow: TranscriptTableRow?
    private var typesetting: Task<Void, Never>?
    let linkWatcher = TranscriptLinkWatcher()
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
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
      guard detachView(&slot) else { return }
      accessibilityElements = nil
    }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      figures?.prepareForMeasurement()
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      let isRestyle = next == shown && (styleSerial != style.serial || style.promptChanged(message))
      guard next != shown || isRestyle || runView?.isReleased == true else { return }
      if next == shown, !isRestyle, takeBitmapBack() { return }
      guard let message = style.message(for: row, version: version) else {
        releaseContent()
        return
      }
      let isNewRow = next.id != shown?.id || next.version != shown?.version
      let sameAnswer = shownRow?.id == row.id
      if !sameAnswer { runView?.endSelecting() }
      shownRow = row
      let keepEditor =
        sameAnswer && prose != nil && message.supportsProseEditor
        && (self.message?.row.isStreaming == true
          || (prose?.textView.selectedRange.length ?? 0) > 0)
      if message.usesProseEditor || keepEditor {
        showProse(message, next: next, sameAnswer: sameAnswer, isRestyle: isRestyle)
      } else {
        showDrawing(message, row: row, next: next, isNewRow: isNewRow, isRestyle: isRestyle)
      }
    }
    func adopt(_ document: MessageTextDocument, raster: MessageTextRaster) {
      if let runView, document === self.document {
        if raster !== runView.raster { runView.show(raster) }
        return
      }
      runView?.endSelecting()
      detachView(&runView)
      self.document = document
      let view = MessageTextRunView(run: document.run, raster: raster)
      view.chrome = document.chrome
      view.openURL = { [weak self] in self?.openLink($0) }
      view.copyFileCitation = { [weak self] in self?.style.environment.values?.copyFileCitation($0)
      }
      view.selectionActions = { [weak self] in self?.selectionMenu(for: $0, range: $1) ?? [] }
      view.accessibilityActions = { [weak self] in self?.messageAccessibilityActions() ?? [] }
      view.makeChrome = { [weak self, weak document] block in
        guard let self, let chrome = document?.chrome[block] else { return nil }
        return makeChrome(chrome)
      }
      view.refreshChrome()
      addSubview(view)
      runView = view
    }
    private func makeChrome(_ chrome: MessageTextChrome) -> UIView? {
      guard let palette = style.palette else { return nil }
      return switch chrome {
      case .code(let code, let language):
        MessageTextCodeControls(
          code: code, language: language, palette: palette, unwrap: style.unwrapCode)
      case .table(let table):
        MessageTextTableControls(table: table, environment: style.environment, palette: palette)
      }
    }
    func layOut(
      _ message: TranscriptTableTextMessage, document: MessageTextDocument,
      raster: MessageTextRaster, width: CGFloat
    ) {
      let drawn = style.runSize(
        raster.size, of: document, role: message.role, textWidth: raster.width)
      let fit = min(1, style.textWidth(of: message, width: width) / max(1, raster.width))
      let size = CGSize(width: drawn.width * fit, height: drawn.height * fit)
      let figuresHeight = figures?.height ?? 0
      var frames = style.frames(
        of: message, runSize: CGSize(width: size.width, height: size.height + figuresHeight),
        width: width)
      frames.run.size = size
      figures?.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY, width: style.metrics(width: width).columnWidth,
        height: figuresHeight)
      if let runView {
        let origin = frames.run.origin
        runView.transform = .identity
        runView.frame = CGRect(
          origin: origin, size: CGSize(width: raster.width, height: drawn.height))
        if fit < 1 {
          runView.transform = CGAffineTransform(scaleX: fit, y: fit)
          runView.center = CGPoint(
            x: origin.x + raster.width * fit / 2, y: origin.y + drawn.height * fit / 2)
        }
        runView.touchWidth = message.role == .user ? drawn.width : nil
      }
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      self.frames = frames
      updateAccessibilityOrder()
      if flashingRowID != nil { flashView?.frame = flashFrame }
    }
    override func idealHeight(at width: CGFloat) -> CGFloat { frames?.height ?? 0 }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = frames?.height ?? 0
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if self.shown != nil, abs(previous - (frames?.height ?? 0)) >= 0.5 { sizeChanged?(self) }
    }
    func releaseContent() {
      typesetting?.cancel()
      linkWatcher.stop()
      endFlash()
      runView?.endSelecting()
      detachView(&runView)
      detachView(&prose)
      detach(&figures)
      clearAvatar()
      clearMessageStrip()
      clearPromptButton()
      clearActionFooter()
      clearStatus()
      (typesetting, document, awaitedWidth, message, shown, shownRow, frames) = (
        nil, nil, nil, nil, nil, nil, nil
      )
      bubbleView.isHidden = true
      workedLabel?.isHidden = true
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
      if window == nil {
        linkWatcher.stop()
      } else {
        linkWatcher.start(
          attached: true, cited: message?.split.cited ?? [],
          links: style.environment.values?.workspaceFileLinks)
      }
    }
  }
  extension TranscriptCollectionTextView {
    private func showDrawing(
      _ message: TranscriptTableTextMessage, row: TranscriptTableRow, next: TranscriptTableShown,
      isNewRow: Bool, isRestyle: Bool
    ) {
      self.message = message
      let (width, textWidth) = (next.width, style.textWidth(of: message, width: next.width))
      detachView(&prose)
      clearPromptButton()
      let linked = linkWatcher.linkedPaths(
        for: message.split.cited, links: style.environment.values?.workspaceFileLinks
      ) { [weak self] recheck in
        if recheck { self?.restartLinkCheck() }
        self?.showAgain()
      }
      guard let document = style.document(for: message, linked: linked),
        style.canDraw(document, width: textWidth),
        let raster = drawing(
          of: document, width: textWidth, rowID: row.id, standsIn: !isNewRow && !isRestyle),
        raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else {
        style.keepHosted(row.id, version: next.version)
        releaseContent()
        cannotDraw?(row.id)
        return
      }
      let previous = frames?.height
      (shown, kind, styleSerial) = (next, .text(row.kind), style.serial)
      if isNewRow { restartLinkCheck() }
      typesetting?.cancel()
      typesetting = nil
      if let run = message.runs.first, let ramp = style.style?.ramp {
        let soFar = TranscriptCollectionTextStyle.typesetMath(run.inlineMath, ramp: ramp)
        typesetting = TranscriptNativeTextStyle.typesetTask(
          run.inlineMath.filter { soFar[$0] == nil }, ramp: ramp
        ) { [weak self] in if self?.shown == next { self?.showAgain() } }
      }
      showFigures(message, shown: next, width: textWidth)
      adopt(document, raster: raster)
      layOut(message, document: document, raster: raster, width: width)
      configureAccessibility(id: "message-\(message.row.id)", label: message.speaker)
      runView?.accessibilityIdentifier =
        message.role == .answer ? "message-text-\(message.row.id)" : nil
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
    private func restartLinkCheck() {
      linkWatcher.restart(
        attached: window != nil, cited: message?.split.cited ?? [],
        links: style.environment.values?.workspaceFileLinks)
    }
    private func showFigures(
      _ message: TranscriptTableTextMessage, shown: TranscriptTableShown, width: CGFloat
    ) {
      guard message.hasTrailingFigures else {
        detach(&figures)
        return
      }
      let view = mount(&figures) {
        let view = TranscriptCollectionFigures(style: style)
        view.sizeChanged = { [weak self] in self?.figuresResized() }
        return view
      }
      view.show(message, version: shown.version, width: width)
    }
    private func figuresResized() {
      guard let message, let shown, let document, let raster = runView?.raster else { return }
      let previous = frames?.height
      layOut(message, document: document, raster: raster, width: shown.width)
      if previous != frames?.height { sizeChanged?(self) }
    }
    private func showProse(
      _ message: TranscriptTableTextMessage, next: TranscriptTableShown, sameAnswer: Bool,
      isRestyle: Bool
    ) {
      let document = style.document(for: message)
      guard document != nil || message.isPreparing else { return }
      let appends =
        sameAnswer && styleSerial == style.serial && message.row.isStreaming
        && self.message.map { $0.row.isStreaming && message.markdown.hasPrefix($0.markdown) }
          == true
      let previous = frames?.height
      (self.message, shown, styleSerial, kind) = (
        message, next, style.serial, .text(message.role == .user ? .userMessage : .answer)
      )
      linkWatcher.stop()
      runView?.endSelecting()
      detachView(&runView)
      (awaitedWidth, bubbleView.isHidden) = (nil, true)
      workedLabel?.isHidden = true
      detach(&figures)
      if message.role == .answer {
        clearAvatar()
        clearMentions()
        clearPromptButton()
        clearActionFooter()
      }
      let editor = mount(&prose) { TranscriptCollectionLiveProse(owner: self) }
      self.document = document
      editor.show(
        message, document: document, width: style.textWidth(of: message, width: next.width),
        sameAnswer: sameAnswer, appends: appends)
      if message.role == .user {
        frames = placeLongPrompt(message, editor: editor, width: next.width)
      } else {
        let metrics = style.metrics(width: next.width)
        editor.frame.origin = CGPoint(x: metrics.columnX, y: 0)
        frames = TranscriptCollectionTextFrames(
          role: .answer, runSize: editor.bounds.size, metrics: metrics, workedHeight: nil)
      }
      configureAccessibility(id: "message-\(message.row.id)", label: message.speaker)
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, let previous, abs(previous - (frames?.height ?? 0)) >= 0.5 {
        sizeChanged?(self)
      }
    }
    func drawing(of document: MessageTextDocument, width: CGFloat, rowID: String, standsIn: Bool)
      -> MessageTextRaster?
    {
      if let kept = style.keptRaster(for: document, width: width) {
        awaitedWidth = nil
        return kept
      }
      if document === self.document, let own = standInDrawing() {
        if abs(own.width - width) < 0.5 {
          awaitedWidth = nil
          return own
        }
        if standsIn,
          style.redraw(
            document, width: width, at: redrawPosition?(rowID) ?? 0,
            landed: { [weak self, serial = document.serial] in
              self?.redrawLanded($0, serial: serial)
            })
        {
          awaitedWidth = width
          return own
        }
      }
      awaitedWidth = nil
      return style.raster(for: document, width: width)
    }
    private func standInDrawing() -> MessageTextRaster? {
      guard let runView, let document else { return nil }
      guard runView.isReleased else { return runView.raster }
      return MessageTextRasters.shared.raster(
        for: MessageTextRasterKey(
          document: document.serial, width: runView.raster.width, scale: runView.raster.scale))
    }
    private func redrawLanded(_ raster: MessageTextRaster, serial: UInt64) {
      guard let awaitedWidth, abs(raster.width - awaitedWidth) < 0.5, let document,
        document.serial == serial, let message, let shown
      else { return }
      self.awaitedWidth = nil
      guard raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing else {
        style.keepHosted(shown.id, version: shown.version)
        releaseContent()
        cannotDraw?(shown.id)
        return
      }
      let previous = frames?.height ?? 0
      adopt(document, raster: raster)
      layOut(message, document: document, raster: raster, width: shown.width)
      if window == nil { runView?.releaseBitmap() }
      if abs(previous - (frames?.height ?? 0)) >= 0.5 { drawingLanded?(self) }
    }
    func placeBubble(_ message: TranscriptTableTextMessage, frames: TranscriptCollectionTextFrames)
    {
      bubbleView.isHidden = frames.bubble == nil
      if let bubble = frames.bubble {
        let values = style.environment.values ?? NativeViewContext()
        let tint = message.decoration.promptState?.color.resolve(in: values)
        let dark = values.colorScheme == .dark
        (bubbleView.frame, bubbleView.backgroundColor) = (bubble, style.bubble)
        bubbleView.layer.borderColor = tint?.withAlphaComponent(dark ? 0.6 : 0.5).cgColor
        bubbleView.layer.borderWidth = tint == nil ? 0 : 1.25
      }
      placeMessageStrip(message, frames: frames)
      guard let author = message.avatar, let frame = frames.avatar else {
        clearAvatar()
        return
      }
      let view = mount(&avatarView) { TranscriptAvatarView(frame: frame) }
      view.frame = frame
      view.show(author: author)
      view.accessibilityCustomActions = messageAccessibilityActions()
    }
    func clearAvatar() { detach(&avatarView) }
    func placeStatus(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect)
      -> CGFloat
    {
      guard let accessory = message.messageStatus else {
        clearStatus()
        return 0
      }
      let status = messageStatus ?? TranscriptCollectionMessageStatus()
      if status.superview !== parent {
        (messageStatus, accessibilityElements) = (status, nil)
        parent.addSubview(status)
      }
      status.show(accessory, message: message, style: style, column: column)
      status.accessibilityCustomActions = messageAccessibilityActions()
      return status.frame.maxY - column.maxY
    }
    func clearStatus() { detach(&messageStatus) }
    func placeLongPrompt(
      _ message: TranscriptTableTextMessage, editor: TranscriptCollectionLiveProse, width: CGFloat
    ) -> TranscriptCollectionTextFrames {
      let button = mount(&promptButton) {
        let button = TouchPrimaryActionButton(type: .system)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.setPrimaryAction { [weak self] in
          guard let self, let message, let fold = message.promptFold,
            style.environment.unobservedValues?.isEnabled != false
          else { return }
          style.disclosures.choice(message.row.id).isExpanded = fold == .collapsed
          style.disclosures.changed()
          showAgain()
        }
        return button
      }
      let (toggle, rtl) = (message.promptToggle, style.layoutDirection == .rightToLeft)
      button.isEnabled = style.environment.unobservedValues?.isEnabled ?? true
      button.identify(toggle?.collapses == false ? "user-prompt-show-more" : nil)
      button.contentHorizontalAlignment = rtl ? .right : .left
      button.titleLabel?.textAlignment = rtl ? .right : .left
      button.titleLabel?.font = RoutingText.font(style)
      button.setTitle(toggle?.title, for: .normal)
      let textWidth = editor.bounds.width
      let height = max(
        Theme.Control.target,
        ceil(
          button.titleLabel?.sizeThatFits(
            CGSize(width: textWidth, height: .greatestFiniteMagnitude)
          ).height ?? 0))
      var frames = style.frames(
        of: message,
        runSize: CGSize(
          width: textWidth, height: editor.bounds.height + Theme.Spacing.small + height),
        width: width)
      frames.run.size = editor.bounds.size
      editor.frame = frames.run
      button.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY + Theme.Spacing.small, width: textWidth,
        height: height)
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      updateAccessibilityOrder()
      return frames
    }
    func clearPromptButton() { detach(&promptButton) }
    func placeMessageFooter(
      _ message: TranscriptTableTextMessage, frames: inout TranscriptCollectionTextFrames
    ) {
      if message.messageStatus != nil || messageStatus != nil {
        var column = frames.content
        if frames.bubble == nil { column.size.height = frames.strip?.maxY ?? frames.run.maxY }
        let extra = placeStatus(message, in: self, column: column)
        frames.worked?.origin.y += extra
        frames.content.size.height += extra
        frames.height = ceil(frames.content.maxY + Theme.Spacing.row)
      }
      if let workedFor = message.decoration.workedFor, let frame = frames.worked {
        let label = mount(&workedLabel) {
          let label = NativeLabel("", secondary: true)
          label.configureAccessibility(id: "worked-for")
          return label
        }
        (label.font, label.text, label.frame, label.isHidden) = (
          style.captionFont, TurnElapsed.worked(workedFor), frame, false
        )
        label.accessibilityCustomActions = messageAccessibilityActions()
      } else {
        workedLabel?.isHidden = true
      }
      let awaiting = message.row.awaitingAgentSince != nil
      let hasPromptState = message.role == .user && message.decoration.promptState != nil
      guard
        awaiting || hasPromptState || (message.role == .answer && message.decoration.showsActions)
      else {
        clearActionFooter()
        return
      }
      setPromptOpacity(awaiting ? 0.9 : 1)
      let footer = mount(&actionFooter) {
        let footer = TranscriptCollectionAnswerFooter(style: style)
        footer.sizeChanged = { [weak self] in self?.showAgain() }
        return footer
      }
      let height = footer.show(
        message.row, decoration: message.decoration, width: frames.content.width)
      let gap = (awaiting || hasPromptState) ? Theme.Spacing.extraSmall : Theme.Spacing.small
      footer.frame = CGRect(
        x: frames.content.minX, y: frames.content.maxY + gap, width: frames.content.width,
        height: height)
      frames.content.size.height = footer.frame.maxY
      frames.height = ceil(frames.content.maxY + Theme.Spacing.row)
    }
    func clearActionFooter() {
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
    var flashFrame: CGRect {
      (frames?.content ?? .zero).insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
    var actionRow: Row? { message?.row }
    var selectionDocument: NSAttributedString? { document?.text }
    func endMessageSelection() {
      runView?.endSelecting()
      prose?.endSelecting()
    }
    func updateAccessibilityOrder() {
      let prompt = message?.role == .user
      let strip = fileCards as UIView? ?? mentionChips
      guard
        strip != nil || actionFooter != nil || messageStatus != nil || promptButton != nil
          || figures != nil || avatarView != nil
      else { return }
      let elements: [UIView?] = [
        prompt ? strip : nil, runView, prose, promptButton, avatarView, figures,
        prompt ? nil : strip, messageStatus, workedLabel, actionFooter,
      ]
      accessibilityElements = elements.compactMap { $0 }.filter { !$0.isHidden }
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      if let fileCards, let menu = fileCards.menu(at: convert(location, to: fileCards)) {
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
      }
      if let runView, let copy = style.environment.values?.copyFileCitation {
        let point = runView.textPoint(convert(location, to: runView))
        if let path = runView.raster.fileAreas.first(where: { $0.rect.contains(point) })?.path {
          return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [FileCitationMenu.action { copy(path) }])
          }
        }
      }
      guard message != nil, !isOnText(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self.map { UIMenu(children: $0.messageMenu()) }
      }
    }
    func isOnText(_ point: CGPoint) -> Bool {
      if let prose { return prose.textView.frame.contains(convert(point, to: prose)) }
      guard let runView, let frames else { return false }
      return CGRect(origin: runView.frame.origin, size: frames.run.size).contains(point)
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
      for range: NSRange, in text: NSAttributedString?, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let text, range.length > 0 else { return nil }
      return UIMenu.insertingInline(
        selectionMenu(for: text.messageCopyText(in: range), range: range), into: suggestedActions)
    }
    func messageMenu() -> [UIMenuElement] {
      guard let row = actionRow, let values = style.environment.values else { return [] }
      let (actions, copy) = (values.conversationActions, values.copyWithConfirmation)
      var sections: [UIMenuElement] = []
      let quotes = MessageActionItem.quoteItems(for: row, actions: actions).map(Self.menuAction)
      let across = quoteAction()
      if !quotes.isEmpty || across != nil {
        sections.append(
          UIMenu(options: .displayInline, children: quotes + [across].compactMap { $0 }))
      }
      var main: [UIMenuElement] = MessageActionItem.items(for: row, actions: actions, copy: copy)
        .map(Self.menuAction)
      let text = row.text
      let share = UIAction(title: "Share", image: NativeImage.symbol("square.and.arrow.up")) {
        [weak self] _ in
        self?.presentFromFront(
          UIActivityViewController(activityItems: [text], applicationActivities: nil))
      }
      if text.isEmpty { share.attributes = .disabled }
      main.append(share)
      sections.append(UIMenu(options: .displayInline, children: main))
      let id = row.id
      sections.append(
        UIMenu(
          options: .displayInline,
          children: [
            UIAction(title: "Copy Message ID", image: NativeImage.symbol("number")) { _ in
              copy(id, confirmation: "Message ID copied")
            }
          ]))
      return sections
    }
    private static func menuAction(_ item: MessageActionItem) -> UIAction {
      let perform = item.perform
      let action = UIAction(title: item.menuTitle, image: NativeImage.symbol(item.systemImage)) {
        _ in perform()
      }
      if let reason = item.unavailableReason {
        (action.attributes, action.subtitle) = (.disabled, reason)
      }
      return action
    }
    private func quoteAction(range: NSRange? = nil) -> UIAction? {
      guard let id = shown?.id, let select = style.environment.values?.selectAcrossMessages else {
        return nil
      }
      return UIAction(
        title: TranscriptQuotePicker.actionTitle, image: NativeImage.symbol("text.cursor")
      ) { [weak self] _ in
        guard let self, self.shown?.id == id else { return }
        let selection = range.flatMap { range in
          selectionDocument.map { TranscriptQuoteAnchor(document: $0, range: range) }
        }
        select(id, selection)
      }
    }
    func selectionMenu(for selected: String, range: NSRange) -> [UIMenuElement] {
      guard let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      var own: [UIMenuElement] = []
      if let reply = actions.replyWithSelection {
        own.append(
          UIAction(title: "Reply", image: NativeImage.symbol("arrowshape.turn.up.left")) {
            [weak self] _ in
            self?.endMessageSelection()
            reply(selected)
          })
      }
      if let ask = actions.askInSideChat {
        own.append(
          UIAction(
            title: "Ask in Side Chat", image: NativeImage.symbol("bubble.left.and.bubble.right")
          ) { [weak self] _ in
            self?.endMessageSelection()
            ask(selected)
          })
      }
      if let across = quoteAction(range: range) { own.append(across) }
      let menu = messageMenu()
      if !menu.isEmpty {
        own.append(
          UIMenu(title: "Message", image: NativeImage.symbol("text.bubble"), children: menu))
      }
      return own
    }
    func messageAccessibilityActions() -> [UIAccessibilityCustomAction] {
      guard let row = actionRow, let values = style.environment.values else { return [] }
      let actions = values.conversationActions
      let items =
        MessageActionItem.items(for: row, actions: actions, copy: values.copyWithConfirmation)
        .filter { $0.unavailableReason == nil }
        + MessageActionItem.quoteItems(for: row, actions: actions)
      var result = items.map { item in
        let perform = item.perform
        return UIAccessibilityCustomAction(name: item.title) { _ in
          perform()
          return true
        }
      }
      if let select = values.selectAcrossMessages, let id = shown?.id {
        result.append(
          UIAccessibilityCustomAction(name: TranscriptQuotePicker.actionTitle) { _ in
            select(id, nil)
            return true
          })
      }
      return result
    }
  }
  final class TranscriptCollectionMessageStatus: UIView {
    private let image = NativeIcon()
    private let label = NativeLabel("", secondary: true)
    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .staticText, isElement: true)
      addSubviews([image, label])
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ accessory: TranscriptTableAccessory, message: TranscriptTableTextMessage,
      style: TranscriptCollectionTextStyle, column: CGRect
    ) {
      guard
        let info = TranscriptStatusPresentation(
          accessory, rowID: message.row.id, locale: style.locale)
      else { return }
      label.value = info.title
      configureAccessibility(id: info.identifier, label: info.title)
      let values = style.environment.values ?? NativeViewContext()
      let baseFont = info.isInterrupted ? RoutingText.font(style) : style.captionFont
      let resolvedFont: UIFont =
        values.legibilityWeight == .bold
        ? .systemFont(ofSize: baseFont.pointSize, weight: .semibold)
        : (info.isEmphasized ? .systemFont(ofSize: baseFont.pointSize, weight: .medium) : baseFont)
      let tint = info.tint?.resolve(in: values) ?? .secondaryLabel
      (label.font, label.textColor, image.tintColor) = (resolvedFont, tint, tint)
      image.image = UIImage(
        systemName: info.symbol, withConfiguration: UIImage.SymbolConfiguration(font: resolvedFont))
      layout(
        in: column, prompt: message.role == .user, interrupted: info.isInterrupted,
        rtl: style.layoutDirection == .rightToLeft)
    }
    private func layout(in column: CGRect, prompt: Bool, interrupted: Bool, rtl: Bool) {
      let glyph = image.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(
        originX: 0, width: column.width, glyphWidth: glyph.width, rightToLeft: rtl)
      let reserved =
        interrupted
        ? column.width - indent.captionWidth
        : min(column.width, ceil(glyph.width) + Theme.Spacing.small)
      let available = column.width - reserved
      let measured = label.sizeThatFits(
        CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      let (textWidth, height) = (
        min(available, ceil(measured.width)), ceil(max(glyph.height, measured.height))
      )
      let width = reserved + textWidth
      let gap = prompt ? Theme.Spacing.extraSmall : Theme.Spacing.small
      frame = CGRect(
        x: (prompt ? rtl : !rtl) ? column.minX : column.maxX - width, y: column.maxY + gap,
        width: width, height: height)
      image.frame = CGRect.rtl(
        leading: 0, top: 0, width: interrupted ? indent.glyphWidth : min(glyph.width, width),
        height: height, in: width, rtl: rtl)
      label.align(rtl ? .right : .left)
      label.frame = CGRect.rtl(
        leading: reserved, top: 0, width: textWidth, height: height, in: width, rtl: rtl)
    }
  }
  final class TranscriptCollectionAnswerFooter: UIView {
    private typealias Inputs = (values: NativeViewContext?, submission: PendingSubmission?)
    private let style: TranscriptCollectionTextStyle
    private let caption = NativeLabel("", secondary: true)
    private let timestamp = NativeLabel("", secondary: true)
    private var buttons: [MessageActionItem.Kind: AnswerActionButton] = [:]
    private var row: Row?
    private var decoration = MessageDecoration()
    private var columnWidth: CGFloat = 0
    private let changes = NativeObservation()
    private var submitButton: TouchPrimaryActionButton?
    var sizeChanged: (() -> Void)?
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for label in [caption, timestamp] {
        label.numberOfLines = 0
        addSubview(label)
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
      let read: @MainActor () -> Inputs = { [style] in
        let values = style.environment.values
        let submission =
          row.awaitingAgentSince == nil
          ? nil : values?.conversationActions.pendingSubmission?(row.id)
        return (values, submission)
      }
      guard window != nil else { return render(row, read()) }
      var initialHeight: CGFloat?
      changes.start(read) { [weak self] state in
        guard let self else { return }
        let height = render(row, state)
        if initialHeight == nil {
          initialHeight = height
        } else if height != bounds.height {
          sizeChanged?()
        }
      }
      return initialHeight ?? 0
    }
    private func render(_ row: Row, _ state: Inputs) -> CGFloat {
      configureSubmission(state.submission, id: row.id, enabled: state.values?.isEnabled == true)
      guard let values = state.values else { return 0 }
      let showsActions = decoration.showsActions || row.awaitingAgentSince != nil
      let items =
        showsActions
        ? MessageActionItem.items(
          for: row, actions: values.conversationActions, copy: values.copyWithConfirmation) : []
      for kind in buttons.keys where !items.contains(where: { $0.kind == kind }) {
        buttons.removeValue(forKey: kind)?.removeFromSuperview()
      }
      var controls: [UIView] = items.map { item in
        let button = buttons[item.kind] ?? AnswerActionButton(type: .system)
        if button.superview == nil {
          buttons[item.kind] = button
          addSubview(button)
        }
        button.show(item, font: style.captionFont, enabled: values.isEnabled)
        return button
      }
      let stamp = (decoration.timestamp ?? row.awaitingAgentSince).map {
        MessageTimestamp.format($0, now: Date())
      }
      (timestamp.font, timestamp.text) = (style.captionFont, showsActions ? stamp : nil)
      timestamp.isHidden = timestamp.text == nil
      if !timestamp.isHidden { controls.append(timestamp) }
      let rtl = values.layoutDirection == .rightToLeft
      configureCaption(
        for: row, stamp: stamp, rtl: rtl, reason: state.submission?.unavailableReason)
      setAccessibleElements(
        ([caption.isHidden ? nil : caption, submitButton] as [NativeView?]).compactMap { $0 }
          + controls)
      let isPromptStatus =
        row.awaitingAgentSince != nil || (row.role == .user && decoration.promptState != nil)
      return place(controls, rtl: rtl, pending: isPromptStatus)
    }
    private func configureSubmission(_ offer: PendingSubmission?, id: String, enabled: Bool) {
      guard let offer else {
        clearSubmission()
        return
      }
      let button = mount(&submitButton) {
        let button = TouchPrimaryActionButton(type: .system)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.titleLabel?.textAlignment = .center
        button.isPointerInteractionEnabled = true
        button.setPrimaryAction { [weak self, weak button] in if let button { self?.submit(button) }
        }
        return button
      }
      let identifier = "message-submit-now-\(id)"
      if button.accessibilityIdentifier != identifier { button.cancelTracking(with: nil) }
      let title = offer.title(locale: style.locale)
      button.configureAccessibility(id: identifier, label: title, help: offer.unavailableReason)
      button.titleLabel?.font = .systemFont(ofSize: style.captionFont.pointSize, weight: .semibold)
      button.setTitle(title, for: .normal)
      button.isEnabled = enabled && offer.isEnabled
    }
    private func submit(_ sender: UIButton) {
      guard sender === submitButton, sender.isEnabled, let row, row.awaitingAgentSince != nil,
        let values = style.environment.unobservedValues, values.isEnabled,
        let offer = values.conversationActions.pendingSubmission?(row.id), offer.isEnabled
      else { return }
      offer.submit()
    }
    private func configureCaption(for row: Row, stamp: String?, rtl: Bool, reason: String?) {
      caption.font = style.captionFont
      if row.awaitingAgentSince != nil || (row.role == .user && decoration.promptState != nil) {
        let values = style.environment.values ?? NativeViewContext()
        let state = decoration.promptState ?? (row.isQueuedPending ? .queued : .submitted)
        caption.attributedText = MessageActionRow.awaitingAttributed(
          state: state, reason: row.awaitingAgentSince != nil ? reason : nil,
          font: style.captionFont,
          locale: style.locale, in: values)
        caption.align(rtl ? .left : .right)
        caption.configureAccessibility(
          id: row.awaitingAgentSince != nil ? "awaiting-agent-\(row.id)" : "prompt-state-\(row.id)")
        caption.setToolTip(nil)
      } else {
        (caption.text, caption.textColor, caption.textAlignment) = (
          decoration.workedFor.map(TurnElapsed.worked), .secondaryLabel, .natural
        )
        caption.configureAccessibility(id: "worked-for")
        caption.setToolTip(stamp.map { "Finished \($0)" })
      }
      caption.isHidden = caption.text == nil && caption.attributedText == nil
    }
    private func placeSubmission(_ button: UIButton, captionSize: CGSize, rtl: Bool) -> CGFloat {
      let gap = Theme.Spacing.small
      let title =
        button.titleLabel?.sizeThatFits(
          CGSize(width: columnWidth, height: .greatestFiniteMagnitude)) ?? .zero
      let width = min(columnWidth, max(Theme.Control.target, ceil(title.width)))
      let height = max(Theme.Control.target, ceil(title.height))
      let wraps = captionSize.width + gap + width > columnWidth
      let lineHeight = max(captionSize.height, height)
      let inset = wraps ? 0 : width + gap
      caption.frame = CGRect(
        x: rtl ? inset : columnWidth - inset - captionSize.width,
        y: wraps ? 0 : (lineHeight - captionSize.height) / 2, width: captionSize.width,
        height: captionSize.height)
      button.frame = CGRect(
        x: rtl ? 0 : columnWidth - width,
        y: wraps ? captionSize.height + Theme.Spacing.tiny : (lineHeight - height) / 2,
        width: width, height: height)
      return wraps ? button.frame.maxY : lineHeight
    }
    private func controlSize(_ view: UIView) -> CGSize {
      let target = max(Theme.Control.target, style.captionHeight)
      let size =
        view is UIButton
        ? CGSize(width: target, height: target)
        : view.sizeThatFits(CGSize(width: columnWidth, height: .greatestFiniteMagnitude))
      return CGSize(width: min(columnWidth, ceil(size.width)), height: ceil(size.height))
    }
    private func place(_ controls: [UIView], rtl: Bool, pending: Bool) -> CGFloat {
      let gap = Theme.Spacing.medium
      func position(_ view: UIView, _ size: CGSize, leading: CGFloat, top: CGFloat) {
        view.frame = CGRect.rtl(
          leading: leading, top: top, width: size.width, height: size.height, in: columnWidth,
          rtl: rtl)
      }
      let captionSize = caption.isHidden ? .zero : controlSize(caption)
      guard !controls.isEmpty else {
        position(
          caption, captionSize, leading: pending ? columnWidth - captionSize.width : 0, top: 0)
        return captionSize.height
      }
      let sizes = controls.map(controlSize)
      let controlsWidth =
        sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(controls.count - 1) * gap
      let shareLine =
        !pending && !caption.isHidden && captionSize.width + gap + controlsWidth <= columnWidth
      let lineHeight = max(shareLine ? captionSize.height : 0, sizes.map(\.height).max() ?? 0)
      var top: CGFloat = 0
      if let submitButton {
        top = placeSubmission(submitButton, captionSize: captionSize, rtl: rtl) + Theme.Spacing.tiny
      } else if !caption.isHidden {
        position(
          caption, captionSize, leading: pending ? columnWidth - captionSize.width : 0,
          top: shareLine ? (lineHeight - captionSize.height) / 2 : 0)
        if !shareLine { top = captionSize.height + Theme.Spacing.tiny }
      }
      var start = 0
      while start < controls.count {
        var end = start + 1
        var width = sizes[start].width
        while end < controls.count && width + gap + sizes[end].width <= columnWidth {
          width += gap + sizes[end].width
          end += 1
        }
        var leading = pending || shareLine ? columnWidth - width : 0
        for index in start..<end {
          let size = sizes[index]
          position(
            controls[index], size, leading: leading, top: top + (lineHeight - size.height) / 2)
          leading += size.width + gap
        }
        if end < controls.count { top += lineHeight + Theme.Spacing.tiny }
        start = end
      }
      return top + lineHeight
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
      configureAccessibility(id: next.identifier, help: next.unavailableReason)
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
      configureAccessibility(label: copied ? String(localized: "Copied") : item.title)
    }
  }
#endif
