#if os(iOS)
  import UIKit

  struct MobileSessionRows {
    nonisolated enum Section: Hashable {
      case session, usage, plan, viewers
      case files(String, footer: String?)
      case subagents, environment
      case other, lifecycle

      var title: String? {
        switch self {
        case .session: String(localized: "Session")
        case .usage: String(localized: "Usage")
        case .plan: String(localized: "Plan")
        case .viewers: String(localized: "Viewers")
        case .files: String(localized: "Changed Files")
        case .subagents: String(localized: "Subagents")
        case .environment: String(localized: "Environment")
        case .other: String(localized: "Other")
        case .lifecycle: nil
        }
      }
    }

    nonisolated enum ID: Hashable {
      case fact(String)
      case tokens, progress, cost
      case model(Int)
      case todo(String)
      case viewer(String)
      case file(String, Int)
      case summary(String)
      case child(String)
      case resource(String)
      case detail(parent: String, id: MobileToolDetailSection.ID)
      case history
      case activity(String)
      case activityDetail(parent: String, id: MobileToolDetailSection.ID)
    }

    enum Content: Equatable {
      case fact(SessionInspectorFact)
      case progress(Double, String)
      case label(String, String)
      case model(String)
      case todo(SectionReading.Todo)
      case viewer(SectionReading.Viewer)
      case file(SectionReading.ChangedFile)
      case summary(String)
      case child(EventSection, enabled: Bool)
      case resource(SessionInspectorResource, expanded: Bool)
      case detail(MobileToolDetailSection.Item)
      case history(Int, expanded: Bool)

      var selectable: Bool {
        switch self {
        case .child(_, let enabled): enabled
        case .resource(let resource, _): !resource.section.details.isEmpty
        case .history: true
        default: false
        }
      }
    }

    var snapshot = NSDiffableDataSourceSnapshot<Section, ID>()
    private(set) var content: [ID: Content] = [:]

    init(_ sections: SessionInspectorSections, expanded: Set<ID>, canOpen: Bool) {
      snapshot.appendSections([.session])
      for fact in sections.facts { append(.fact(fact.id), .fact(fact)) }
      if let usage = sections.usage { appendUsage(usage) }
      if !sections.todos.isEmpty {
        snapshot.appendSections([.plan])
        for todo in sections.todos { append(.todo(todo.id), .todo(todo)) }
      }
      if !sections.viewers.isEmpty {
        snapshot.appendSections([.viewers])
        for viewer in sections.viewers { append(.viewer(viewer.id), .viewer(viewer)) }
      }
      for section in sections.files { appendFiles(section) }
      if !sections.children.isEmpty {
        snapshot.appendSections([.subagents])
        for child in sections.children {
          append(.child(child.id), .child(child, enabled: canOpen && child.sessionId != nil))
        }
      }
      appendResources(sections.environment, in: .environment, expanded: expanded)
      appendResources(sections.others, in: .other, expanded: expanded)
      if !sections.lifecycle.isEmpty {
        appendLifecycle(sections.lifecycle, expanded: expanded)
      }
    }

    private mutating func appendFiles(_ section: EventSection) {
      let files = SectionReading.changedFiles(section)
      snapshot.appendSections([.files(section.id, footer: files.isEmpty ? nil : section.summary)])
      if files.isEmpty { append(.summary(section.id), .summary(section.summary)) }
      let ids = files.indices.map { ID.file(section.id, $0) }
      snapshot.appendItems(ids)
      for (id, file) in zip(ids, files) { content[id] = .file(file) }
    }

    private mutating func appendLifecycle(_ rows: [Row], expanded: Set<ID>) {
      snapshot.appendSections([.lifecycle])
      append(.history, .history(rows.count, expanded: expanded.contains(.history)))
      guard expanded.contains(.history) else { return }
      var items: [ID] = []
      for row in rows.reversed() {
        let id = ID.activity(row.id)
        let resource = SessionInspectorResource(activity: row, expanded: expanded.contains(id))
        addResource(resource, id: id, expanded: expanded, to: &items)
      }
      snapshot.appendItems(items)
    }

    private mutating func append(_ id: ID, _ item: Content) {
      snapshot.appendItems([id])
      content[id] = item
    }

    private mutating func appendUsage(_ usage: SectionReading.Usage) {
      snapshot.appendSections([.usage])
      if let fraction = usage.fraction {
        append(.progress, .progress(fraction, usage.contextLabel))
      } else if let tokens = usage.contextTokens {
        append(.tokens, .label(String(localized: "Context tokens"), tokens.formatted()))
      }
      if let cost = usage.costLabel { append(.cost, .label(String(localized: "Cost"), cost)) }
      for (index, line) in usage.byModel.enumerated() { append(.model(index), .model(line)) }
    }

    private mutating func appendResources(
      _ resources: [EventSection], in section: Section, expanded: Set<ID>
    ) {
      guard !resources.isEmpty else { return }
      snapshot.appendSections([section])
      var items: [ID] = []
      for resource in resources {
        addResource(
          SessionInspectorResource(resource), id: .resource(resource.id), expanded: expanded,
          to: &items)
      }
      snapshot.appendItems(items)
    }

    private mutating func addResource(
      _ resource: SessionInspectorResource, id: ID, expanded: Set<ID>, to items: inout [ID]
    ) {
      let section = resource.section
      let visible = expanded.contains(id) && !section.details.isEmpty
      items.append(id)
      content[id] = .resource(resource, expanded: visible)
      guard visible else { return }
      MobileToolDetailSection.Item.forEach(section.details, row: section.id) { detail, item in
        let key: ID =
          resource.activitySymbol == nil
          ? .detail(parent: section.id, id: detail)
          : .activityDetail(parent: section.id, id: detail)
        items.append(key)
        content[key] = .detail(item)
      }
    }
  }
#endif
