import Foundation
import Observation

@MainActor @Observable
final class LauncherLog {
    private let file: URL
    private let limit = 128 * 1024
    private(set) var text = ""

    init(directory: URL) {
        file = directory.appendingPathComponent("launcher.log")
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            if let length = try? handle.seekToEnd() {
                let start = length > UInt64(limit) ? length - UInt64(limit) : 0
                try? handle.seek(toOffset: start)
                if let bytes = try? handle.read(upToCount: limit) {
                    let tail = String(decoding: bytes, as: UTF8.self)
                    text = start == 0 ? tail : String(tail.drop(while: { !$0.isNewline }).dropFirst())
                }
            }
        }
    }

    func record(_ message: String, error: Error? = nil) {
        let detail = error.map { ": \(String(describing: $0))" } ?? ""
        let entry = "\(Date.now.ISO8601Format()) \(String((message + detail).prefix(2048)))\n"
        text.append(entry)
        do {
            if text.utf8.count > limit {
                let tail = text.utf8.suffix(limit)
                text = String(decoding: tail.drop(while: { $0 != 10 }).dropFirst(), as: UTF8.self)
                try Data(text.utf8).write(to: file, options: .atomic)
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
}
