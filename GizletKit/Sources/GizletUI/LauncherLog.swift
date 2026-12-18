import Foundation
import GizletCore
import Observation

@MainActor @Observable
final class LauncherLog {
    nonisolated static let defaultRetainedLimit = 128 * 1024
    nonisolated static let defaultCompactThreshold = 160 * 1024
    nonisolated static let maxEntryLength = 2048

    private let file: URL
    private let retainedLimit: Int
    private let compactThreshold: Int
    private var fileSize = 0

    private(set) var text = ""
    /// Increments on every append, compaction, or clear so views update only when needed.
    private(set) var revision: UInt64 = 0
    /// Increments on compaction or clear when the full text must replace any incremental view state.
    private(set) var resetCount: UInt64 = 0

    init(directory: URL, retainedLimit: Int = LauncherLog.defaultRetainedLimit, compactThreshold: Int = LauncherLog.defaultCompactThreshold) {
        self.file = directory.appendingPathComponent("launcher.log")
        self.retainedLimit = max(1, retainedLimit)
        self.compactThreshold = max(self.retainedLimit, compactThreshold)
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            if let length = try? handle.seekToEnd() {
                fileSize = Int(min(length, UInt64(Int.max)))
                let start = length > UInt64(self.retainedLimit) ? length - UInt64(self.retainedLimit) : 0
                try? handle.seek(toOffset: start)
                if let bytes = try? handle.read(upToCount: self.retainedLimit) {
                    let tail = String(decoding: bytes, as: UTF8.self)
                    text = start == 0 ? tail : Self.dropLeadingPartialLine(tail)
                }
            }
        }
    }

    func record(_ message: String, error: Error? = nil) {
        let base = Self.singleLine(message)
        let body = error.map { "\(base): \(Self.formatError($0))" } ?? base
        let entry = "\(Date.now.ISO8601Format()) \(String(body.prefix(Self.maxEntryLength)))\n"
        text.append(entry)
        fileSize += entry.utf8.count
        revision &+= 1
        do {
            if text.utf8.count > compactThreshold || fileSize > compactThreshold {
                text = Self.trimTail(text, to: retainedLimit)
                let data = Data(text.utf8)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                fileSize = data.count
                resetCount &+= 1
            } else {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let bytes = Data(entry.utf8)
                if FileManager.default.fileExists(atPath: file.path) {
                    let handle = try FileHandle(forWritingTo: file)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: bytes)
                } else {
                    try bytes.write(to: file, options: .atomic)
                }
            }
        } catch {
            return
        }
    }

    /// Removes persisted and in-memory logs without writing a placeholder entry.
    @discardableResult
    func clear() -> Bool {
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            do {
                try Data().write(to: file, options: .atomic)
            } catch {
                return false
            }
        }
        text = ""
        fileSize = 0
        revision &+= 1
        resetCount &+= 1
        return true
    }

    /// Formats an error as a compact, single-line English summary without raw NSError dictionary dumps.
    static func formatError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            return "URLError \(urlError.code.rawValue): \(singleLine(urlError.localizedDescription))"
        }
        if let apiError = error as? PublishAPIError {
            let prefix = apiError.status > 0 ? "HTTP \(apiError.status) " : ""
            let detail = singleLine(apiError.message)
            if detail.isEmpty || detail == apiError.code {
                return "\(prefix)\(apiError.code)"
            }
            return "\(prefix)\(apiError.code): \(detail)"
        }
        if let toolError = error as? CardToolError {
            let detail = singleLine(toolError.message)
            var extras: [String] = []
            if let needed = toolError.needed, let free = toolError.free {
                extras.append("needed=\(needed) free=\(free)")
            }
            if let offset = toolError.offset {
                extras.append("offset=\(offset)")
            }
            let suffix = extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))"
            if detail.isEmpty || detail == toolError.code {
                return "CardToolError \(toolError.code)\(suffix)"
            }
            return "CardToolError \(toolError.code): \(detail)\(suffix)"
        }
        if error is LocalizedError {
            let described = singleLine(Localizer(language: .english).describe(error))
            if !described.isEmpty { return described }
        }
        let ns = error as NSError
        var summary = "\(ns.domain) \(ns.code): \(singleLine(ns.localizedDescription))"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain != ns.domain || underlying.code != ns.code {
            summary += " (\(underlying.domain) \(underlying.code))"
        }
        return summary
    }

    /// Collapses newlines, tabs and runs of spaces into single spaces, trimming leading and trailing whitespace.
    static func singleLine(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == " " {
                if !out.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace {
                    out.append(" ")
                    pendingSpace = false
                }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func dropLeadingPartialLine(_ text: String) -> String {
        guard let newline = text.firstIndex(where: { $0.isNewline }) else { return text }
        let after = text.index(after: newline)
        return after < text.endIndex ? String(text[after...]) : text
    }

    private static func trimTail(_ text: String, to limit: Int) -> String {
        let utf8 = text.utf8
        guard utf8.count > limit else { return text }
        let tail = utf8.suffix(limit)
        if let newline = tail.firstIndex(of: 10) {
            let after = tail.index(after: newline)
            if after < tail.endIndex {
                return String(decoding: tail[after...], as: UTF8.self)
            }
        }
        return String(decoding: tail, as: UTF8.self)
    }
}
