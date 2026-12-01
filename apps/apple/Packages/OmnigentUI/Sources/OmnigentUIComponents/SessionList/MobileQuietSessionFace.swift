#if os(iOS)
  import SwiftUI
  import UIKit

  extension SessionRow {
    var usesMobileQuietFace: Bool {
      guard case .standalone = family, inlineRename == nil, !isSelecting else { return false }
      return session.attention == .idle || session.attention == .unread
    }
  }

  struct MobileQuietSessionFace: View {
    let row: SessionRow
    let labels: SessionRowLabels

    var body: some View {
      if row.quietIndicator == .age, row.now == nil {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
          face(at: clock.date)
        }
      } else {
        face(at: row.now ?? .now)
      }
    }

    private func face(at now: Date) -> some View {
      MobileSessionFaceSurface(row: row, labels: labels, now: now)
        .frame(maxWidth: .infinity, alignment: .leading)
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
      let indicator: SessionQuietIndicator
      let age: String?
      let shared: Bool
      let harness: AgentHarnessImageKey?
      let unread: Color.Resolved
      let size: DynamicTypeSize
      let bold: Bool
      let direction: LayoutDirection
    }

    private let harness = UIImageView()
    let title = UILabel()
    private let goal = MobileSessionCaption()
    private let metadata = MobileSessionCaption()
    private let shared = UIImageView()
    private let marker = UIImageView()
    private let unread = UIView()
    let ageLabel = UILabel()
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
      for image in [harness, shared, marker] {
        image.contentMode = .scaleAspectFit
        image.setContentCompressionResistancePriority(.required, for: .horizontal)
        image.setContentHuggingPriority(.required, for: .horizontal)
      }
      let end = UIStackView(arrangedSubviews: [shared, marker, unread, ageLabel])
      end.alignment = .center
      end.spacing = Theme.Spacing.extraSmall
      end.setContentHuggingPriority(.required, for: .horizontal)
      ageLabel.textColor = .secondaryLabel
      ageLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      unread.layer.cornerRadius = 3
      let dotWidth = unread.widthAnchor.constraint(equalToConstant: 6)
      dotWidth.priority = .defaultHigh
      NSLayoutConstraint.activate([dotWidth, unread.heightAnchor.constraint(equalToConstant: 6)])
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
      let indicator = row.quietIndicator
      let next = Display(
        labels: labels, indicator: indicator,
        age: indicator == .age ? RelativeTime.short(row.session.updatedDate, now: now) : nil,
        shared: row.info.isShared,
        harness: icon == .hidden
          ? nil
          : AgentHarnessImageKey(
            identifier: row.info.harness, style: icon,
            scheme: environment.colorScheme, scale: environment.displayScale),
        unread: Theme.unread.resolve(in: environment).resolve(in: environment),
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      accessibilityLabel = row.accessibilityText(for: row.visibleDetails)
      marker.accessibilityIdentifier =
        indicator == .muted ? "session-row-muted-\(row.session.id)" : nil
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
      updateIndicator(next, font: caption)
      idealSize = rowStack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private func updateIndicator(_ value: Display, font: UIFont) {
      let symbol: String? =
        switch value.indicator {
        case .disconnected: "bolt.horizontal.circle"
        case .draft: "pencil"
        case .muted: "bell.slash"
        default: nil
        }
      marker.image = symbol.flatMap {
        UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font))
      }
      marker.tintColor = .secondaryLabel
      marker.isHidden = symbol == nil
      unread.backgroundColor = UIColor(Color(value.unread))
      unread.isHidden = value.indicator != .unread
      ageLabel.font = .monospacedDigitSystemFont(
        ofSize: font.pointSize, weight: value.bold ? .semibold : .regular)
      ageLabel.text = value.age
      ageLabel.isHidden = value.age == nil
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
