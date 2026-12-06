import Foundation

/// What files and folders take on a card: regular files in 4 KiB blocks, a
/// block per folder; links and special files are left out, as copies skip them.
public func hostBytes(_ urls: [URL]) -> UInt64 {
    var total: UInt64 = 0
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
    func add(_ values: URLResourceValues) {
        if values.isRegularFile == true {
            total += roundUpToBlock(UInt64(values.fileSize ?? 0))
        } else if values.isDirectory == true {
            total += 4096
        }
    }
    for url in urls {
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
        add(values)
        guard values.isDirectory == true else { continue }
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [])
        while let item = walker?.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
            add(values)
        }
    }
    return total
}

/// `name` in `directory`, or `name (2).ext`, `name (3).ext`… when it is taken.
public func availableName(_ name: String, in directory: URL) -> URL {
    let first = directory.appendingPathComponent(name)
    guard FileManager.default.fileExists(atPath: first.path) else { return first }
    let ext = (name as NSString).pathExtension
    // A name that is only an extension (".profile") has none.
    let hasExtension = !ext.isEmpty && name.count > ext.count + 1
    let base = hasExtension ? (name as NSString).deletingPathExtension : name
    let suffix = hasExtension ? ".\(ext)" : ""
    var number = 2
    while true {
        let candidate = directory.appendingPathComponent("\(base) (\(number))\(suffix)")
        if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        number += 1
    }
}
