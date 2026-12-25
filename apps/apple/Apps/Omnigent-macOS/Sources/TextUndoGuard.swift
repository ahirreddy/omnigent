import AppKit

// Drops typing undo when NSTextStorage changes programmatically so undo cannot read stale ranges.
@MainActor
enum TextUndoGuard {
  private static var isInstalled = false
  private static var changedFromCode: [ObjectIdentifier: NSTextStorage] = [:]
  private static var editedLength: [ObjectIdentifier: Int] = [:]
  private static var isUndoing = false

  static func install() {
    guard !isInstalled else { return }
    isInstalled = true
    let center = NotificationCenter.default
    center.addObserver(
      forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: nil,
      using: textChanged)
    center.addObserver(
      forName: NSText.didChangeNotification, object: nil, queue: nil, using: textEdited)
    for (name, undoing): (Notification.Name, Bool) in [
      (.NSUndoManagerWillUndoChange, true), (.NSUndoManagerWillRedoChange, true),
      (.NSUndoManagerDidUndoChange, false), (.NSUndoManagerDidRedoChange, false),
    ] {
      center.addObserver(forName: name, object: nil, queue: nil) { _ in
        if Thread.isMainThread { MainActor.assumeIsolated { isUndoing = undoing } }
      }
    }
  }

  nonisolated private static func textChanged(_ notification: Notification) {
    guard Thread.isMainThread, let storage = notification.object as? NSTextStorage,
      storage.editedMask.contains(.editedCharacters)
    else { return }
    nonisolated(unsafe) let changed = storage
    MainActor.assumeIsolated { unsafe noteChange(changed) }
  }
  nonisolated private static func textEdited(_ notification: Notification) {
    guard Thread.isMainThread, let textView = notification.object as? NSTextView else { return }
    MainActor.assumeIsolated {
      guard let storage = unsafe textView.textStorage else { return }
      let id = ObjectIdentifier(storage)
      (changedFromCode[id], editedLength[id]) = (nil, storage.length)
    }
  }
  private static func noteChange(_ storage: NSTextStorage) {
    if isUndoing {
      editedLength[ObjectIdentifier(storage)] = storage.length
      return
    }
    if changedFromCode.isEmpty {
      DispatchQueue.main.async { MainActor.assumeIsolated { dropUndoOfChangedTexts() } }
    }
    changedFromCode[ObjectIdentifier(storage)] = storage
  }
  private static func dropUndoOfChangedTexts() {
    let storages = changedFromCode.values
    changedFromCode = [:]
    for storage in storages where editedLength[ObjectIdentifier(storage)] != storage.length {
      editedLength[ObjectIdentifier(storage)] = storage.length
      for window in NSApp.windows {
        window.undoManager?.removeAllActions(withTarget: storage)
        if let textView = window.firstResponder as? NSTextView,
          unsafe textView.textStorage === storage
        {
          textView.breakUndoCoalescing()
        }
      }
    }
  }
}
