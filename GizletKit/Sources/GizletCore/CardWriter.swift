import CryptoKit
import Foundation

public enum WritePhase: Equatable, Sendable {
    case writing
    case verifying
}

/// Writes a prepared image to an open raw disk and reads it back: every byte
/// written must come back the same. A last piece shorter than a sector is
/// padded with zeros, as raw disks take whole sectors.
public final class CardWriter: @unchecked Sendable {
    public static let chunk = 4 << 20
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// `descriptor` is the open raw disk of `capacity` bytes; it is not closed here.
    public func write(_ image: PreparedImage, to descriptor: Int32, blockSize: Int, capacity: UInt64, keepData: Bool = false,
                      boardSelection: BoardSelection? = nil,
                      progress: (WritePhase, UInt64, UInt64) -> Void) throws {
        _ = try writeInternal(image, to: descriptor, blockSize: blockSize, capacity: capacity, keepData: keepData,
                              boardSelection: boardSelection, onBackup: nil, progress: progress)
    }

    /// Writes a keep-data system update and returns `authorized_keys` / `setup.ini` captured from the
    /// card's previous `GIZLETBOOT` partition before any bytes were written.
    /// `onBackup`, when provided, is invoked with any preserved files before the first destructive write.
    public func writeKeepingData(_ image: PreparedImage, to descriptor: Int32, blockSize: Int, capacity: UInt64,
                                 boardSelection: BoardSelection? = nil,
                                 onBackup: (([PreservedBootFile]) throws -> Void)? = nil,
                                 progress: (WritePhase, UInt64, UInt64) -> Void) throws -> [PreservedBootFile] {
        try writeInternal(image, to: descriptor, blockSize: blockSize, capacity: capacity, keepData: true,
                          boardSelection: boardSelection, onBackup: onBackup, progress: progress)
    }

    private func writeInternal(_ image: PreparedImage, to descriptor: Int32, blockSize: Int, capacity: UInt64, keepData: Bool,
                               boardSelection: BoardSelection?,
                               onBackup: (([PreservedBootFile]) throws -> Void)?,
                               progress: (WritePhase, UInt64, UInt64) -> Void) throws -> [PreservedBootFile] {
        guard blockSize > 0, Self.chunk % blockSize == 0 else { throw FlashError.write("The card reports an unusual sector size (\(blockSize))") }
        let padded = (image.size + UInt64(blockSize) - 1) / UInt64(blockSize) * UInt64(blockSize)
        guard padded <= capacity else { throw FlashError.write("The card is smaller than the image") }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        // The image file must still be the one checked: its bytes are hashed as they are written.
        let current = (try? FileManager.default.attributesOfItem(atPath: image.url.path)[.size] as? UInt64) ?? 0
        guard current == image.size else { throw FlashError.image("The image file changed since it was checked; nothing was written") }
        var hasher = SHA256()
        let source = try FileHandle(forReadingFrom: image.url)
        defer { try? source.close() }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.chunk, alignment: 4096)
        let readBack = UnsafeMutableRawPointer.allocate(byteCount: Self.chunk, alignment: 4096)
        defer {
            buffer.deallocate()
            readBack.deallocate()
        }

        if keepData {
            guard blockSize == CardUpdate.sectorSize else { throw FlashError.updateIncompatible }
            let snapshot = try temporaryImage()
            defer { try? snapshot.close() }
            var checked: UInt64 = 0
            while checked < image.size {
                if isCancelled { throw FlashError.cancelled }
                let length = try fill(buffer, from: source, at: checked, size: image.size)
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: length))
                try snapshot.write(contentsOf: Data(bytes: buffer, count: length))
                checked += UInt64(length)
            }
            guard hasher.finalize().hex == image.sha256 else {
                throw FlashError.image("The image file changed since it was checked; nothing was written")
            }
            let update = try CardUpdate(image: snapshot, size: image.size, capacity: capacity, boardSelection: boardSelection) { offset, count in
                try readBytes(descriptor, at: offset, count: count, sector: blockSize)
            }
            if !update.preservedBootFiles.isEmpty {
                try onBackup?(update.preservedBootFiles)
            }
            try writeUpdate(update, source: snapshot, to: descriptor, buffer: buffer, readBack: readBack, progress: progress)
            return update.preservedBootFiles
        }

        let selectionPatch: FAT16SelectionPatch? = try boardSelection.flatMap { selection in
            try FAT16SelectionPatch.locate(inImage: { offset, count in
                try source.seek(toOffset: offset)
                return try source.read(upToCount: count) ?? Data()
            }, selection: selection)
        }

        var offset: UInt64 = 0
        while offset < image.size {
            if isCancelled { throw FlashError.cancelled }
            let length = try fill(buffer, from: source, at: offset, size: image.size)
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: length))
            let rounded = (length + blockSize - 1) / blockSize * blockSize
            if rounded > length { buffer.advanced(by: length).initializeMemory(as: UInt8.self, repeating: 0, count: rounded - length) }
            selectionPatch?.apply(to: buffer, chunkOffset: offset, length: rounded)
            try transfer(rounded, at: offset) { pwrite(descriptor, buffer.advanced(by: $0), $1, off_t($2)) }
            offset += UInt64(length)
            progress(.writing, offset, image.size)
        }
        guard hasher.finalize().hex == image.sha256 else {
            throw FlashError.verify("The image file changed while it was written; the card is incomplete. Write it again.")
        }
        try flush(descriptor)

        offset = 0
        while offset < image.size {
            if isCancelled { throw FlashError.cancelled }
            let length = try fill(buffer, from: source, at: offset, size: image.size)
            let rounded = (length + blockSize - 1) / blockSize * blockSize
            if rounded > length { buffer.advanced(by: length).initializeMemory(as: UInt8.self, repeating: 0, count: rounded - length) }
            selectionPatch?.apply(to: buffer, chunkOffset: offset, length: rounded)
            try transfer(rounded, at: offset) { pread(descriptor, readBack.advanced(by: $0), $1, off_t($2)) }
            guard memcmp(buffer, readBack, length) == 0 else {
                throw FlashError.verify("The card returned different data at byte \(offset); it may be failing. Try another card.")
            }
            offset += UInt64(length)
            progress(.verifying, offset, image.size)
        }
        return []
    }

    private func temporaryImage() throws -> FileHandle {
        var path = FileManager.default.temporaryDirectory.appendingPathComponent("gizlet-update.XXXXXX").path.utf8CString
        let descriptor = path.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if path.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) != 0 {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(descriptor)
            throw error
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private func writeUpdate(_ update: CardUpdate, source: FileHandle, to descriptor: Int32,
                             buffer: UnsafeMutableRawPointer, readBack: UnsafeMutableRawPointer,
                             progress: (WritePhase, UInt64, UInt64) -> Void) throws {
        let sector = CardUpdate.sectorSize
        for phase in [WritePhase.writing, .verifying] {
            var offset = UInt64(sector)
            while offset < update.end {
                if isCancelled { throw FlashError.cancelled }
                let length = try fill(buffer, from: source, at: offset, size: update.end)
                update.selectionPatch?.apply(to: buffer, chunkOffset: offset, length: length)
                if phase == .writing {
                    try transfer(length, at: offset) { pwrite(descriptor, buffer.advanced(by: $0), $1, off_t($2)) }
                } else {
                    try transfer(length, at: offset) { pread(descriptor, readBack.advanced(by: $0), $1, off_t($2)) }
                    guard memcmp(buffer, readBack, length) == 0 else {
                        throw FlashError.verify("The card returned different data at byte \(offset)")
                    }
                }
                offset += UInt64(length)
                progress(phase, offset - UInt64(sector), update.end)
            }
            update.mbr.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: sector)
            if phase == .writing {
                if isCancelled { throw FlashError.cancelled }
                try flush(descriptor)
                try transfer(sector, at: 0) { pwrite(descriptor, buffer.advanced(by: $0), $1, off_t($2)) }
                try flush(descriptor)
            } else {
                try transfer(sector, at: 0) { pread(descriptor, readBack.advanced(by: $0), $1, off_t($2)) }
                guard memcmp(buffer, readBack, sector) == 0 else { throw FlashError.verify("The card returned a different partition table") }
            }
            progress(phase, update.end, update.end)
        }
    }

    private func flush(_ descriptor: Int32) throws {
        try Self.syncDescriptor(descriptor)
    }

    static func syncDescriptor(_ descriptor: Int32) throws {
        if fsync(descriptor) != 0 {
            let err = errno
            if err != EINVAL && err != ENOTSUP && err != ENOTTY {
                throw FlashError.write("The card did not finish writing (\(String(cString: strerror(err))))")
            }
        }
        // DKIOCSYNCHRONIZECACHE on raw BSD block/char disk devices.
        // Ignore ENOTTY/EINVAL/ENOTSUP (regular files or readers without SYNCHRONIZE CACHE),
        // but propagate real device I/O errors so volatile-cache writes are never reported durable.
        if ioctl(descriptor, 0x2000_6416) != 0 {
            let err = errno
            if err != ENOTTY && err != EINVAL && err != ENOTSUP {
                throw FlashError.write("The card did not finish writing (\(String(cString: strerror(err))))")
            }
        }
    }

    private func fill(_ buffer: UnsafeMutableRawPointer, from source: FileHandle, at offset: UInt64, size: UInt64) throws -> Int {
        let want = Int(min(UInt64(Self.chunk), size - offset))
        try source.seek(toOffset: offset)
        var filled = 0
        while filled < want {
            guard let data = try source.read(upToCount: want - filled), !data.isEmpty else { throw FlashError.image("The image ended early") }
            data.copyBytes(to: buffer.advanced(by: filled).assumingMemoryBound(to: UInt8.self), count: data.count)
            filled += data.count
        }
        return filled
    }

    /// Repeats a pread or pwrite until `length` bytes moved at `offset`.
    private func transfer(_ length: Int, at offset: UInt64, _ io: (Int, Int, UInt64) -> Int) throws {
        var done = 0
        while done < length {
            let moved = io(done, length - done, offset + UInt64(done))
            if moved < 0 {
                if errno == EINTR { continue }
                throw FlashError.write("The card stopped at byte \(offset + UInt64(done)) (\(String(cString: strerror(errno)))); write it again before using it")
            }
            guard moved > 0 else { throw FlashError.write("The card ended at byte \(offset + UInt64(done))") }
            done += moved
        }
    }
}
