import Darwin
import Foundation

/// Remove only planned paths in this job's private staging directory. Never
/// recursively delete a tree supplied by the destination disk. Missing entries
/// are normal for a cancelled scan, an unfinished copy or a cleanup retry.
enum TransferCleanup {
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC

    static func removeStaging(for job: TransferJournal) throws {
        guard job.scanned else { return } // A queued job has no staging area.
        if let recorded = job.destinationVolumeID {
            let destination = URL(fileURLWithPath: job.destination.path)
            guard try destination.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString == recorded else {
                throw TransferFailure("Bitte das ursprüngliche Ziellaufwerk verbinden.")
            }
        }
        let destination = open(job.destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard destination >= 0 else { throw ioError() }
        defer { close(destination) }
        let name = job.stage.lastPathComponent
        let stage = openat(destination, name, directoryFlags)
        if stage < 0 && errno == ENOENT { return }
        guard stage >= 0 else { throw ioError() }
        defer { close(stage) }

        let marker = openat(stage, "owner", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard marker >= 0 else { throw ioError() }
        let owner = FileHandle(fileDescriptor: marker, closeOnDealloc: true)
        defer { try? owner.close() }
        var info = stat()
        let expected = Data(job.id.uuidString.utf8)
        guard fstat(marker, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == expected.count, try owner.read(upToCount: expected.count) == expected else {
            throw TransferFailure("Der temporäre Ordner gehört nicht zu diesem Vorgang.")
        }
        let contents = try FileManager.default.contentsOfDirectory(atPath: job.stage.path)
        guard contents.allSatisfy({ $0 == "owner" || $0 == "payload" }) else {
            throw TransferFailure("Der temporäre Ordner enthält fremde Dateien.")
        }

        // Entries are planned parent-first. Work backwards so rmdir also
        // protects any unexpected children, including on an interrupted retry.
        for entry in job.entries.reversed() where !job.roots[entry.root].published {
            try remove(entry, in: stage)
        }
        if unlinkat(stage, "payload", AT_REMOVEDIR) != 0 && errno != ENOENT { throw ioError() }
        guard unlinkat(stage, "owner", 0) == 0, unlinkat(destination, name, AT_REMOVEDIR) == 0 else {
            throw ioError()
        }
    }

    private static func remove(_ entry: TransferEntry, in stage: Int32) throws {
        // validateJournal has already rejected absolute paths and dot components.
        let path = "payload/\(entry.root)" + (entry.relative.isEmpty ? "" : "/" + entry.relative)
        // POSIX separators are bytes, even before a combining Unicode mark.
        let bytes = path.utf8
        guard let separator = bytes.lastIndex(of: 47), bytes.last != 47 else {
            throw TransferFailure("Ungültiger temporärer Pfad.")
        }
        let parent = openat(stage, String(decoding: bytes[..<separator], as: UTF8.self), directoryFlags)
        if parent < 0 && errno == ENOENT { return }
        guard parent >= 0 else { throw ioError() }
        defer { close(parent) }
        let leaf = String(decoding: bytes[bytes.index(after: separator)...], as: UTF8.self)
        var info = stat()
        if fstatat(parent, leaf, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return }
            throw ioError()
        }
        let type = info.st_mode & S_IFMT
        guard (entry.kind == .directory && type == S_IFDIR)
                || (entry.kind == .file && type == S_IFREG && info.st_nlink == 1)
                || (entry.kind == .symlink && type == S_IFLNK) else {
            throw TransferFailure("Temporäre Daten wurden verändert.")
        }
        guard unlinkat(parent, leaf, entry.kind == .directory ? AT_REMOVEDIR : 0) == 0 else {
            throw ioError()
        }
    }

    private static func ioError() -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
