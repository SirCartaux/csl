import CryptoKit
import Darwin
import Foundation

/// A worker owns one of these for the duration of a transfer. FileHandle.read
/// can retain autoreleased NSData until the enclosing dispatch block returns.
/// A raw, reusable buffer bounds storage independently of file size.
final class TransferBuffer {
    static let capacity = 1024 * 1024
    private let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16_384)

    deinit { storage.deallocate() }

    /// The returned view expires on the next read. Fill across short reads
    /// so comparing a staged prefix also works across different filesystems.
    func read(from descriptor: Int32, count: Int) throws -> UnsafeRawBufferPointer {
        precondition((0...Self.capacity).contains(count))
        var filled = 0
        while filled < count {
            let bytes = Darwin.read(descriptor, storage.advanced(by: filled), count - filled)
            if bytes == 0 { break }
            if bytes < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            filled += bytes
        }
        return UnsafeRawBufferPointer(start: storage, count: filled)
    }

    static func write(_ data: UnsafeRawBufferPointer, to descriptor: Int32) throws {
        guard let start = data.baseAddress else { return }
        var written = 0
        while written < data.count {
            let bytes = Darwin.write(descriptor, start.advanced(by: written), data.count - written)
            if bytes < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard bytes > 0 else { throw POSIXError(.EIO) }
            written += bytes
        }
    }

    func digest(_ url: URL, checkProgress: () throws -> Void) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw TransferFailure("Zu prüfender Pfad ist keine reguläre Datei.")
        }
        var hash = SHA256()
        var remaining = info.st_size
        while remaining > 0 {
            try checkProgress()
            let data = try read(from: fd, count: Int(min(Int64(Self.capacity), remaining)))
            guard !data.isEmpty else { throw TransferFailure("Datei wurde während der Prüfung verkürzt.") }
            hash.update(bufferPointer: data)
            remaining -= Int64(data.count)
        }
        guard try read(from: fd, count: 1).isEmpty else {
            throw TransferFailure("Datei wurde während der Prüfung vergrößert.")
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
