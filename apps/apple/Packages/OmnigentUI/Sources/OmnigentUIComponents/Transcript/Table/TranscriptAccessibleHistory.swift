#if os(macOS)
  /// The table's historical accessibility children. Only mounted cells contribute native controls.
  /// A stand-in's label is formatted when requested and retained for its row's current version.
  struct TranscriptAccessibleHistory<Element> {
    private var order: [String] = []
    private var byID: [String: Element] = [:]
    private var proxies: [Element?] = []
    private var labels: [String: (version: Int, text: String?)] = [:]

    mutating func children(
      ids: [String], mounted: [Int: [Element]], makeProxy: (String) -> Element
    ) -> [Element] {
      if ids != order {
        var retained: [String: Element] = [:]
        retained.reserveCapacity(ids.count)
        proxies = ids.map { id in
          guard id != TranscriptTableRow.headerID, id != TranscriptTableRow.footerID else {
            return nil
          }
          let child = byID[id] ?? makeProxy(id)
          retained[id] = child
          return child
        }
        byID = retained
        order = ids
      }
      var children: [Element] = []
      children.reserveCapacity(ids.count)
      for index in proxies.indices {
        if let controls = mounted[index] {
          children.append(contentsOf: controls)
        } else if let child = proxies[index] {
          children.append(child)
        }
      }
      return children
    }

    mutating func label(for id: String, version: Int, read: () -> String?) -> String? {
      if let previous = labels[id], previous.version == version { return previous.text }
      let text = read()
      labels[id] = (version, text)
      return text
    }

    /// A later insertion can reuse a removed ID with version zero.
    mutating func removed(_ id: String) {
      labels[id] = nil
    }
  }
#endif
