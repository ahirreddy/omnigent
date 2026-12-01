#if os(iOS)
  import SwiftUI
  import UIKit

  extension SessionRow {
    var usesMobileSessionFace: Bool {
      guard case .standalone = family else { return false }
      return inlineRename == nil && !isSelecting
    }
  }

  struct MobileSessionFace: View {
    let row: SessionRow
    let labels: SessionRowLabels

    var body: some View {
      let ticks = row.activityMarker == nil && row.quietIndicator == .age && row.now == nil
      TimelineView(SessionAgeSchedule(ticks: ticks)) { clock in
        MobileSessionFaceSurface(row: row, labels: labels, now: row.now ?? clock.date)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  /// The age ticks every minute. A change of status keeps the same timeline and native row view.
  nonisolated struct SessionAgeSchedule: TimelineSchedule {
    let ticks: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> some Sequence<Date> {
      sequence(first: startDate) { date in ticks ? date.addingTimeInterval(60) : nil }
    }
  }

  private struct MobileSessionFaceSurface: UIViewRepresentable {
    let row: SessionRow
    let labels: SessionRowLabels
    let now: Date

    func makeUIView(context: Context) -> MobileSessionFaceView { MobileSessionFaceView() }

    func updateUIView(_ view: MobileSessionFaceView, context: Context) {
      view.show(row, labels: labels, now: now, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MobileSessionFaceView, context: Context)
      -> CGSize?
    {
      uiView.show(row, labels: labels, now: now, environment: context.environment)
      let ideal = uiView.idealSize
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal.width
      return CGSize(width: width, height: ideal.height)
    }
  }

  /// A single-line title with optional goal, project and status. Its enclosing list row handles input.
  final class MobileSessionFaceView: UIView {
    private struct Display: Equatable {
      let labels: SessionRowLabels
      let indicator: MobileSessionIndicator
      let shared: Bool
      let harness: AgentHarnessImageKey?
      let size: DynamicTypeSize
      let bold: Bool
      let direction: LayoutDirection
    }

    private let harness = UIImageView()
    let title = UILabel()
    private let goal = MobileSessionCaption()
    private let metadata = MobileSessionCaption()
    private let shared = UIImageView()
    let indicator = MobileSessionIndicatorView()
    private let rowStack = UIStackView()
    private var display: Display?
    private(set) var idealSize = CGSize.zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      let text = UIStackView(arrangedSubviews: [title, goal, metadata])
      text.axis = .vertical
      text.spacing = 1
      title.lineBreakMode = .byTruncatingTail
      text.setContentHuggingPriority(.defaultLow, for: .horizontal)
      for image in [harness, shared] {
        image.contentMode = .scaleAspectFit
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
        image.setContentHuggingPriority(.required, for: .horizontal)
      }
      let end = UIStackView(arrangedSubviews: [shared, indicator])
      end.alignment = .center
      end.spacing = Theme.Spacing.extraSmall
      end.setContentHuggingPriority(.required, for: .horizontal)
      title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      rowStack.spacing = Theme.Spacing.small
      rowStack.alignment = .center
      for view in [harness, text, end] { rowStack.addArrangedSubview(view) }
      rowStack.setCustomSpacing(4, after: text)
      addSubview(rowStack)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ row: SessionRow, labels: SessionRowLabels, now: Date, environment: EnvironmentValues
    ) {
      let icon = row.harnessIcon.resolved(
        isActive: SessionRow.isActive(row.session, info: row.info))
      let next = Display(
        labels: labels, indicator: .init(row, now: now, in: environment),
        shared: row.info.isShared,
        harness: icon == .hidden
          ? nil
          : AgentHarnessImageKey(
            identifier: row.info.harness, style: icon,
            scheme: environment.colorScheme, scale: environment.displayScale),
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      accessibilityLabel = row.accessibilityText(for: row.visibleDetails)
      indicator.symbol.accessibilityIdentifier =
        row.activityMarker == nil && row.quietIndicator == .muted
        ? "session-row-muted-\(row.session.id)" : nil
      guard display != next else { return }
      display = next
      let traits = UITraitCollection {
        $0.preferredContentSizeCategory = UIContentSizeCategory(next.size)
        $0.legibilityWeight = next.bold ? .bold : .regular
      }
      let body = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let small = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
      title.font =
        next.labels.unread
        ? .systemFont(ofSize: body.pointSize, weight: next.bold ? .bold : .semibold) : body
      title.text = labels.title
      title.textColor = labels.muted ? .secondaryLabel : .label
      goal.show(labels.goal, font: caption)
      metadata.show(labels.metadata, font: caption)
      semanticContentAttribute =
        next.direction == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      harness.image = next.harness?.image()
      harness.isHidden = harness.image == nil
      shared.image =
        next.shared
        ? UIImage(
          systemName: "person.2", withConfiguration: UIImage.SymbolConfiguration(font: small)) : nil
      shared.tintColor = .secondaryLabel
      shared.isHidden = !next.shared
      indicator.show(next.indicator, caption: caption, small: small, bold: next.bold)
      let size = rowStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
      if idealSize != size {
        idealSize = size
        invalidateIntrinsicContentSize()
      }
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      rowStack.frame = bounds
    }
  }

  private final class MobileSessionCaption: UIStackView {
    private let symbol = UIImageView()
    private let label = UILabel()

    override init(frame: CGRect) {
      super.init(frame: frame)
      alignment = .center
      spacing = Theme.Spacing.tiny
      label.textColor = .secondaryLabel
      label.lineBreakMode = .byTruncatingTail
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      addArrangedSubview(symbol)
      addArrangedSubview(label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ caption: SessionRowLabels.Caption?, font: UIFont) {
      isHidden = caption == nil
      label.font = font
      label.text = caption?.text
      symbol.image = caption?.symbol.flatMap {
        UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font))
      }
      symbol.isHidden = symbol.image == nil
    }
  }
#endif
