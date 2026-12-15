#if os(macOS)
  import AppKit

  struct MacInspectorResourceList {
    let sections: [SessionInspectorResource]
    let expanded: Set<String>
    let font: NSFont

    enum Block {
      case headers(String?, [MacInspectorResourceHeader])
      case details(EventSection)
    }

    /// A header keeps its native button when it opens. Only the rows after it move below its detail view.
    var blocks: [Block] {
      var result: [Block] = []
      var headers: [MacInspectorResourceHeader] = []
      var previous: String?
      for resource in sections {
        let section = resource.section
        let open = !section.details.isEmpty && expanded.contains(section.id)
        headers.append(
          .init(
            id: section.id, title: section.title, summary: section.summary,
            action: section.details.isEmpty ? .none : .disclosure(expanded: open), font: font,
            activitySymbol: resource.activitySymbol))
        if open {
          result.append(.headers(previous, headers))
          result.append(.details(section))
          headers = []
          previous = section.id
        }
      }
      if !headers.isEmpty { result.append(.headers(previous, headers)) }
      return result
    }
  }

  struct MacInspectorResourceHeader: Equatable {
    let id: String
    let title: String
    let summary: String
    enum Action: Equatable {
      case none
      case disclosure(expanded: Bool)
      case session(destination: String?, enabled: Bool)

      var hasButton: Bool { self != .none }

      var isEnabled: Bool {
        switch self {
        case .none: false
        case .disclosure: true
        case .session(_, let enabled): enabled
        }
      }
    }
    let action: Action
    var font = MacInspectorResourceGeometry.font
    var activitySymbol: String?
  }
#endif
