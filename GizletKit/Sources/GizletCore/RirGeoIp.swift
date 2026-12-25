import Darwin
import Foundation
import zlib

/// Offline IP-to-region lookup backed by the embedded RIR allocation table (`rir-geoip.bin`),
/// matching gizlet/os `launcher/src/rir_geoip.rs` (`GZIR` v1).
public enum RirGeoIp {
    private static let formatVersion: UInt8 = 1
    private static let maxUncompressedBytes = 16 * 1024 * 1024

    internal struct Table: Sendable {
        let snapshotDate: UInt32
        let countries: [String]
        let v4Start: [UInt32]
        let v4End: [UInt32]
        let v4Cc: [UInt8]
        let v6Start: [UInt64]
        let v6End: [UInt64]
        let v6Cc: [UInt8]
    }

    internal static let embedded: Table = {
        guard let url = resourceURL(),
              let compressed = try? Data(contentsOf: url),
              let decoded = decodeTable(compressed)
        else {
            fatalError("Embedded rir-geoip.bin is missing or invalid")
        }
        return decoded
    }()

    /// Resolves `rir-geoip.bin` from `Contents/Resources/GizletKit_GizletCore.bundle` first
    /// (supporting both Xcode archives and `scripts/dev-app.sh` bundles cleanly under codesign),
    /// then falls back to SwiftPM's `Bundle.module` for `swift test` and bare executables.
    private static func resourceURL() -> URL? {
        if let resDir = Bundle.main.resourceURL {
            let bundled = resDir.appendingPathComponent("GizletKit_GizletCore.bundle")
            if let url = Bundle(url: bundled)?.url(forResource: "rir-geoip", withExtension: "bin") {
                return url
            }
        }
        return Bundle.module.url(forResource: "rir-geoip", withExtension: "bin")
    }

    /// Returns the YYYYMMDD snapshot date recorded in the embedded RIR table header.
    public static var snapshotDate: UInt32 { embedded.snapshotDate }

    /// Returns the 2-letter lowercase ISO territory code for a public IPv4 or IPv6 address,
    /// or `nil` when the IP is private, reserved, invalid, or unallocated in the RIR table.
    public static func lookup(_ ipString: String) -> String? {
        let trimmed = ipString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }

        var v4 = in_addr()
        if trimmed.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return lookupV4(UInt32(bigEndian: v4.s_addr))
        }

        var v6 = in6_addr()
        if trimmed.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            if let mappedV4 = ipv4MappedAddress(from: bytes) {
                return lookupV4(mappedV4)
            }
            var hi: UInt64 = 0
            for i in 0..<8 {
                hi = (hi << 8) | UInt64(bytes[i])
            }
            return lookupV6(hi)
        }

        return nil
    }

    private static func ipv4MappedAddress(from v6Bytes: [UInt8]) -> UInt32? {
        guard v6Bytes.count == 16 else { return nil }
        for i in 0..<10 where v6Bytes[i] != 0 { return nil }
        guard v6Bytes[10] == 0xff, v6Bytes[11] == 0xff else { return nil }
        return (UInt32(v6Bytes[12]) << 24)
            | (UInt32(v6Bytes[13]) << 16)
            | (UInt32(v6Bytes[14]) << 8)
            | UInt32(v6Bytes[15])
    }

    private static func lookupV4(_ addr: UInt32) -> String? {
        let table = embedded
        let idx = upperBound(table.v4Start, value: addr)
        guard idx > 0 else { return nil }
        let i = idx - 1
        return addr <= table.v4End[i] ? table.countries[Int(table.v4Cc[i])] : nil
    }

    private static func lookupV6(_ addrHi: UInt64) -> String? {
        let table = embedded
        let idx = upperBound(table.v6Start, value: addrHi)
        guard idx > 0 else { return nil }
        let i = idx - 1
        return addrHi <= table.v6End[i] ? table.countries[Int(table.v6Cc[i])] : nil
    }

    private static func upperBound<T: Comparable>(_ starts: [T], value: T) -> Int {
        var lo = 0
        var hi = starts.count
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            if starts[mid] <= value {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private static func zlibDecompress(_ compressed: Data) -> Data? {
        guard !compressed.isEmpty else { return nil }
        var stream = z_stream()
        let initStatus = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 65_536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok = compressed.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(rawBuffer.count)

            while true {
                let produced: Int = chunk.withUnsafeMutableBytes { outBuf in
                    guard let outBase = outBuf.bindMemory(to: Bytef.self).baseAddress else { return -1 }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    let count = chunkSize - Int(stream.avail_out)
                    if status == Z_STREAM_END {
                        return count | (1 << 30)
                    } else if status == Z_OK {
                        return count
                    } else {
                        return -1
                    }
                }
                if produced < 0 { return false }
                let finished = (produced & (1 << 30)) != 0
                let count = produced & ~(1 << 30)
                if output.count + count > maxUncompressedBytes { return false }
                if count > 0 {
                    output.append(contentsOf: chunk[0..<count])
                }
                if finished {
                    return stream.avail_in == 0
                }
                if count == 0 && stream.avail_in == 0 {
                    return false
                }
            }
        }
        return ok ? output : nil
    }

    internal static func decodeTable(_ compressed: Data) -> Table? {
        guard let raw = zlibDecompress(compressed) else { return nil }
        let bytes = [UInt8](raw)
        var cursor = Cursor(bytes: bytes)

        guard let magic = cursor.readBytes(4), magic == [0x47, 0x5a, 0x49, 0x52] else { return nil } // "GZIR"
        guard cursor.readU8() == formatVersion else { return nil }
        guard let snapshotDate = cursor.readU32LE() else { return nil }
        guard let ccCountU16 = cursor.readU16LE(), ccCountU16 >= 1, ccCountU16 <= 255 else { return nil }
        let ccCount = Int(ccCountU16)

        guard let ccRaw = cursor.readBytes(ccCount * 2) else { return nil }
        var countries: [String] = []
        countries.reserveCapacity(ccCount)
        for i in 0..<ccCount {
            let b0 = ccRaw[i * 2]
            let b1 = ccRaw[i * 2 + 1]
            guard (97...122).contains(b0), (97...122).contains(b1) else { return nil }
            countries.append(String(bytes: [b0, b1], encoding: .ascii)!)
        }

        guard let v4CountU32 = cursor.readU32LE(), let v6CountU32 = cursor.readU32LE() else { return nil }
        let v4Count = Int(v4CountU32)
        let v6Count = Int(v6CountU32)

        var v4Start: [UInt32] = []
        var v4End: [UInt32] = []
        var v4Cc: [UInt8] = []
        v4Start.reserveCapacity(v4Count)
        v4End.reserveCapacity(v4Count)
        v4Cc.reserveCapacity(v4Count)
        var prev4: UInt64 = 0
        for _ in 0..<v4Count {
            guard let gap = cursor.readUVarint64(),
                  let span = cursor.readUVarint64(),
                  let cc = cursor.readU8(),
                  Int(cc) < ccCount
            else { return nil }
            let (start, o1) = prev4.addingReportingOverflow(gap)
            if o1 { return nil }
            let (end, o2) = start.addingReportingOverflow(span)
            if o2 || end > UInt64(UInt32.max) { return nil }
            v4Start.append(UInt32(start))
            v4End.append(UInt32(end))
            v4Cc.append(cc)
            prev4 = end + 1
        }

        var v6Start: [UInt64] = []
        var v6End: [UInt64] = []
        var v6Cc: [UInt8] = []
        v6Start.reserveCapacity(v6Count)
        v6End.reserveCapacity(v6Count)
        v6Cc.reserveCapacity(v6Count)
        var prev6: UInt64 = 0
        var prev6Exhausted = false
        for _ in 0..<v6Count {
            guard !prev6Exhausted,
                  let gap = cursor.readUVarint64(),
                  let span = cursor.readUVarint64(),
                  let cc = cursor.readU8(),
                  Int(cc) < ccCount
            else { return nil }
            let (start, o1) = prev6.addingReportingOverflow(gap)
            if o1 { return nil }
            let (end, o2) = start.addingReportingOverflow(span)
            if o2 { return nil }
            v6Start.append(start)
            v6End.append(end)
            v6Cc.append(cc)
            let (next, o3) = end.addingReportingOverflow(1)
            prev6 = next
            prev6Exhausted = o3
        }

        guard cursor.pos == bytes.count else { return nil }
        return Table(
            snapshotDate: snapshotDate,
            countries: countries,
            v4Start: v4Start,
            v4End: v4End,
            v4Cc: v4Cc,
            v6Start: v6Start,
            v6End: v6End,
            v6Cc: v6Cc
        )
    }

    private struct Cursor {
        let bytes: [UInt8]
        var pos: Int = 0

        mutating func readBytes(_ count: Int) -> [UInt8]? {
            guard count >= 0, pos <= bytes.count - count else { return nil }
            let slice = Array(bytes[pos..<(pos + count)])
            pos += count
            return slice
        }

        mutating func readU8() -> UInt8? {
            guard pos < bytes.count else { return nil }
            defer { pos += 1 }
            return bytes[pos]
        }

        mutating func readU16LE() -> UInt16? {
            guard pos <= bytes.count - 2 else { return nil }
            let value = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
            pos += 2
            return value
        }

        mutating func readU32LE() -> UInt32? {
            guard pos <= bytes.count - 4 else { return nil }
            let value = UInt32(bytes[pos])
                | (UInt32(bytes[pos + 1]) << 8)
                | (UInt32(bytes[pos + 2]) << 16)
                | (UInt32(bytes[pos + 3]) << 24)
            pos += 4
            return value
        }

        mutating func readUVarint64() -> UInt64? {
            var out: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard let byte = readU8() else { return nil }
                let low = UInt64(byte & 0x7f)
                if shift >= 64 || (shift == 63 && low > 1) { return nil }
                out |= low << shift
                if (byte & 0x80) == 0 { return out }
                shift += 7
            }
        }
    }
}
