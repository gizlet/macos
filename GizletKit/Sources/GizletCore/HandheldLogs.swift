import Foundation

/// Helpers for handheld remote log sources (`GET /api/logs`) and clear-history checkpoints.
public enum HandheldLogs {
    public static let allUnit = "*"
    public static let sessionUnit = "session"
    public static let powerUnit = "gizlet-power.service"
    public static let remoteUnit = "gizlet-remote.service"
    public static let aiUnit = "gizlet-ai.service"
    public static let defaultLines = 500

    /// The canonical `unit` query value: `*` when empty or whitespace.
    public static func normalizeUnit(_ unit: String?) -> String {
        let trimmed = unit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? allUnit : trimmed
    }

    /// The systemd unit name for a handheld background service.
    public static func serviceUnit(for program: HandheldProgram) -> String {
        if let unit = program.unit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            return unit
        }
        return "gizlet-service-\(program.id).service"
    }

    /// Default filename when saving logs for `unit`.
    public static func suggestedFilename(deviceName: String, unit: String) -> String {
        let normalized = normalizeUnit(unit)
        let suffix = switch normalized {
        case allUnit: "journal"
        case sessionUnit: "session"
        default: normalized.replacingOccurrences(of: "/", with: "-")
        }
        return "\(deviceName)-\(suffix).txt"
    }

    /// Returns only the lines in `current` that arrived after `clearedSnapshot`.
    /// Uses longest suffix-prefix overlap so sliding journal windows and repeated lines work cleanly,
    /// while treating a shorter snapshot (such as `/run/gizlet-session.log` truncating on restart) or
    /// a full rollover as fresh output.
    public static func afterCheckpoint(_ clearedSnapshot: String?, current: String) -> String {
        let curr = splitLines(current)
        guard let clearedSnapshot else { return curr.joined(separator: "\n") }
        let prev = splitLines(clearedSnapshot)
        if prev.isEmpty || curr.isEmpty { return curr.joined(separator: "\n") }
        if curr.count < prev.count { return curr.joined(separator: "\n") }

        let maxOverlap = min(prev.count, curr.count)
        for k in stride(from: maxOverlap, through: 1, by: -1) {
            let prevStart = prev.count - k
            var match = true
            for i in 0..<k where prev[prevStart + i] != curr[i] {
                match = false
                break
            }
            if match {
                return k == curr.count ? "" : curr[k...].joined(separator: "\n")
            }
        }
        return curr.joined(separator: "\n")
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.hasSuffix("\n") { normalized.removeLast() }
        guard !normalized.isEmpty else { return [] }
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}
