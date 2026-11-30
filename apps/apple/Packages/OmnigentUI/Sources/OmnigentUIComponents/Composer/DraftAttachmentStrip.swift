import SwiftUI

struct DraftAttachmentStrip: View {
  let attachments: [DraftAttachment]
  let remove: ((DraftAttachment) -> Void)?
  var retry: ((DraftAttachment) -> Void)?
  @State private var maximumChipWidth: CGFloat?

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: Theme.Spacing.small) {
        ForEach(attachments) { attachment in
          DraftAttachmentChip(attachment: attachment, remove: remove, retry: retry)
            .frame(maxWidth: maximumChipWidth, alignment: .leading)
        }
      }
      .padding(Theme.Spacing.tiny)
    }
    .scrollIndicators(.never)
    .onGeometryChange(for: CGFloat.self) { proxy in
      max(0, proxy.size.width - 2 * Theme.Spacing.tiny)
    } action: { width in
      maximumChipWidth = width
    }
  }
}

private struct DraftAttachmentChip: View {
  let attachment: DraftAttachment
  let remove: ((DraftAttachment) -> Void)?
  var retry: ((DraftAttachment) -> Void)?

  var body: some View {
    HStack(spacing: Theme.Spacing.small) {
      icon
      VStack(alignment: .leading, spacing: 0) {
        Text(attachment.title).font(.caption).lineLimit(1)
        Text(detail)
          .font(.caption2)
          .foregroundStyle(isFailed ? Theme.failure : .secondary)
          .lineLimit(2)
      }
      .frame(maxWidth: 200, alignment: .leading)
      if case .failed = attachment.state, let retry {
        Button("Retry \(attachment.title)", systemImage: "arrow.clockwise") {
          retry(attachment)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Retry \(attachment.title)")
        .accessibilityIdentifier("draft-attachment-retry-\(attachment.id)")
      }
      if let remove {
        Button(removeLabel, systemImage: "xmark.circle.fill") {
          remove(attachment)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(removeLabel)
        .accessibilityIdentifier("draft-attachment-remove-\(attachment.id)")
      }
    }
    .padding(.horizontal, Theme.Spacing.small)
    .padding(.vertical, Theme.Spacing.extraSmall)
    .cardSurface(
      cornerRadius: Theme.Radius.medium, tint: isFailed ? Theme.failure : nil,
      stroke: isFailed ? Theme.failure.opacity(0.4) : nil
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("draft-attachment-\(attachment.id)")
  }

  private var isFailed: Bool {
    attachment.state.failureMessage != nil
  }

  private var removeLabel: String {
    if case .uploading = attachment.state { return "Cancel upload of \(attachment.title)" }
    return "Remove \(attachment.title)"
  }

  @ViewBuilder private var icon: some View {
    switch attachment.state {
    case .uploading(let progress):
      if let progress {
        ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
      } else {
        ProgressView().controlSize(.small)
      }
    case .failed, .uncertain:
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.failure)
        .accessibilityLabel("Failed")
    case .ready, .uploaded:
      Image(systemName: attachment.kind == .image ? "photo" : "doc")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
  }

  private var detail: String {
    switch attachment.state {
    case .failed(let message), .uncertain(let message): return message
    case .uploading(let fraction):
      guard let fraction else { return "Uploading" }
      return "Uploading \(fraction.formatted(.percent.precision(.fractionLength(0))))"
    case .uploaded: return "Uploaded"
    case .ready:
      return attachment.byteCount.map {
        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
      } ?? "Ready"
    }
  }
}
