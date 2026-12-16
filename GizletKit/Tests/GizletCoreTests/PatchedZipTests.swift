import Foundation
@testable import GizletCore
import Testing
import zlib

@Suite struct PatchedZipTests {
    /// Reads the entire `PatchedZip` in small chunks of `chunkSize` bytes to exercise cross-segment reads.
    private func readAll(_ patched: PatchedZip, chunkSize: Int) throws -> Data {
        var out = Data()
        out.reserveCapacity(Int(patched.size))
        var offset: UInt64 = 0
        while offset < patched.size {
            let take = Int(min(UInt64(chunkSize), patched.size - offset))
            let chunk = try patched.read(offset: offset, length: take)
            #expect(chunk.count == take)
            out.append(chunk)
            offset += UInt64(chunk.count)
        }
        return out
    }

    /// Writes a custom ZIP containing an entry with a bit-3 data descriptor, custom timestamps, and Unix modes.
    private func makeZipWithDataDescriptor(manifest: String, executableData: Data) -> Data {
        let manifestData = Data(manifest.utf8)
        let sums = "\(sha256(of: manifestData))  manifest.json\n\(sha256(of: executableData))  bin/game\n"
        let sumsData = Data(sums.utf8)

        var out = Data()
        var cd = Data()
        func u16(_ v: UInt16, _ d: inout Data) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)]) }
        func u32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        func crc(_ d: Data) -> UInt32 { d.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) } }

        // Entry 1: deflated manifest.json (stored flags, no descriptor)
        let mComp = deflate(manifestData)
        let mCrc = crc(manifestData)
        let mName = Data("manifest.json".utf8)
        let mOffset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(8, &out); u16(0x1234, &out); u16(0x5678, &out)
        u32(mCrc, &out); u32(UInt32(mComp.count), &out); u32(UInt32(manifestData.count), &out)
        u16(UInt16(mName.count), &out); u16(0, &out); out.append(mName); out.append(mComp)
        u32(0x0201_4B50, &cd); u16(0x031E, &cd); u16(20, &cd); u16(0x0800, &cd); u16(8, &cd); u16(0x1234, &cd); u16(0x5678, &cd)
        u32(mCrc, &cd); u32(UInt32(mComp.count), &cd); u32(UInt32(manifestData.count), &cd)
        u16(UInt16(mName.count), &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd)
        u32(UInt32(0o100644) << 16, &cd); u32(mOffset, &cd); cd.append(mName)

        // Entry 2: deflated bin/game WITH bit-3 data descriptor, 0 in local header sizes/crc, Unix 0o100755, custom time/date
        let eComp = deflate(executableData)
        let eCrc = crc(executableData)
        let eName = Data("bin/game".utf8)
        let eOffset = UInt32(out.count)
        let eFlags: UInt16 = 0x0808 // UTF-8 + data descriptor
        u32(0x0403_4B50, &out); u16(20, &out); u16(eFlags, &out); u16(8, &out); u16(0x4321, &out); u16(0x5991, &out)
        u32(0, &out); u32(0, &out); u32(0, &out) // zeroes because bit 3 is set
        u16(UInt16(eName.count), &out); u16(0, &out); out.append(eName); out.append(eComp)
        // Data descriptor with signature 0x08074b50
        u32(0x0807_4B50, &out); u32(eCrc, &out); u32(UInt32(eComp.count), &out); u32(UInt32(executableData.count), &out)
        u32(0x0201_4B50, &cd); u16(0x031E, &cd); u16(20, &cd); u16(eFlags, &cd); u16(8, &cd); u16(0x4321, &cd); u16(0x5991, &cd)
        u32(eCrc, &cd); u32(UInt32(eComp.count), &cd); u32(UInt32(executableData.count), &cd)
        u16(UInt16(eName.count), &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd)
        u32(UInt32(0o100755) << 16, &cd); u32(eOffset, &cd); cd.append(eName)

        // Entry 3: deflated CHECKSUMS
        let cComp = deflate(sumsData)
        let cCrc = crc(sumsData)
        let cName = Data("CHECKSUMS".utf8)
        let cOffset = UInt32(out.count)
        u32(0x0403_4B50, &out); u16(20, &out); u16(0x0800, &out); u16(8, &out); u16(0x1111, &out); u16(0x2222, &out)
        u32(cCrc, &out); u32(UInt32(cComp.count), &out); u32(UInt32(sumsData.count), &out)
        u16(UInt16(cName.count), &out); u16(0, &out); out.append(cName); out.append(cComp)
        u32(0x0201_4B50, &cd); u16(0x031E, &cd); u16(20, &cd); u16(0x0800, &cd); u16(8, &cd); u16(0x1111, &cd); u16(0x2222, &cd)
        u32(cCrc, &cd); u32(UInt32(cComp.count), &cd); u32(UInt32(sumsData.count), &cd)
        u16(UInt16(cName.count), &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd); u16(0, &cd)
        u32(UInt32(0o100644) << 16, &cd); u32(cOffset, &cd); cd.append(cName)

        let cdOffset = UInt32(out.count)
        out.append(cd)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(3, &out); u16(3, &out)
        u32(UInt32(cd.count), &out); u32(cdOffset, &out); u16(0, &out)
        return out
    }

    @Test func patchesStoredAndDeflatedArchivesAndPreservesNonASCII() throws {
        for useDeflate in [false, true] {
            let dir = try temporaryDirectory()
            let original = makePackage(
                manifest: manifestJSON(id: "io.gizlet.snail", name: "火箭蜗牛 🚀", version: "0.1.0"),
                files: [
                    ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755),
                    ZipFile(name: "assets/data.bin", data: Data(repeating: 0xAB, count: 4096), mode: 0o100644),
                ],
                deflate: useDeflate
            )
            let src = try write(original, to: dir, name: "src-\(useDeflate).gzl")
            let patched = try PatchedZip.open(url: src, targetVersion: "0.2.0-dev.5")
            #expect(patched.patched)
            let bytes = try readAll(patched, chunkSize: 137)
            #expect(UInt64(bytes.count) == patched.size)
            #expect(sha256(of: bytes) == patched.sha256)

            let outURL = try write(bytes, to: dir, name: "out-\(useDeflate).gzl")
            let archive = try ZipArchive(url: outURL)
            let manifestEntry = try #require(archive.entry(named: "manifest.json"))
            let manifestData = try archive.read(manifestEntry, limit: 1 << 20)
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
            #expect(manifest.version == "0.2.0-dev.5")
            #expect(manifest.name == "火箭蜗牛 🚀")

            let binEntry = try #require(archive.entry(named: "bin/hello"))
            #expect(binEntry.isExecutable)
            #expect(try archive.read(binEntry, limit: 1 << 20) == helloScript)

            let sumsEntry = try #require(archive.entry(named: "CHECKSUMS"))
            let sumsText = try String(decoding: archive.read(sumsEntry, limit: 1 << 20), as: UTF8.self)
            #expect(sumsText.contains("\(sha256(of: manifestData))  manifest.json\n"))
            #expect(sumsText.contains("\(sha256(of: helloScript))  bin/hello\n"))
            #expect(sumsText.contains("\(sha256(of: Data(repeating: 0xAB, count: 4096)))  assets/data.bin\n"))
        }
    }

    @Test func preservesDataDescriptorsAndUnixPermissions() throws {
        let dir = try temporaryDirectory()
        let exec = Data("#!/bin/sh\necho hi\n".utf8)
        let raw = makeZipWithDataDescriptor(manifest: manifestJSON(id: "io.gizlet.dd", name: "DD", version: "0.1.0", entry: "bin/game"), executableData: exec)
        let src = try write(raw, to: dir, name: "dd.gzl")

        let patched = try PatchedZip.open(url: src, targetVersion: "0.1.0-dev.9")
        #expect(patched.patched)
        let bytes = try readAll(patched, chunkSize: 31)
        #expect(sha256(of: bytes) == patched.sha256)

        let outURL = try write(bytes, to: dir, name: "dd-out.gzl")
        let archive = try ZipArchive(url: outURL)
        let game = try #require(archive.entry(named: "bin/game"))
        #expect(game.isExecutable)
        #expect(try archive.read(game, limit: 1 << 20) == exec)
        let manifest = try JSONDecoder().decode(Manifest.self, from: archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20))
        #expect(manifest.version == "0.1.0-dev.9")
    }

    @Test func noOpFastPathWhenVersionAlreadyMatches() throws {
        let dir = try temporaryDirectory()
        let original = makePackage(manifest: manifestJSON(version: "0.3.0-dev.12"), deflate: true)
        let src = try write(original, to: dir, name: "same.gzl")

        let patched = try PatchedZip.open(url: src, targetVersion: "0.3.0-dev.12")
        #expect(!patched.patched)
        #expect(patched.size == UInt64(original.count))
        #expect(patched.sha256 == sha256(of: original))
        #expect(patched.segments == [.file(offset: 0, length: UInt64(original.count))])
        #expect(try readAll(patched, chunkSize: 111) == original)
    }

    @Test func coalescesTwoThousandKeptEntriesIntoMinimalSegments() throws {
        let dir = try temporaryDirectory()
        var files: [ZipFile] = [ZipFile(name: "bin/hello", data: helloScript, mode: 0o100755)]
        files.reserveCapacity(2001)
        for i in 0..<2000 {
            files.append(ZipFile(name: "assets/f\(i).txt", data: Data("item-\(i)".utf8), mode: 0o100644))
        }
        let original = makePackage(manifest: manifestJSON(version: "0.1.0"), files: files, deflate: false)
        let src = try write(original, to: dir, name: "many.gzl")

        let patched = try PatchedZip.open(url: src, targetVersion: "0.1.0-dev.2")
        #expect(patched.patched)
        // Contiguous kept entries between manifest.json and CHECKSUMS coalesce into a single file segment + 1 tail segment.
        #expect(patched.segments.count <= 4)

        let bytes = try readAll(patched, chunkSize: 65_536)
        #expect(sha256(of: bytes) == patched.sha256)
        let outURL = try write(bytes, to: dir, name: "many-out.gzl")
        let archive = try ZipArchive(url: outURL)
        #expect(archive.entries.count == 2003)
        let manifest = try JSONDecoder().decode(Manifest.self, from: archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20))
        #expect(manifest.version == "0.1.0-dev.2")
        #expect(try archive.read(#require(archive.entry(named: "assets/f1999.txt")), limit: 1 << 20) == Data("item-1999".utf8))
    }

    @Test func rewritesCRLFChecksumsCleanly() throws {
        let dir = try temporaryDirectory()
        let manifestStr = manifestJSON(id: "io.gizlet.crlf", name: "CRLF", version: "0.1.0")
        let manifestData = Data(manifestStr.utf8)
        let crlfChecksums = "\(sha256(of: manifestData))  manifest.json\r\n\(sha256(of: helloScript))  bin/hello\r\n"
        let original = makePackage(manifest: manifestStr, checksums: crlfChecksums, deflate: false)
        let src = try write(original, to: dir, name: "crlf.gzl")

        let patched = try PatchedZip.open(url: src, targetVersion: "0.1.0-dev.8")
        #expect(patched.patched)
        let bytes = try readAll(patched, chunkSize: 128)
        let outURL = try write(bytes, to: dir, name: "crlf-out.gzl")
        let archive = try ZipArchive(url: outURL)
        let newManifestData = try archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20)
        let newChecksums = try String(decoding: archive.read(#require(archive.entry(named: "CHECKSUMS")), limit: 1 << 20), as: UTF8.self)
        #expect(newChecksums == "\(sha256(of: newManifestData))  manifest.json\r\n\(sha256(of: helloScript))  bin/hello\r\n")
    }

    @Test func readsAssetMetaAndStampsSchemaFourResolvedAssets() throws {
        let dir = try temporaryDirectory()

        // readAssetMeta handles explicit mount and optional mount (defaults to ""), and rejects version/target/tier.
        let withMountURL = try write(makeAssetPack(id: "io.gizlet.sky", name: "common", mount: "assets"), to: dir, name: "common.gzla")
        #expect(try PatchedZip.readAssetMeta(url: withMountURL) == AssetMetadata(schema: 1, id: "io.gizlet.sky", name: "common", mount: "assets"))

        let rootMountURL = try write(makeAssetPack(id: "io.gizlet.sky", name: "root", mount: nil), to: dir, name: "root.gzla")
        #expect(try PatchedZip.readAssetMeta(url: rootMountURL) == AssetMetadata(schema: 1, id: "io.gizlet.sky", name: "root", mount: ""))

        let badMetaURL = try write(makeAssetPack(assetJSONOverride: #"{"schema": 1, "id": "io.gizlet.sky", "name": "common", "version": "1.0.0"}"#),
                                   to: dir, name: "bad.gzla")
        #expect(throws: Error.self) { try PatchedZip.readAssetMeta(url: badMetaURL) }

        // One-pass zero-copy stamping promotes manifest to schema 4, defaults kind to "app", stamps version + resolvedAssets, and updates CHECKSUMS.
        let resolved = [ManifestAsset(name: "common", mount: "assets", size: 2048, sha256: String(repeating: "c", count: 64))]
        let srcData = makePackage(manifest: manifestJSON(id: "io.gizlet.sky", name: "Sky", version: "0.1.0"))
        let srcURL = try write(srcData, to: dir, name: "sky.gzl")

        let patched = try PatchedZip.open(url: srcURL, targetVersion: "0.1.0-dev.5", resolvedAssets: resolved)
        #expect(patched.patched)
        let outURL = try write(try readAll(patched, chunkSize: 256), to: dir, name: "sky-patched.gzl")
        #expect(try sha256(of: outURL) == patched.sha256)

        let archive = try ZipArchive(url: outURL)
        let manifestData = try archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20)
        let manifest = try Manifest.parse(manifestData)
        #expect(manifest.effectiveSchema == 4)
        #expect(manifest.kind == .app)
        #expect(manifest.version == "0.1.0-dev.5")
        #expect(manifest.splitAssets == resolved)
        let checksums = try String(decoding: archive.read(#require(archive.entry(named: "CHECKSUMS")), limit: 1 << 20), as: UTF8.self)
        #expect(checksums.contains("\(sha256(of: manifestData))  manifest.json"))

        // Re-opening the already-stamped archive with identical version & assets takes the no-op fast path.
        let noop = try PatchedZip.open(url: outURL, targetVersion: "0.1.0-dev.5", resolvedAssets: resolved)
        #expect(!noop.patched && noop.sha256 == patched.sha256 && noop.size == patched.size)

        // Changing resolvedAssets triggers patching even when the version already matches.
        let updatedAssets = [ManifestAsset(name: "common", mount: "assets", size: 4096, sha256: String(repeating: "d", count: 64))]
        let repatched = try PatchedZip.open(url: outURL, targetVersion: "0.1.0-dev.5", resolvedAssets: updatedAssets)
        #expect(repatched.patched && repatched.sha256 != patched.sha256)
    }

    @Test func stampsSchemaFiveAssetsAndPreservesNonHostedOnPartialUpdate() throws {
        let dir = try temporaryDirectory()
        let hostedHash = String(repeating: "a", count: 64)
        let hostedHashV2 = String(repeating: "b", count: 64)
        let resolved: [ManifestAsset] = [
            ManifestAsset(name: "voice", mount: "voice", kind: .dir, download: true, required: false,
                          title: "Voice Pack", titles: ["zh-CN": "语音包"], size: 4096, sha256: hostedHash),
            ManifestAsset(name: "rom", mount: "rom/game.gba", kind: .file, download: false, required: true,
                          title: "GBA ROM",
                          detect: [DetectRule(extensions: [".gba"], checks: [DetectCheck(offset: 160, equals: .single("TEST"))])]),
        ]
        let srcURL = try write(makePackage(manifest: manifestJSON(id: "io.gizlet.s5zip", name: "S5", version: "0.1.0")),
                               to: dir, name: "s5.gzl")

        let patched = try PatchedZip.open(url: srcURL, targetVersion: "0.1.0-dev.3", resolvedAssets: resolved)
        #expect(patched.patched)
        let outURL = try write(try readAll(patched, chunkSize: 512), to: dir, name: "s5-out.gzl")
        let archive = try ZipArchive(url: outURL)
        let manifestData = try archive.read(#require(archive.entry(named: "manifest.json")), limit: 1 << 20)
        let parsed = try Manifest.parse(manifestData)
        #expect(parsed.effectiveSchema == 5)
        #expect(parsed.splitAssets.count == 2)
        #expect(parsed.splitAssets[0].required == false && parsed.splitAssets[0].sha256 == hostedHash)
        #expect(parsed.splitAssets[1].download == false && parsed.splitAssets[1].size == nil && parsed.splitAssets[1].sha256 == nil)
        #expect(parsed.splitAssets[1].kind == .file && parsed.splitAssets[1].detect?.count == 1)

        // No-op fast path when version and Schema 5 assets already match!
        let noop = try PatchedZip.open(url: outURL, targetVersion: "0.1.0-dev.3", resolvedAssets: resolved)
        #expect(!noop.patched && noop.sha256 == patched.sha256)

        // Partial hosted update preserves the download=false slot untouched!
        let partialUpdate = [
            ManifestAsset(name: "voice", mount: "voice", kind: .dir, download: true, required: false,
                          title: "Voice Pack", titles: ["zh-CN": "语音包"], size: 8192, sha256: hostedHashV2)
        ]
        let merged = try PatchedZip.open(url: outURL, targetVersion: "0.1.0-dev.4", resolvedAssets: partialUpdate)
        #expect(merged.patched)
        let mergedURL = try write(try readAll(merged, chunkSize: 512), to: dir, name: "s5-merged.gzl")
        let mergedManifest = try AppLibrary.readManifest(of: mergedURL)
        #expect(mergedManifest.effectiveSchema == 5)
        #expect(mergedManifest.splitAssets.count == 2)
        #expect(mergedManifest.splitAssets[0].sha256 == hostedHashV2)
        #expect(mergedManifest.splitAssets[1].name == "rom" && mergedManifest.splitAssets[1].download == false)
    }
}
