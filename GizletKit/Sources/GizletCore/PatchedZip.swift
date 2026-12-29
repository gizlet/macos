import CryptoKit
import Foundation
import zlib

/// Errors raised while inspecting or zero-copy patching a `.gzl` package.
public enum ZipPatchError: Error, Equatable, LocalizedError {
    case invalid(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): reason
        case .io(let reason): reason
        }
    }
}

/// Zero-copy client-side ZIP version patcher for `.gzl` packages.
///
/// Reads only EOCD, Central Directory, `manifest.json`, and `CHECKSUMS`. When `manifest.json`'s
/// `version` differs from `targetVersion`, builds a tiny tail buffer holding stored replacements
/// for `manifest.json` + `CHECKSUMS`, a rebuilt Central Directory, and EOCD, while referencing all
/// unchanged entries as coalesced `(offset, length)` byte ranges of the original file on disk.
/// Every unchanged entry's raw local header, compressed stream, optional data descriptor, Unix
/// permissions (`external`), and timestamps stay byte-for-byte identical.
///
/// Thread-safe for concurrent part reads via `read(offset:length:)`.
public struct PatchedZip: Sendable {
    public enum Segment: Equatable, Sendable {
        case file(offset: UInt64, length: UInt64)
        case tail(offset: Int, length: Int)
    }

    private static let eocdSig: UInt32 = 0x0605_4B50
    private static let centralSig: UInt32 = 0x0201_4B50
    private static let localSig: UInt32 = 0x0403_4B50
    private static let maxMetaBytes: UInt64 = 4 << 20
    private static let maxEntries = 20_000
    private static let maxCDBytes: UInt64 = 8 << 20

    public let url: URL
    public let size: UInt64
    public let sha256: String
    public let patched: Bool
    public let targetVersion: String
    public let segments: [Segment]
    private let tail: Data

    private struct RawEntry {
        var name: String
        var record: Data
        var madeBy: UInt16
        var flags: UInt16
        var method: UInt16
        var time: UInt16
        var date: UInt16
        var crc: UInt32
        var compressed: UInt32
        var size: UInt32
        var external: UInt32
        var offset: UInt32
    }

    /// Reads and validates root `asset.json` from a `.gzla` asset pack (Schema 1) without
    /// unpacking or scanning the whole file — reads only EOCD, Central Directory, and `asset.json`.
    public static func readAssetMeta(url: URL) throws -> AssetMetadata {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ZipPatchError.io("\(url.lastPathComponent): \(error.localizedDescription)")
        }
        defer { try? handle.close() }

        let parsed = try readDirectory(handle: handle, fileName: url.lastPathComponent)
        let metaIndices = parsed.entries.indices.filter { parsed.entries[$0].name == "asset.json" }
        guard metaIndices.count == 1 else {
            throw ZipPatchError.invalid("\(url.lastPathComponent): \(metaIndices.isEmpty ? "has no asset.json at its root" : "has asset.json twice")")
        }
        let raw = try readMetaEntry(handle: handle, entry: parsed.entries[metaIndices[0]], fileName: url.lastPathComponent)
        do {
            return try AssetMetadata.parse(raw)
        } catch let error as PackageError {
            throw ZipPatchError.invalid("\(url.lastPathComponent): \(error.detail)")
        }
    }

    private struct ParsedDirectory {
        var fileSize: UInt64
        var dirOffset: UInt64
        var entries: [RawEntry]
    }

    private static func readDirectory(handle: FileHandle, fileName: String) throws -> ParsedDirectory {
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipPatchError.invalid("\(fileName): not a ZIP archive") }

        let tailLen = Int(min(fileSize, 65_557))
        try handle.seek(toOffset: fileSize - UInt64(tailLen))
        let tailSlice = try handle.read(upToCount: tailLen) ?? Data()
        guard tailSlice.count == tailLen else { throw ZipPatchError.invalid("\(fileName): not a ZIP archive") }

        var eocdPos = -1
        for i in stride(from: tailSlice.count - 22, through: 0, by: -1) {
            if tailSlice.u32(i) == eocdSig && i + 22 + Int(tailSlice.u16(i + 20)) == tailSlice.count {
                eocdPos = i
                break
            }
        }
        guard eocdPos >= 0 else { throw ZipPatchError.invalid("\(fileName): not a ZIP archive") }

        let disk = tailSlice.u16(eocdPos + 4)
        let cdDisk = tailSlice.u16(eocdPos + 6)
        let countDisk = tailSlice.u16(eocdPos + 8)
        let count = tailSlice.u16(eocdPos + 10)
        let dirSize = UInt64(tailSlice.u32(eocdPos + 12))
        let dirOffset = UInt64(tailSlice.u32(eocdPos + 16))

        guard disk == 0, cdDisk == 0, countDisk == count else {
            throw ZipPatchError.invalid("\(fileName): spans several disks")
        }
        guard count != 0xFFFF, dirSize != 0xFFFF_FFFF, dirOffset != 0xFFFF_FFFF else {
            throw ZipPatchError.invalid("\(fileName): uses ZIP64, which is not supported")
        }
        let eocdAbs = fileSize - UInt64(tailLen) + UInt64(eocdPos)
        guard Int(count) <= maxEntries else {
            throw ZipPatchError.invalid("\(fileName): has more than \(maxEntries) files")
        }
        guard dirSize <= maxCDBytes, dirOffset + dirSize <= eocdAbs else {
            throw ZipPatchError.invalid("\(fileName): has a damaged central directory")
        }

        try handle.seek(toOffset: dirOffset)
        let cd = try handle.read(upToCount: Int(dirSize)) ?? Data()
        guard cd.count == Int(dirSize) else {
            throw ZipPatchError.invalid("\(fileName): has a damaged central directory")
        }

        var entries: [RawEntry] = []
        entries.reserveCapacity(Int(count))
        var pos = 0
        for _ in 0..<Int(count) {
            guard pos + 46 <= cd.count, cd.u32(pos) == centralSig else {
                throw ZipPatchError.invalid("\(fileName): has a damaged central directory")
            }
            let nameLen = Int(cd.u16(pos + 28))
            let extraLen = Int(cd.u16(pos + 30))
            let commentLen = Int(cd.u16(pos + 32))
            let end = pos + 46 + nameLen + extraLen + commentLen
            guard end <= cd.count else {
                throw ZipPatchError.invalid("\(fileName): has a damaged central directory")
            }
            let compressed = cd.u32(pos + 20)
            let uncompressed = cd.u32(pos + 24)
            let offset = cd.u32(pos + 42)
            guard compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else {
                throw ZipPatchError.invalid("\(fileName): uses ZIP64, which is not supported")
            }
            guard UInt64(offset) < dirOffset else {
                throw ZipPatchError.invalid("\(fileName): has a damaged central directory")
            }
            let nameBytes = cd.subdata(in: (pos + 46)..<(pos + 46 + nameLen))
            let name = String(decoding: nameBytes, as: UTF8.self)
            entries.append(RawEntry(
                name: name,
                record: cd.subdata(in: pos..<end),
                madeBy: cd.u16(pos + 4),
                flags: cd.u16(pos + 8),
                method: cd.u16(pos + 10),
                time: cd.u16(pos + 12),
                date: cd.u16(pos + 14),
                crc: cd.u32(pos + 16),
                compressed: compressed,
                size: uncompressed,
                external: cd.u32(pos + 38),
                offset: offset
            ))
            pos = end
        }
        return ParsedDirectory(fileSize: fileSize, dirOffset: dirOffset, entries: entries)
    }

    private static func formatManifestAsset(_ asset: ManifestAsset, schema: Int) throws -> [String: Any] {
        if schema == 4 {
            guard let size = asset.size, let sha = asset.sha256 else {
                throw ZipPatchError.invalid("Schema 4 asset \(asset.name) is missing size or sha256")
            }
            return ["name": asset.name, "mount": asset.mount, "size": size, "sha256": sha]
        }
        var dict: [String: Any] = [
            "name": asset.name,
            "kind": asset.kind.rawValue,
            "mount": asset.mount,
            "download": asset.download,
            "required": asset.required,
        ]
        if asset.generic {
            dict["generic"] = true
        }
        if let title = asset.title, !title.isEmpty {
            dict["title"] = title
        }
        if let titles = asset.titles, !titles.isEmpty {
            dict["titles"] = titles
        }
        if let detect = asset.detect, !detect.isEmpty {
            let encoded = try JSONEncoder.sorted.encode(detect)
            dict["detect"] = try JSONSerialization.jsonObject(with: encoded)
        }
        if asset.download {
            if let size = asset.size { dict["size"] = size }
            if let sha = asset.sha256 { dict["sha256"] = sha }
        }
        return dict
    }

    private static func canonicalJSON(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Opens `url`, stamps `targetVersion` (and Schema 4/5 `assets` when `resolvedAssets` is non-empty)
    /// into `manifest.json` + `CHECKSUMS` in one zero-copy pass when needed, and computes the final
    /// SHA-256 by streaming segments without copying the archive.
    public static func open(url: URL, targetVersion: String, resolvedAssets: [ManifestAsset]? = nil) throws -> PatchedZip {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ZipPatchError.io("\(url.lastPathComponent): \(error.localizedDescription)")
        }
        defer { try? handle.close() }

        let parsed = try readDirectory(handle: handle, fileName: url.lastPathComponent)
        let fileSize = parsed.fileSize
        let dirOffset = parsed.dirOffset
        let entries = parsed.entries

        let manifestIndices = entries.indices.filter { entries[$0].name == "manifest.json" }
        let checksumsIndices = entries.indices.filter { entries[$0].name == "CHECKSUMS" }
        guard manifestIndices.count == 1 else {
            throw ZipPatchError.invalid("\(url.lastPathComponent): \(manifestIndices.isEmpty ? "has no manifest.json at its root" : "has manifest.json twice")")
        }
        guard checksumsIndices.count == 1 else {
            throw ZipPatchError.invalid("\(url.lastPathComponent): \(checksumsIndices.isEmpty ? "has no CHECKSUMS at its root" : "has CHECKSUMS twice")")
        }
        let manifestIdx = manifestIndices[0]
        let checksumsIdx = checksumsIndices[0]

        let manifestRaw = try readMetaEntry(handle: handle, entry: entries[manifestIdx], fileName: url.lastPathComponent)
        guard var manifestObj = (try? JSONSerialization.jsonObject(with: manifestRaw)) as? [String: Any] else {
            throw ZipPatchError.invalid("\(url.lastPathComponent): has a manifest.json that is not a JSON object")
        }

        let desiredAssets = resolvedAssets ?? []
        var targetSchema: Int?
        var normalizedAssets: [[String: Any]]?
        if !desiredAssets.isEmpty {
            let existingSchema = (manifestObj["schema"] as? NSNumber).flatMap {
                CFGetTypeID($0) != CFBooleanGetTypeID() ? $0.intValue : nil
            }
            let existingAssets = manifestObj["assets"] as? [[String: Any]]
            let resolvedByName = Dictionary(uniqueKeysWithValues: desiredAssets.map { ($0.name, $0) })
            let isPartialHostedUpdate: Bool = {
                guard existingSchema == 5, let existingAssets, existingAssets.count > desiredAssets.count else { return false }
                let allDesiredAreHostedAndExist = desiredAssets.allSatisfy { asset in
                    asset.download && existingAssets.contains { e in
                        (e["name"] as? String) == asset.name && ((e["download"] as? Bool) ?? true)
                    }
                }
                let allExistingCoveredOrLocal = existingAssets.allSatisfy { e in
                    guard let name = e["name"] as? String else { return false }
                    return resolvedByName[name] != nil || (e["download"] as? Bool) == false
                }
                return allDesiredAreHostedAndExist && allExistingCoveredOrLocal
            }()
            if isPartialHostedUpdate, let existingAssets {
                targetSchema = 5
                normalizedAssets = try existingAssets.map { existing in
                    guard let name = existing["name"] as? String, let upd = resolvedByName[name] else {
                        return existing
                    }
                    var merged = existing
                    merged["name"] = upd.name
                    merged["mount"] = upd.mount
                    merged["download"] = true
                    if let size = upd.size { merged["size"] = size }
                    if let sha = upd.sha256 { merged["sha256"] = sha }
                    if let title = upd.title, !title.isEmpty { merged["title"] = title }
                    if let titles = upd.titles, !titles.isEmpty { merged["titles"] = titles }
                    if let detect = upd.detect, !detect.isEmpty {
                        let encoded = try JSONEncoder.sorted.encode(detect)
                        merged["detect"] = try JSONSerialization.jsonObject(with: encoded)
                    }
                    if merged["kind"] == nil { merged["kind"] = upd.kind.rawValue }
                    if merged["required"] == nil { merged["required"] = upd.required }
                    return merged
                }
            } else {
                let schema = desiredAssets.contains(where: \.usesSchema5) ? 5 : 4
                targetSchema = schema
                normalizedAssets = try desiredAssets.map { try formatManifestAsset($0, schema: schema) }
            }
        }

        let versionMatches = (manifestObj["version"] as? String) == targetVersion
        let schemaMatches: Bool = {
            guard let targetSchema, let normalizedAssets else { return true }
            let schemaOK = (manifestObj["schema"] as? NSNumber).map {
                CFGetTypeID($0) != CFBooleanGetTypeID() && $0.intValue == targetSchema
            } ?? false
            let kindOK = (manifestObj["kind"] as? String).map { !$0.isEmpty } ?? false
            guard schemaOK && kindOK, let existingAssets = manifestObj["assets"] else { return false }
            return canonicalJSON(existingAssets) == canonicalJSON(normalizedAssets)
        }()

        let segments: [Segment]
        let tailBuf: Data
        let totalSize: UInt64
        let patched: Bool

        if versionMatches && schemaMatches {
            segments = [.file(offset: 0, length: fileSize)]
            tailBuf = Data()
            totalSize = fileSize
            patched = false
        } else {
            manifestObj["version"] = targetVersion
            if let targetSchema, let normalizedAssets {
                manifestObj["schema"] = targetSchema
                if (manifestObj["kind"] as? String)?.isEmpty ?? true {
                    manifestObj["kind"] = "app"
                }
                manifestObj["assets"] = normalizedAssets
            }
            let jsonBytes = try JSONSerialization.data(withJSONObject: manifestObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            var manifestBytes = jsonBytes
            manifestBytes.append(0x0A) // '\n'
            let manifestSum = GizletCore.sha256(of: manifestBytes)

            let checksumsRaw = try readMetaEntry(handle: handle, entry: entries[checksumsIdx], fileName: url.lastPathComponent)
            guard let checksumsText = String(data: checksumsRaw, encoding: .utf8) else {
                throw ZipPatchError.invalid("\(url.lastPathComponent): has a CHECKSUMS that is not UTF-8")
            }
            let checksumsBytes = try rewriteChecksums(checksumsText, manifestSha256: manifestSum, fileName: url.lastPathComponent)

            let sortedIndices = entries.indices.sorted { entries[$0].offset < entries[$1].offset }
            var nextStart = [Int: UInt64](minimumCapacity: sortedIndices.count)
            for (rank, idx) in sortedIndices.enumerated() {
                let nxt = rank + 1 < sortedIndices.count ? UInt64(entries[sortedIndices[rank + 1]].offset) : dirOffset
                guard nxt > UInt64(entries[idx].offset) else {
                    throw ZipPatchError.invalid("\(url.lastPathComponent): has overlapping or duplicate entry offsets")
                }
                nextStart[idx] = nxt
            }

            var builtSegments: [Segment] = []
            func pushFileRange(_ off: UInt64, _ length: UInt64) {
                guard length > 0 else { return }
                if case .file(let prevOff, let prevLen) = builtSegments.last, prevOff + prevLen == off {
                    builtSegments[builtSegments.count - 1] = .file(offset: prevOff, length: prevLen + length)
                } else {
                    builtSegments.append(.file(offset: off, length: length))
                }
            }

            var outPos: UInt64 = 0
            if let first = sortedIndices.first, entries[first].offset > 0 {
                let prefix = UInt64(entries[first].offset)
                pushFileRange(0, prefix)
                outPos = prefix
            }

            var newOffset = [Int: UInt32](minimumCapacity: entries.count)
            for idx in sortedIndices where idx != manifestIdx && idx != checksumsIdx {
                let e = entries[idx]
                let spanLen = nextStart[idx]! - UInt64(e.offset)
                guard spanLen >= 30 else {
                    throw ZipPatchError.invalid("\(url.lastPathComponent): has a damaged entry for \(e.name)")
                }
                guard outPos <= UInt64(UInt32.max) else {
                    throw ZipPatchError.invalid("\(url.lastPathComponent): would need ZIP64, which is not supported")
                }
                newOffset[idx] = UInt32(outPos)
                pushFileRange(UInt64(e.offset), spanLen)
                outPos += spanLen
            }

            let manifestEntry = entries[manifestIdx]
            let checksumsEntry = entries[checksumsIdx]
            let (mLocal, mCentral) = buildStoredEntry(name: "manifest.json", data: manifestBytes, template: manifestEntry)
            let (cLocal, cCentral) = buildStoredEntry(name: "CHECKSUMS", data: checksumsBytes, template: checksumsEntry)

            guard outPos <= UInt64(UInt32.max) else {
                throw ZipPatchError.invalid("\(url.lastPathComponent): would need ZIP64, which is not supported")
            }
            let manifestOffset = UInt32(outPos)
            outPos += UInt64(mLocal.count)

            guard outPos <= UInt64(UInt32.max) else {
                throw ZipPatchError.invalid("\(url.lastPathComponent): would need ZIP64, which is not supported")
            }
            let checksumsOffset = UInt32(outPos)
            outPos += UInt64(cLocal.count)

            let dirStart = outPos
            var rebuiltCD = Data()
            for idx in entries.indices {
                if idx == manifestIdx {
                    rebuiltCD.append(mCentral(manifestOffset))
                } else if idx == checksumsIdx {
                    rebuiltCD.append(cCentral(checksumsOffset))
                } else {
                    var copy = entries[idx].record
                    let off = newOffset[idx]!
                    copy[copy.startIndex + 42] = UInt8(off & 0xFF)
                    copy[copy.startIndex + 43] = UInt8((off >> 8) & 0xFF)
                    copy[copy.startIndex + 44] = UInt8((off >> 16) & 0xFF)
                    copy[copy.startIndex + 45] = UInt8((off >> 24) & 0xFF)
                    rebuiltCD.append(copy)
                }
            }

            let newDirSize = UInt64(rebuiltCD.count)
            totalSize = dirStart + newDirSize + 22
            guard totalSize <= UInt64(UInt32.max) else {
                throw ZipPatchError.invalid("\(url.lastPathComponent): would need ZIP64, which is not supported")
            }

            var eocd = Data(capacity: 22)
            appendU32(eocdSig, to: &eocd)
            appendU16(0, to: &eocd)
            appendU16(0, to: &eocd)
            appendU16(UInt16(entries.count), to: &eocd)
            appendU16(UInt16(entries.count), to: &eocd)
            appendU32(UInt32(newDirSize), to: &eocd)
            appendU32(UInt32(dirStart), to: &eocd)
            appendU16(0, to: &eocd)

            var tail = Data(capacity: mLocal.count + cLocal.count + rebuiltCD.count + eocd.count)
            tail.append(mLocal)
            tail.append(cLocal)
            tail.append(rebuiltCD)
            tail.append(eocd)

            builtSegments.append(.tail(offset: 0, length: tail.count))
            segments = builtSegments
            tailBuf = tail
            patched = true
        }

        // Stream all segments once in 1 MiB chunks to compute the final SHA-256.
        var hasher = SHA256()
        for segment in segments {
            switch segment {
            case .file(let segOff, let segLen):
                try handle.seek(toOffset: segOff)
                var remaining = segLen
                while remaining > 0 {
                    let take = Int(min(remaining, 1 << 20))
                    let chunk = try handle.read(upToCount: take) ?? Data()
                    guard !chunk.isEmpty else {
                        throw ZipPatchError.io("\(url.lastPathComponent): file changed while hashing")
                    }
                    hasher.update(data: chunk)
                    remaining -= UInt64(chunk.count)
                }
            case .tail(let segOff, let segLen):
                hasher.update(data: tailBuf.subdata(in: segOff..<(segOff + segLen)))
            }
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return PatchedZip(url: url, size: totalSize, sha256: digest, patched: patched, targetVersion: targetVersion, segments: segments, tail: tailBuf)
    }

    /// Reads an arbitrary byte slice `[offset, offset + length)` from the virtual patched archive.
    /// Opens its own `FileHandle` for `.file` segments so concurrent workers can call `read` safely.
    public func read(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0, offset + UInt64(length) <= size else {
            throw ZipPatchError.io("\(url.lastPathComponent): requested range exceeds archive size")
        }
        if length == 0 { return Data() }
        var out = Data(capacity: length)
        let wantStart = offset
        let wantEnd = offset + UInt64(length)
        var cursor: UInt64 = 0
        var handle: FileHandle?
        defer { try? handle?.close() }

        for segment in segments {
            let segLen: UInt64
            switch segment {
            case .file(_, let len): segLen = len
            case .tail(_, let len): segLen = UInt64(len)
            }
            let segStart = cursor
            let segEnd = cursor + segLen
            cursor = segEnd
            if segEnd <= wantStart { continue }
            if segStart >= wantEnd { break }

            let takeStart = max(wantStart, segStart) - segStart
            let takeLen = Int(min(wantEnd, segEnd) - max(wantStart, segStart))
            switch segment {
            case .file(let fileOff, _):
                if handle == nil {
                    handle = try FileHandle(forReadingFrom: url)
                }
                try handle!.seek(toOffset: fileOff + takeStart)
                let chunk = try handle!.read(upToCount: takeLen) ?? Data()
                guard chunk.count == takeLen else {
                    throw PublishProjectError.fileChanged(url.lastPathComponent)
                }
                out.append(chunk)
            case .tail(let tailOff, _):
                let s = tailOff + Int(takeStart)
                out.append(tail.subdata(in: s..<(s + takeLen)))
            }
        }
        guard out.count == length else {
            throw PublishProjectError.fileChanged(url.lastPathComponent)
        }
        return out
    }

    private static func readMetaEntry(handle: FileHandle, entry: RawEntry, fileName: String) throws -> Data {
        guard entry.flags & 1 == 0 else {
            throw ZipPatchError.invalid("\(fileName): has an encrypted \(entry.name)")
        }
        guard UInt64(entry.compressed) <= maxMetaBytes, UInt64(entry.size) <= maxMetaBytes else {
            throw ZipPatchError.invalid("\(fileName): has a \(entry.name) too large to read")
        }
        try handle.seek(toOffset: UInt64(entry.offset))
        let lfh = try handle.read(upToCount: 30) ?? Data()
        guard lfh.count == 30, lfh.u32(0) == localSig else {
            throw ZipPatchError.invalid("\(fileName): has a damaged entry for \(entry.name)")
        }
        let dataOffset = UInt64(entry.offset) + 30 + UInt64(lfh.u16(26)) + UInt64(lfh.u16(28))
        try handle.seek(toOffset: dataOffset)
        let comp = try handle.read(upToCount: Int(entry.compressed)) ?? Data()
        guard comp.count == Int(entry.compressed) else {
            throw ZipPatchError.invalid("\(fileName): has a damaged entry for \(entry.name)")
        }
        let out: Data
        if entry.method == 0 {
            out = comp
        } else if entry.method == 8 {
            let inflater = try Inflater()
            var inflated = Data()
            try inflater.feed(comp, final: true) { piece in
                guard UInt64(inflated.count + piece.count) <= maxMetaBytes else {
                    throw ZipPatchError.invalid("\(fileName): \(entry.name) is too large")
                }
                inflated.append(contentsOf: piece)
            }
            out = inflated
        } else {
            throw ZipPatchError.invalid("\(fileName): compresses \(entry.name) with an unsupported method")
        }
        guard UInt32(out.count) == entry.size, ieeeCRC32(out) == entry.crc else {
            throw ZipPatchError.invalid("\(fileName): has a damaged \(entry.name)")
        }
        return out
    }

    private static func rewriteChecksums(_ text: String, manifestSha256: String, fileName: String) throws -> Data {
        // Split on raw UTF-8 LF (0x0A) so CRLF (`\r\n`, a single Swift Character grapheme cluster) splits cleanly.
        let lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var replaced = 0
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            let hasCR = line.hasSuffix("\r")
            let body = hasCR ? String(line.dropLast()) : line
            if body.count > 66 {
                let shaPart = body.prefix(64)
                let sepStart = body.index(body.startIndex, offsetBy: 64)
                let sepEnd = body.index(sepStart, offsetBy: 2)
                let sep = body[sepStart..<sepEnd]
                let path = body[sepEnd...]
                if shaPart.allSatisfy(\.isHexDigit) && (sep == "  " || sep == " *") && path == "manifest.json" {
                    replaced += 1
                    out.append("\(manifestSha256)\(sep)manifest.json\(hasCR ? "\r" : "")")
                    continue
                }
            }
            out.append(line)
        }
        guard replaced == 1 else {
            throw ZipPatchError.invalid("\(fileName): has a CHECKSUMS without exactly one line for manifest.json")
        }
        return Data(out.joined(separator: "\n").utf8)
    }

    private static func buildStoredEntry(name: String, data: Data, template: RawEntry) -> (Data, (UInt32) -> Data) {
        let nameBytes = Data(name.utf8)
        let crc = ieeeCRC32(data)
        var local = Data(capacity: 30 + nameBytes.count + data.count)
        appendU32(localSig, to: &local)
        appendU16(20, to: &local)
        appendU16(0, to: &local)
        appendU16(0, to: &local)
        appendU16(template.time, to: &local)
        appendU16(template.date, to: &local)
        appendU32(crc, to: &local)
        appendU32(UInt32(data.count), to: &local)
        appendU32(UInt32(data.count), to: &local)
        appendU16(UInt16(nameBytes.count), to: &local)
        appendU16(0, to: &local)
        local.append(nameBytes)
        local.append(data)

        let central: (UInt32) -> Data = { offset in
            var rec = Data(capacity: 46 + nameBytes.count)
            appendU32(centralSig, to: &rec)
            appendU16(template.madeBy, to: &rec)
            appendU16(20, to: &rec)
            appendU16(0, to: &rec)
            appendU16(0, to: &rec)
            appendU16(template.time, to: &rec)
            appendU16(template.date, to: &rec)
            appendU32(crc, to: &rec)
            appendU32(UInt32(data.count), to: &rec)
            appendU32(UInt32(data.count), to: &rec)
            appendU16(UInt16(nameBytes.count), to: &rec)
            appendU16(0, to: &rec)
            appendU16(0, to: &rec)
            appendU16(0, to: &rec)
            appendU16(0, to: &rec)
            appendU32(template.external, to: &rec)
            appendU32(offset, to: &rec)
            rec.append(nameBytes)
            return rec
        }
        return (local, central)
    }

    private static func ieeeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return UInt32(zlib.crc32(0, base, uInt(raw.count)))
        }
    }

    private static func appendU16(_ v: UInt16, to data: inout Data) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendU32(_ v: UInt32, to data: inout Data) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }
}
