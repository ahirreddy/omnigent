#if os(macOS)
  import AppKit
  import SwiftUI

  /// The visible row and its offscreen measurement choose the same control at the offered width.
  enum TranscriptTableAccessoryRenderer: Hashable {
    case hosted, promptToggle, status, responding, fileAttachments, mentions, sessionOrigin

    init(_ accessory: TranscriptTableAccessory, style: TranscriptTableTextStyle, width: CGFloat) {
      if accessory == .responding {
        self = .responding
        return
      }
      guard style.usesNativeTableGrid, style.environment.values?.legibilityWeight != .bold else {
        self = .hosted
        return
      }
      switch accessory {
      case .origin, .collapsedOrigin:
        self = .sessionOrigin
      case .attachments:
        self = .fileAttachments
      case .mentions:
        self = .mentions
      case .promptToggle(let title, _):
        self = TranscriptTablePromptToggle.size(title).width <= width ? .promptToggle : .hosted
      case .interrupted, .startupDelivery:
        let content = TranscriptTableStatusContent(
          accessory, rowID: "", environment: style.environment)
        self = content.map { $0.size.width <= width } == true ? .status : .hosted
      default:
        self = .hosted
      }
    }

    func accepts(_ view: any TranscriptTableAccessorySurface) -> Bool {
      switch self {
      case .sessionOrigin: view is TranscriptTableSessionOrigin
      case .mentions: view is TranscriptTableMentionChips
      case .fileAttachments: view is TranscriptTableFileCards
      case .hosted: view is TranscriptTableAccessoryView
      case .promptToggle: view is TranscriptTablePromptToggle
      case .status: view is TranscriptTableStatusLabel
      case .responding: view is TranscriptRespondingView
      }
    }

    func make(style: TranscriptTableTextStyle) -> any TranscriptTableAccessorySurface {
      switch self {
      case .sessionOrigin: TranscriptTableSessionOrigin(style: style)
      case .mentions: TranscriptTableMentionChips(style: style)
      case .fileAttachments: TranscriptTableFileCards(style: style)
      case .hosted: TranscriptTableAccessoryView.make(environment: style.environment)
      case .promptToggle: TranscriptTablePromptToggle()
      case .status: TranscriptTableStatusLabel(environment: style.environment)
      case .responding: TranscriptRespondingView(style: style)
      }
    }
  }

  /// The borderless Show full prompt / Collapse prompt action inside a message bubble.
  final class TranscriptTablePromptToggle: NSButton, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    private static let labelFont = NSFont.preferredFont(forTextStyle: .callout)

    init() {
      super.init(frame: .zero)
      isBordered = false
      alignment = .left
      font = Self.labelFont
      target = self
      action = #selector(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func size(_ title: String) -> CGSize {
      let size = NSAttributedString(string: title, attributes: [.font: labelFont]).size()
      return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard self.accessory != accessory, case .promptToggle(let title, let collapses) = accessory
      else { return }
      self.accessory = accessory
      attributedTitle = NSAttributedString(
        string: title,
        attributes: [.font: Self.labelFont, .foregroundColor: NSColor.controlAccentColor])
      setAccessibilityLabel(title)
      setAccessibilityIdentifier(collapses ? "" : "user-prompt-show-more")
      idealSize = Self.size(title)
    }

    @objc private func toggle() { onToggle?() }
  }

  private struct TranscriptTableStatusContent {
    static let deliveryCaption = TranscriptTableCaptionLabel(symbol: StartupDeliveryLabel.symbol)
    let caption: TranscriptTableCaptionLabel?
    let title: String
    let symbol: String
    let identifier: String
    let font: NSFont
    let glyphWidth: CGFloat
    let gap: CGFloat

    init?(
      _ accessory: TranscriptTableAccessory, rowID: String, environment: TranscriptTableEnvironment
    ) {
      var resource: LocalizedStringResource
      switch accessory {
      case .interrupted:
        caption = nil
        resource = InterruptedLabel.title
        symbol = InterruptedLabel.symbol
        identifier = InterruptedLabel(rowID: rowID).identifier
        font = .preferredFont(forTextStyle: .callout)
        glyphWidth = TurnStatusRow<EmptyView, EmptyView>.glyphWidth
        gap = Theme.Spacing.small
      case .startupDelivery(let outcome):
        let label = StartupDeliveryLabel(outcome: outcome, rowID: rowID)
        resource = label.title
        symbol = StartupDeliveryLabel.symbol
        identifier = label.identifier
        caption = Self.deliveryCaption
        font = TranscriptTableCaptionLabel.font
        glyphWidth = Self.deliveryCaption.imageFrame.width
        gap = Theme.Spacing.small
      default: return nil
      }
      if let locale = environment.values?.locale { resource.locale = locale }
      title = String(localized: resource)
    }

    var size: CGSize {
      let text = NSAttributedString(string: title, attributes: [.font: font]).size()
      return CGSize(
        width: ceil(glyphWidth + gap + text.width), height: ceil(caption?.height ?? text.height))
    }
  }

  /// A read-only status with one VoiceOver label and a decorative SF Symbol.
  final class TranscriptTableStatusLabel: NSView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    private let environment: TranscriptTableEnvironment
    private let glyph = NSImageView()
    let label = NSTextField(labelWithString: "")

    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
      super.init(frame: .zero)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byClipping
      label.setAccessibilityElement(false)
      glyph.imageAlignment = .alignLeft
      glyph.contentTintColor = .secondaryLabelColor
      glyph.setAccessibilityElement(false)
      addSubview(glyph)
      addSubview(label)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard
        let status = TranscriptTableStatusContent(accessory, rowID: rowID, environment: environment)
      else { return }
      self.accessory = accessory
      if label.stringValue != status.title || label.font != status.font {
        label.stringValue = status.title
        label.font = status.font
        glyph.image =
          status.caption?.image
          ?? NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: status.font.pointSize, weight: .regular))
      }
      let size = status.size
      let textX = status.glyphWidth + status.gap
      let inset = TranscriptTableFoldButton.labelInset
      label.frame = CGRect(
        x: textX - inset, y: status.caption?.textTop ?? 0, width: size.width - textX + 2 * inset,
        height: status.caption == nil ? size.height : TranscriptTableCaptionLabel.textHeight)
      glyph.frame =
        status.caption?.imageFrame
        ?? CGRect(x: 0, y: 0, width: status.glyphWidth, height: size.height)
      idealSize = size
      setAccessibilityLabel(status.title)
      setAccessibilityIdentifier(status.identifier)
    }

    override var isFlipped: Bool { true }
  }
#endif
