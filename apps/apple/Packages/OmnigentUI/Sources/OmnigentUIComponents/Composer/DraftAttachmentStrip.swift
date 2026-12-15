import Foundation
import OmnigentPlatform

struct DraftAttachmentStrip {
  let attachments: [DraftAttachment]
  let remove: ((DraftAttachment) -> Void)?
  var retry: ((DraftAttachment) -> Void)?
}

extension DraftAttachment {
  var canRetry: Bool {
    if case .failed = state { return true }
    return false
  }

  var removalLabel: String {
    if case .uploading = state { return "Cancel upload of \(title)" }
    return "Remove \(title)"
  }

  func statusText(locale: Locale) -> String {
    switch state {
    case .failed(let message), .uncertain(let message): return message
    case .uploading(let progress):
      guard let progress else { return "Uploading" }
      return
        "Uploading \(progress.formatted(.percent.precision(.fractionLength(0)).locale(locale)))"
    case .uploaded: return "Uploaded"
    case .ready:
      return byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        ?? "Ready"
    }
  }

  /// A progress tick doesn't change the space the longest percentage needs.
  func hasSameWidth(as other: Self) -> Bool {
    guard title == other.title, canRetry == other.canRetry else { return false }
    if case .uploading = state, case .uploading = other.state { return true }
    return state == other.state && byteCount == other.byteCount
  }
}

/// Both native collections update visible faces in place and resolve presses against the latest draft.
@MainActor
final class DraftAttachmentItems: NSObject {
  private(set) var strip: DraftAttachmentStrip
  private(set) var style: DraftAttachmentStyle
  private(set) var ids: [String] = []
  private var files: [String: DraftAttachment] = [:]
  private var widths: [String: CGFloat] = [:]

  init(_ strip: DraftAttachmentStrip, environment: NativeViewContext) {
    self.strip = strip
    style = DraftAttachmentStyle(environment)
  }

  func update(_ next: DraftAttachmentStrip, environment: NativeViewContext) -> Bool {
    let nextStyle = DraftAttachmentStyle(environment)
    let metricsChanged =
      style.textSize != nextStyle.textSize || style.bold != nextStyle.bold
      || style.locale != nextStyle.locale || (strip.retry == nil) != (next.retry == nil)
      || (strip.remove == nil) != (next.remove == nil)
    if metricsChanged { widths.removeAll(keepingCapacity: true) }
    let filesChanged = ids.isEmpty || strip.attachments != next.attachments
    strip = next
    style = nextStyle
    guard filesChanged else { return metricsChanged }
    var ids: [String] = []
    var layoutChanged = metricsChanged
    for file in next.attachments {
      ids.append(file.id)
      if let previous = files[file.id] {
        if previous == file { continue }
        if !file.hasSameWidth(as: previous) {
          widths[file.id] = nil
          layoutChanged = true
        }
      }
      files[file.id] = file
    }
    if self.ids != ids {
      let removed = Set(self.ids).subtracting(ids)
      for id in removed {
        files[id] = nil
        widths[id] = nil
      }
      self.ids = ids
      layoutChanged = true
    }
    return layoutChanged
  }

  func configure(_ chip: DraftAttachmentChip, id: String) {
    guard let file = files[id] else { return }
    chip.apply(
      file, style: style, retry: strip.retry != nil && file.canRetry, remove: strip.remove != nil)
    chip.invoke = { [weak self] retry in
      guard let self, style.enabled, let live = files[id] else { return }
      if retry {
        if live.canRetry { strip.retry?(live) }
      } else {
        strip.remove?(live)
      }
    }
  }

  func width(at index: Int, viewport: CGFloat) -> CGFloat {
    guard ids.indices.contains(index), let file = files[ids[index]] else { return 1 }
    let width: CGFloat
    if let measured = widths[file.id] {
      width = measured
    } else {
      width = style.width(
        of: file, retry: strip.retry != nil && file.canRetry, remove: strip.remove != nil)
      widths[file.id] = width
    }
    return max(1, min(width, viewport - 2 * Theme.Spacing.tiny))
  }
}
