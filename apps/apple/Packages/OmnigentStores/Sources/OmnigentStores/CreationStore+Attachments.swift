public import Foundation
public import OmnigentCoreFFI

extension CreationStore {
  /// Stages a file for the first message.
  public func stageAttachment(_ attachment: PendingAttachment) {
    attachments.append(attachment)
  }

  /// Stages a text paste within the limits of the first-message upload draft.
  public func stagePastedText(filename: String, data: Data) -> Bool {
    let mebibyte = 1_024 * 1_024
    guard attachments.count < 8, data.count <= 10 * mebibyte,
      attachments.reduce(data.count, { $0 + $1.data.count }) <= 50 * mebibyte
    else { return false }
    stageAttachment(PendingAttachment(filename: filename, mediaType: "text/plain", data: data))
    return true
  }

  /// Removes a staged file.
  public func removeAttachment(_ id: UUID) {
    if let item = stagedItems.removeValue(forKey: id) {
      uploadComposer?.removeAttachment(item)
    }
    attachments.removeAll { $0.id == id }
  }

  /// The transfer state of a file after its session was created.
  public func attachmentStatus(_ id: UUID) -> UploadStatus? {
    guard let item = stagedItems[id] else { return nil }
    return uploadComposer?.attachments.items.first { $0.id == item }?.status
  }

  /// Takes every staged file away, for a composer that keeps them while it is not shown.
  /// - Returns: The files, in the order they were staged.
  public func takeAttachments() -> [PendingAttachment] {
    defer { attachments = [] }
    return attachments
  }

  /// Stages files a composer kept, after any staged now.
  /// - Parameter kept: The files.
  public func restoreAttachments(_ kept: [PendingAttachment]) {
    attachments += kept
  }
}
