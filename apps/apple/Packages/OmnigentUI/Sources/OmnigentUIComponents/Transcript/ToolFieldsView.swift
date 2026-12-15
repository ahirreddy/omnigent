import CoreFoundation
import Foundation

/// A tool call's input or result as the web's Fields view shows it: a JSON object's keys
/// beside their values, short text inline, anything else as code.
nonisolated enum ToolFieldValue: Hashable, Sendable {
  /// Text, a number or a flag, as written.
  case scalar(String)
  /// `null`.
  case empty
  /// An object's fields, in order.
  case fields([ToolField])
  /// Anything else (a list, a deep object), as two-space JSON.
  case code(String)

  /// The longest JSON the fields show; longer output stays code, as the web's preview limit.
  static let fieldLimit = 4_000

  /// `text` as fields when it is a JSON object that fits, else none.
  static func fields(json text: String) -> [ToolField] {
    guard text.count <= fieldLimit, let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
      case .fields(let fields) = value(object, depth: 0)
    else { return [] }
    return fields
  }

  static func value(_ object: Any, depth: Int) -> Self {
    switch object {
    case is NSNull: return .empty
    case let text as String: return .scalar(text)
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber:
      let isFlag = CFGetTypeID(number) == CFBooleanGetTypeID()
      return .scalar(isFlag ? (number.boolValue ? "true" : "false") : number.stringValue)
    case let dictionary as [String: Any] where depth < 2:
      // JSONSerialization drops key order; sorted keys read the same every time.
      return .fields(
        dictionary.keys.sorted().map { key in
          ToolField(key: key, value: value(dictionary[key] as Any, depth: depth + 1))
        })
    // swiftlint:disable:next legacy_objc_type
    case let list as [Any] where list.allSatisfy({ $0 is String || $0 is NSNumber }):
      return .scalar(list.map { "\(value($0, depth: depth + 1).text)" }.joined(separator: ", "))
    default:
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
      return .code(data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(object)")
    }
  }

  /// The value as one line of text.
  var text: String {
    switch self {
    case .scalar(let text), .code(let text): text
    case .empty: "null"
    case .fields(let fields): fields.map { "\($0.key): \($0.value.text)" }.joined(separator: ", ")
    }
  }
}

/// One labeled value.
nonisolated struct ToolField: Hashable, Sendable, Identifiable {
  let key: String
  let value: ToolFieldValue
  var id: String { key }
}

/// How the Fields tab presents a result, keeping the original bytes for code and copying.
nonisolated enum ToolFieldOutput: Equatable {
  case grid([ToolField])
  case empty
  case text(String)
  case code(String)

  init(_ output: String) {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let fields = ToolFieldValue.fields(json: trimmed)
    if !fields.isEmpty {
      self = .grid(fields)
    } else if trimmed.isEmpty {
      self = .empty
    } else if !trimmed.contains("\n"), trimmed.count <= 200 {
      self = .text(trimmed)
    } else {
      self = .code(output)
    }
  }
}
