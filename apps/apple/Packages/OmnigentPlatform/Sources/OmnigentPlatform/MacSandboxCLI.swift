#if os(macOS)
  public import Foundation

  /// Only a locally configured provider can select the Mac's sandbox executable.
  public nonisolated enum MacSandboxCLI {
    /// The standalone app can use the provider's CLI from a standard installation directory.
    public static let executable: URL? = {
      let key = "OmnigentSandboxProvider"
      guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil,
        let provider = UserDefaults.standard.string(forKey: key)
          ?? (Bundle.main.object(forInfoDictionaryKey: key) as? String),
        provider.first?.isLetter == true,
        provider.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
      else { return nil }
      return ["/usr/local/bin", "/opt/homebrew/bin"]
        .map { URL(filePath: $0).appending(path: provider) }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    /// The status response groups machine attributes under the local provider's name.
    public static func decodeStatus<Status: Decodable>(
      _ type: Status.Type, from data: Data, executable: URL
    ) throws -> Status {
      let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      guard let machine = response?[executable.lastPathComponent] as? [String: Any] else {
        throw DecodingError.dataCorrupted(
          .init(codingPath: [], debugDescription: "Missing sandbox status for the local provider."))
      }
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return try decoder.decode(type, from: JSONSerialization.data(withJSONObject: machine))
    }
  }
#endif
