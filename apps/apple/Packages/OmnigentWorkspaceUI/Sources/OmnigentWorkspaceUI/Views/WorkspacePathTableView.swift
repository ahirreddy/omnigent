#if os(macOS)
  import AppKit

  class WorkspacePathTableView: NSTableView {
    var pathMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
      let index = row(at: convert(event.locationInWindow, from: nil))
      return pathMenu?(index)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let button = responder as? NSButton, button.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }
#endif
