#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Where a text cell puts what it shows, as ``TranscriptTableTextFrames`` says.
  extension TranscriptTableTextCell {
    func configureActions(for row: Row) {
      refreshActions()
      guard row.awaitingAgentSince != nil else {
        submissionChanges = nil
        return
      }
      let changes = submissionChanges ?? NativeObservation()
      submissionChanges = changes
      changes.bind { [environment = style.environment, id = row.id] in
        TranscriptAwaitingPrompt.Submission(rowID: id, values: environment.values)
      } update: { [weak self] action in
        guard let self, action != awaitingPrompt?.submission else { return }
        blockSizeChanged()
      }
    }

    /// Places the text, the parts beside it, the bubble and the footer; returns the row's
    /// height.
    func layOutContent(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      awaitingPrompt = TranscriptAwaitingPrompt(message, style: style, width: metrics.columnWidth)
      return switch message.role {
      case .answer: layOutAnswer(metrics: metrics, textWidth: textWidth, message: message)
      case .user: layOutPrompt(metrics: metrics, textWidth: textWidth, message: message)
      }
    }

    /// An answer: its runs down the column, then its footer.
    private func layOutAnswer(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      bubbleView.isHidden = true
      avatarView?.isHidden = true
      if !message.row.isStreaming, let palette = style.palette,
        textWidth >= MessageTextContentView.minimumWidth
      {
        // The answers after this one lay out (and draw) ahead at this width.
        MessageTextPrewarm.shared.note(
          palette: palette, width: textWidth, scale: style.drawsAhead ? style.scale : 0,
          raster: style.drawsAhead ? style.rasterStyle : nil)
      }
      let frames = TranscriptTableTextFrames(
        role: .answer, gaps: message.gaps,
        sizes: entrySizes(of: message, textWidth: textWidth, fillsWidth: true), metrics: metrics,
        workedHeight: message.row.isStreaming
          ? nil : message.decoration.workedFor.map { _ in Self.workedLabelHeight },
        hasFooter: !message.row.isStreaming)
      place(frames, message: message)
      if let workedFor = message.decoration.workedFor, let frame = frames.worked {
        let label = workedLabel ?? makeWorkedLabel()
        label.stringValue = TurnElapsed.worked(workedFor)
        label.toolTip = message.decoration.timestamp.map {
          "Finished \(MessageTimestamp.format($0, now: Date()))"
        }
        label.frame = frame
        label.isHidden = false
      } else {
        workedLabel?.isHidden = true
      }
      return frames.height
    }

    /// A user's prompt: its runs in a bubble that hugs them, at the column's trailing edge.
    private func layOutPrompt(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      workedLabel?.isHidden = true
      // The prompts after this one draw ahead at this width; one beside an avatar, narrower,
      // leaves the width to the reader's own.
      if let palette = style.palette, textWidth >= MessageTextContentView.minimumWidth,
        message.avatar == nil
      {
        MessageTextPrewarm.prompts.note(
          palette: palette, width: textWidth, scale: style.drawsAhead ? style.scale : 0,
          raster: style.drawsAhead ? style.rasterStyle : nil)
      }
      // The accessory below the prompt bubble comes last in display order.
      let below = message.belowBubble == nil ? nil : accessoryViews.last
      let frames = TranscriptTableTextFrames(
        role: .user, gaps: message.gaps,
        sizes: entrySizes(of: message, textWidth: textWidth, fillsWidth: false),
        metrics: metrics, workedHeight: nil, belowBubbleSize: below?.idealSize,
        hasAvatar: message.avatar != nil, awaitingHeight: awaitingPrompt?.height ?? 0)
      place(frames, message: message)
      if let below, let frame = frames.belowBubble { below.frame = frame }
      placeAvatar(message.avatar, at: frames.avatar)
      if let bubble = frames.bubble {
        bubbleView.frame = bubble
        bubbleView.color = style.bubble
        bubbleView.isHidden = false
      }
      return frames.height
    }

    /// Shows `author`'s avatar at `frame`, or none.
    private func placeAvatar(_ author: String?, at frame: CGRect?) {
      guard let author, let frame else {
        avatarView?.isHidden = true
        return
      }
      let view = avatarView ?? TranscriptTableAvatarView()
      if avatarView == nil {
        addSubview(view)
        avatarView = view
      }
      view.show(author: author)
      view.frame = frame
      view.isHidden = false
    }

    /// Each of `message`'s entries' sizes at `textWidth`: as wide as that when they fill it, else
    /// as their own.
    private func entrySizes(
      of message: TranscriptTableTextMessage, textWidth: CGFloat, fillsWidth: Bool
    ) -> [CGSize] {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      return message.entries.map { entry in
        switch entry {
        case .piece:
          return runs.next()?.size(for: textWidth, fillsWidth: fillsWidth) ?? .zero
        case .accessory:
          guard let size = accessories.next()?.idealSize else { return .zero }
          return CGSize(
            width: fillsWidth ? textWidth : min(textWidth, size.width), height: size.height)
        case .empty:
          return .zero
        }
      }
    }

    /// Puts the runs and the parts beside them where `frames` says, and the actions' row.
    private func place(_ frames: TranscriptTableTextFrames, message: TranscriptTableTextMessage) {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      if message.role == .user { bubbleView.alphaValue = awaitingPrompt == nil ? 1 : 0.7 }
      for (entry, frame) in zip(message.entries, frames.entries) {
        let view: NSView?
        switch entry {
        case .piece: view = runs.next()?.view
        case .accessory: view = accessories.next()
        case .empty: continue
        }
        view?.frame = frame
        if message.role == .user { view?.alphaValue = bubbleView.alphaValue }
      }
      actionsTop = frames.actionsTop
      actionsLineHeight = frames.actionsLineHeight
      actionsTrailing = frames.actionsTrailing
      if contentFrame != frames.content {
        contentFrame = frames.content
        noteFocusRingMaskChanged()
        if flashingRowID != nil { flashView?.frame = flashFrame }
      }
    }

    /// The "Worked for" line's height: its caption's.
    static let workedLabelHeight: CGFloat = {
      let label = NSTextField(labelWithString: "Worked for 1s")
      label.font = .preferredFont(forTextStyle: .caption1)
      return label.intrinsicContentSize.height.rounded(.up)
    }()

    private func makeWorkedLabel() -> NSTextField {
      let label = NSTextField(labelWithString: "")
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabelColor
      label.setAccessibilityIdentifier("worked-for")
      addSubview(label)
      workedLabel = label
      return label
    }
  }
#endif
