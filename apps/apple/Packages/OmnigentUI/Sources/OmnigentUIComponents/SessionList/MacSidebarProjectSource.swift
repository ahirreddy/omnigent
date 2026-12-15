#if os(macOS)
  import Foundation

  @MainActor final class MacSidebarProjectRow {
    struct Closed: Equatable {
      let id: String
      let composes: Bool
      let opensBoard: Bool
      let selected: Bool
    }
    let closed: Closed?
    let source: () -> SidebarProjectSource

    init(closed: Closed?, source: @escaping () -> SidebarProjectSource) {
      self.closed = closed
      self.source = source
    }
  }
#endif
