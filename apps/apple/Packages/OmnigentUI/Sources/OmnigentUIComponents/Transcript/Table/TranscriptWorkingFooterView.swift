import Foundation
import Observation
import SwiftUI

#if os(macOS)
  import AppKit
  typealias TranscriptFooterStyle = TranscriptTableTextStyle
#elseif os(iOS)
  import UIKit
  typealias TranscriptFooterStyle = TranscriptCollectionTextStyle
#endif

#if os(macOS) || os(iOS)
  /// The bottom spacer and the live working line share a cell as the answer starts and stops.
  final class TranscriptWorkingFooterView: LoopingPlatformView {
    private let style: TranscriptFooterStyle
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.footer) }
    private(set) var idealHeight: CGFloat = 1
    private var working: TranscriptTableFooter.Working?
    private var clock: Timer?
    private var watchingAppearance = false
    private lazy var dots: LoopingLayerHost = {
      let view = LoopingLayerHost()
      #if os(macOS)
        view.setAccessibilityElement(false)
      #endif
      return view
    }()
    #if os(macOS)
      private lazy var caption: NSTextField = {
        let field = NSTextField(wrappingLabelWithString: "")
        field.textColor = .secondaryLabelColor
        field.setAccessibilityElement(false)
        return field
      }()
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
      override var isFlipped: Bool { true }
    #else
      private lazy var caption: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        return label
      }()
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    init(style: TranscriptFooterStyle) {
      self.style = style
      super.init(frame: .zero)
      #if os(macOS)
        setAccessibilityRole(.staticText)
        setAccessibilityElement(false)
      #else
        accessibilityTraits = .staticText
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let footer) = row.content, footer.usesNativeWorkingLine else { return }
      shown = .init(id: row.id, version: version, width: width)
      let wasWorking = working != nil
      working = footer.working
      guard working != nil else {
        if wasWorking {
          caption.removeFromSuperview()
          dots.removeFromSuperview()
        }
        updateClock()
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
        #if os(macOS)
          setAccessibilityElement(false)
          setAccessibilityIdentifier("")
          setAccessibilityLabel("")
        #else
          accessibilityIdentifier = nil
          accessibilityLabel = nil
          isAccessibilityElement = false
        #endif
        return
      }
      if !wasWorking {
        addSubview(caption)
        addSubview(dots)
      }
      configureAppearance()
      layoutLine()
      updateClock()
    }

    private func configureAppearance() {
      guard working != nil else { return }
      let environment: EnvironmentValues?
      if isAttached && !watchingAppearance {
        watchingAppearance = true
        environment = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.watchingAppearance = false
            if self.isAttached {
              self.configureAppearance()
              self.refreshHeight()
            }
          }
        }
      } else {
        environment = style.environment.values
      }
      guard let environment else { return }
      dots.configure(
        shape: TypingIndicator.shape, motion: TypingIndicator.motion,
        colors: LoopingColors(.secondary, for: TypingIndicator.shape, in: environment),
        isAnimating: !environment.accessibilityReduceMotion && environment.appearsActive
          && environment.windowIsActive)
      #if os(macOS)
        let font = NSFont.preferredFont(forTextStyle: .callout)
        caption.font = .monospacedDigitSystemFont(
          ofSize: font.pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
        caption.font = .monospacedDigitSystemFont(
          ofSize: font.pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .regular)
      #endif
    }

    private func layoutLine() {
      guard let working, let shown else { return }
      let title = TurnElapsed.label(since: working.startedAt, now: Date())
      let column = style.metrics(width: shown.width)
      let rtl = style.environment.values?.layoutDirection == .rightToLeft
      let glyphWidth = TypingIndicator.size.width
      let gap = Theme.Spacing.small
      let width = max(0, column.columnWidth - glyphWidth - gap)
      let proposal = CGSize(width: max(1, width), height: CGFloat.greatestFiniteMagnitude)
      #if os(macOS)
        if caption.stringValue != title { caption.stringValue = title }
        let inset = TranscriptTableFoldButton.labelInset
        let bounds = CGRect(
          origin: .zero, size: CGSize(width: proposal.width + 2 * inset, height: proposal.height))
        let captionHeight = ceil(
          caption.cell?.cellSize(forBounds: bounds).height ?? caption.intrinsicContentSize.height)
        caption.alignment = rtl ? .right : .left
        setAccessibilityElement(true)
        setAccessibilityLabel(title)
        setAccessibilityIdentifier(WorkingIndicator.identifier)
      #else
        if caption.text != title { caption.text = title }
        let inset: CGFloat = 0
        let captionHeight = ceil(caption.sizeThatFits(proposal).height)
        caption.textAlignment = rtl ? .right : .left
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityIdentifier = WorkingIndicator.identifier
      #endif
      let height = max(Theme.Control.target, captionHeight)
      let minX = column.columnX
      let glyphX = rtl ? minX + max(0, column.columnWidth - glyphWidth) : minX
      dots.frame = CGRect(
        x: glyphX, y: floor((height - TypingIndicator.size.height) / 2),
        width: min(glyphWidth, column.columnWidth), height: TypingIndicator.size.height)
      let captionX = rtl ? minX : minX + glyphWidth + gap
      caption.frame = CGRect(
        x: captionX - inset, y: floor((height - captionHeight) / 2),
        width: width + 2 * inset, height: captionHeight)
      idealHeight = height + TranscriptTableFooterView.bottomPadding(isCLI: false, hasContent: true)
    }

    private func refreshHeight() {
      let previous = idealHeight
      layoutLine()
      if idealHeight != previous {
        #if os(macOS)
          idealSizeChanged?(self)
        #else
          sizeChanged?(self)
        #endif
      }
    }

    private var isAttached: Bool {
      #if os(macOS)
        unsafe window != nil
      #else
        window != nil
      #endif
    }

    private func updateClock() {
      guard isAttached, working?.startedAt != nil else {
        clock?.invalidate()
        clock = nil
        return
      }
      guard clock == nil else { return }
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshHeight() }
      }
      timer.tolerance = 0.1
      RunLoop.main.add(timer, forMode: .common)
      clock = timer
    }

    private func attachmentChanged() {
      if isAttached, working != nil {
        configureAppearance()
        refreshHeight()
      }
      updateClock()
    }

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachmentChanged()
      }
    #else
      override func didMoveToWindow() {
        super.didMoveToWindow()
        attachmentChanged()
      }
    #endif
  }
#endif

#if os(macOS)
  extension TranscriptWorkingFooterView: TranscriptTableCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptWorkingFooterView: TranscriptCollectionRowView {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() {}
  }
#endif
