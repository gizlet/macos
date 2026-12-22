import Foundation

/// Shared HTTP session and `User-Agent` configuration for official Gizlet requests on macOS.
public enum GizletHTTP {
    /// Client identifier sent in `X-Gizlet-Client`.
    public static let clientName = "macos"

    /// Standardized `User-Agent` for this macOS Launcher process, e.g.
    /// `GizletLauncher/0.5.0 (macOS 15.3; aarch64-apple-darwin)`.
    public static let userAgent: String = formatUserAgent(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
        osVersion: ProcessInfo.processInfo.operatingSystemVersion,
        target: Platform.current.primaryTarget
    )

    /// Default HTTP headers attached to `GizletHTTP.session`.
    public static let defaultHeaders: [String: String] = [
        "User-Agent": userAgent,
        "X-Gizlet-Client": clientName,
    ]

    /// Creates a `URLSessionConfiguration` with Gizlet's standardized `User-Agent` and `X-Gizlet-Client` headers.
    public static func configuration(base: URLSessionConfiguration = .default) -> URLSessionConfiguration {
        let configuration = base
        var headers = configuration.httpAdditionalHeaders ?? [:]
        headers["User-Agent"] = userAgent
        headers["X-Gizlet-Client"] = clientName
        configuration.httpAdditionalHeaders = headers
        return configuration
    }

    private static let redirectDelegate = GizletRedirectDelegate()

    /// Shared `URLSession` configured with Gizlet's standardized `User-Agent` and `X-Gizlet-Client`.
    public static let session: URLSession = URLSession(
        configuration: configuration(),
        delegate: redirectDelegate,
        delegateQueue: nil
    )

    /// Formats `GizletLauncher/<ver> (macOS <os_ver>; <target>)` with sanitized components.
    public static func formatUserAgent(
        version: String?,
        osVersion: OperatingSystemVersion,
        target: String
    ) -> String {
        let ver = sanitizeVersion(version)
        let os = osVersion.patchVersion > 0
            ? "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
            : "\(osVersion.majorVersion).\(osVersion.minorVersion)"
        let arch = sanitizeToken(target, fallback: "apple-darwin")
        return "GizletLauncher/\(ver) (macOS \(os); \(arch))"
    }

    private static func sanitizeVersion(_ raw: String?) -> String {
        guard let raw else { return "0.0.0" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        let cleaned = String(stripped.unicodeScalars.filter {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._+-".unicodeScalars.contains($0))
        }.prefix(48))
        return cleaned.isEmpty ? "0.0.0" : cleaned
    }

    private static func sanitizeToken(_ raw: String, fallback: String) -> String {
        let cleaned = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.filter {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
        }.prefix(48))
        return cleaned.isEmpty ? fallback : cleaned
    }
}
