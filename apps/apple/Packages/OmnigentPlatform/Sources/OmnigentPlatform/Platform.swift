public import Foundation
public import QuartzCore
#if os(iOS)
  public import UIKit
#elseif os(macOS)
  public import AppKit
#endif
extension Sequence where Element == UInt8 {
  /// Lowercase two-digit hexadecimal representation of this byte sequence.
  public var lowerHexString: String {
    map { $0 < 16 ? "0\(String($0, radix: 16))" : String($0, radix: 16) }.joined()
  }
}
extension String {
  /// This string trimmed of surrounding whitespace and newlines, or `nil` when empty.
  public var trimmedNonEmpty: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
/// ProMotion frame-rate preferences for interactive display links.
public enum DisplayCadence {
  /// Prefers 120 Hz while allowing slower displays and power modes to reduce rate.
  public static var interactive: CAFrameRateRange { CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120) }
}
/// Errors reported by platform shims.
public enum PlatformError: Error, Equatable, CustomStringConvertible {
  case cannotOpenURL(URL)
  /// Human-readable error message.
  public var description: String {
    switch self {
    case .cannotOpenURL(let url): "The system could not open \(url.absoluteString)"
    }
  }
}
/// Cross-platform access to the general system pasteboard.
@MainActor
public enum Pasteboard {
  /// Replaces the pasteboard text with `string`.
  public static func copy(_ string: String) { _ = write(string) }
  /// Replaces the pasteboard text and returns whether the platform accepted it.
  public static func write(_ string: String) -> Bool {
    #if os(iOS)
      UIPasteboard.general.string = string
      return true
    #elseif os(macOS)
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(string, forType: .string)
    #endif
  }
  /// Current plain text on the pasteboard, if any.
  public static var string: String? {
    #if os(iOS)
      UIPasteboard.general.string
    #elseif os(macOS)
      NSPasteboard.general.string(forType: .string)
    #endif
  }
}
/// Application-level cross-platform notification constants.
public enum NativeApplication {
  /// Notification posted when the application becomes active.
  public static var didBecomeActiveNotification: Notification.Name {
    #if os(macOS)
      NSApplication.didBecomeActiveNotification
    #else
      UIApplication.didBecomeActiveNotification
    #endif
  }
}
/// Opens URLs using the system's default external handler.
@MainActor
public enum ExternalURLOpener {
  /// Opens `url` outside the app or throws ``PlatformError/cannotOpenURL(_:)``.
  public static func open(_ url: URL) async throws(PlatformError) {
    #if os(iOS)
      let opened = await UIApplication.shared.open(url)
    #elseif os(macOS)
      let opened = NSWorkspace.shared.open(url)
    #endif
    guard opened else { throw .cannotOpenURL(url) }
  }
  /// Opens `url` immediately and returns whether launch succeeded.
  @discardableResult
  public static func openImmediately(_ url: URL) -> Bool {
    #if os(macOS)
      return NSWorkspace.shared.open(url)
    #else
      UIApplication.shared.open(url)
      return true
    #endif
  }
}
extension NativeImage {
  /// Decodes raw image bytes and returns the image with its pixel dimensions.
  public static func decode(_ data: Data) -> (image: NativeImage, size: CGSize)? {
    #if os(macOS)
      guard let image = NSImage(data: data) else { return nil }
      return (image, image.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size)
    #else
      guard let image = UIImage(data: data) else { return nil }
      return (image, CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale))
    #endif
  }
}
#if os(macOS)
  /// Locates and decodes status output from a locally configured Mac sandbox provider CLI.
  public nonisolated enum MacSandboxCLI {
    /// Configured provider CLI executable in standard installation directories, if any.
    public static let executable: URL? = {
      let key = "OmnigentSandboxProvider"
      guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil,
        let provider = UserDefaults.standard.string(forKey: key) ?? (Bundle.main.object(forInfoDictionaryKey: key) as? String),
        provider.first?.isLetter == true,
        provider.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else { return nil }
      return ["/usr/local/bin", "/opt/homebrew/bin"]
        .map { URL(filePath: $0).appending(path: provider) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()
    /// Decodes provider-keyed machine status attributes from JSON `data`.
    public static func decodeStatus<Status: Decodable>(_ type: Status.Type, from data: Data, executable: URL) throws -> Status {
      let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      guard let machine = response?[executable.lastPathComponent] as? [String: Any] else {
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing sandbox status for the local provider."))
      }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return try decoder.decode(type, from: JSONSerialization.data(withJSONObject: machine))
    }
  }
#endif
