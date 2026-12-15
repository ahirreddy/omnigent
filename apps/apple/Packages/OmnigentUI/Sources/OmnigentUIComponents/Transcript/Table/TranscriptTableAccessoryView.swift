#if os(macOS) || os(iOS)
  import OmnigentPlatform

  /// A part of a settled message beside its text that a text cell draws beside the message.
  enum TranscriptTableAccessory: Hashable {
    /// The message's attachments: uploaded images inline, everything else as chips.
    case attachments([Attachment])
    /// A prompt's @-mentioned workspace files and folders, as chips above its text.
    case mentions([UserPrompt.Mention])
    /// A long prompt's "Show full prompt" button, or "Collapse prompt" once it shows whole.
    case promptToggle(title: String, collapses: Bool)
    /// What a design-tool message was about, under its words.
    case designSubject(DesignRequest)
    /// "Interrupted": under an answer's text, or under a prompt's bubble.
    case interrupted
    case preparing
    case responding
    /// The server could not deliver the prompt.
    case startupDelivery(StartupDelivery)
    /// A content part this app can't show: one quiet line that opens to any safe text.
    case unsupported(Activity)
    /// "From @sender" over an open message another session sent, with its collapse button.
    case origin(sessionID: String)
    /// A collapsed message from another session: its sender and first line.
    case collapsedOrigin(sessionID: String, preview: String)

    /// Whether its button opens or closes a message from another session, not a long prompt.
    var togglesOrigin: Bool {
      switch self {
      case .origin, .collapsedOrigin: true
      default: false
      }
    }
  }
#endif

#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// One accessory at the width its stack offers it, sized as that stack sizes it: as wide as
  /// it lays out there, and as tall.
  struct TranscriptTableAccessoryRoot: TranscriptTablePieceContent {
    var accessory: TranscriptTableAccessory?
    /// The message it belongs to; a view reused for another message starts its state afresh.
    var rowID: String
    var width: CGFloat
    /// What a button in it does.
    var action: (@MainActor () -> Void)?
    let environment: TranscriptTableEnvironment

    func makeView(reusing previous: NativeView?) -> NativeView {
      guard let accessory else { return NativeSlot(frame: .zero) }
      return makeAccessory(accessory, in: environment.values ?? NativeViewContext())
    }

    private func makeAccessory(_ accessory: TranscriptTableAccessory, in context: NativeViewContext)
      -> NativeView
    {
      switch accessory {
      case .attachments(let attachments):
        AttachmentStrip(attachments: attachments).makeView(in: context)
      case .mentions(let mentions):
        AttachedPathChips(mentions: mentions).makeView(in: context)
      case .promptToggle(let title, let collapses):
        UserPromptToggle(title: title, collapses: collapses) { action?() }.makeView(in: context)
      case .designSubject(let request):
        DesignRequestSubject(request: request).makeView(in: context)
      case .interrupted:
        InterruptedLabel(rowID: rowID).makeView(in: context)
      case .preparing, .responding:
        RespondingLabel(preparing: accessory == .preparing).makeView(in: context)
      case .startupDelivery(let outcome):
        StartupDeliveryLabel(outcome: outcome, rowID: rowID).makeView(in: context)
      case .unsupported(let activity):
        UnsupportedContentView(activity: activity, rowID: rowID).makeView(in: context)
      case .origin(let sessionID):
        SessionOriginHeader(sessionID: sessionID) { action?() }.makeView(in: context)
      case .collapsedOrigin(let sessionID, let preview):
        CollapsedSessionMessage(sessionID: sessionID, preview: preview) { action?() }
          .makeView(in: context)
      }
    }
  }

  /// A reusable part of a message, sized at the width offered by its bubble or column.
  @MainActor
  protocol TranscriptTableAccessorySurface: NSView {
    var accessory: TranscriptTableAccessory? { get }
    var idealSize: CGSize { get }
    var onToggle: (@MainActor () -> Void)? { get set }
    var sizeChanged: (() -> Void)? { get set }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
  }

  /// A reusable AppKit container for one message accessory.
  final class TranscriptTableAccessoryView: TranscriptTablePieceView<TranscriptTableAccessoryRoot>,
    TranscriptTableAccessorySurface
  {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableAccessoryView {
      TranscriptTableAccessoryView(
        rootView: TranscriptTableAccessoryRoot(
          accessory: nil, rowID: "", width: 0, environment: environment))
    }

    var accessory: TranscriptTableAccessory? { rootView.accessory }
    /// What a button in it does: set once by the cell, which knows the message it shows.
    var onToggle: (@MainActor () -> Void)?

    /// Shows message `rowID`'s `accessory` offered `width`, unless it shows it already.
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let root = rootView
      guard accessory != root.accessory || rowID != root.rowID || width != root.width else {
        return
      }
      present(
        TranscriptTableAccessoryRoot(
          accessory: accessory, rowID: rowID, width: width, action: onToggle,
          environment: root.environment))
    }
  }
#endif
