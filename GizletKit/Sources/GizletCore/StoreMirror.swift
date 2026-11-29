import Foundation

public struct StoreMirror {
    public static let officialDomain = "gizlet.io"
    private let file: URL

    public init(root: DataRoot) {
        file = root.device.appendingPathComponent("store/mirror")
    }

    public static func domain(_ input: String) -> String? {
        let domain = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if domain.isEmpty { return officialDomain }
        guard domain.utf8.count <= 253,
              domain.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil,
              domain.split(separator: ".").last?.utf8.contains(where: { (97...122).contains($0) }) == true
        else { return nil }
        return domain
    }

    public func client(platform: Platform) -> StoreClient {
        if let saved = try? String(contentsOf: file, encoding: .utf8), let domain = Self.domain(saved) {
            return StoreClient(api: URL(string: "https://\(domain)/api")!, platform: platform)
        }
        var client = StoreClient.standard()
        client.platform = platform
        return client
    }

    public func save(_ domain: String) throws {
        guard let domain = Self.domain(domain) else { throw URLError(.badURL) }
        try FileManager.default.ensureDirectory(file.deletingLastPathComponent())
        try domain.write(to: file, atomically: true, encoding: .utf8)
    }
}
