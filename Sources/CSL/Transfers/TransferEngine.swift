import Foundation
import CryptoKit
import Darwin

/// All IO for a job runs on one worker queue. Only pause requests cross threads;
/// published snapshots and UI callbacks are delivered on the main queue.
final class TransferEngine {
    private var journal: TransferJournal
    private let journalURL: URL
    private let queue = DispatchQueue(label: "csl.transfer.io", qos: .utility)
    private let lock = NSLock()
    private var running = false
    private var pauseRequested = false
    private let fm = FileManager.default
    private var lastUpdate = Date.distantPast
    private var lastBytes: Int64 = 0
    private var speed: Double = 0
    private var samples: [Double] = []
    private var current = ""
    private var sessionStart = Date()
    private var sessionElapsed: TimeInterval = 0
    var onUpdate: ((TransferSnapshot) -> Void)?
    // Dependency injection exercises low-space handling without filling a disk.
    var capacity: (URL) throws -> Int64 = { url in
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: url.path)
        guard let free = attrs[.systemFreeSize] as? NSNumber else {
            throw TransferFailure("Freier Speicherplatz konnte nicht ermittelt werden.")
        }
        return free.int64Value
    }
    var trash: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
    var didWriteChunk: ((Int64) throws -> Void)?
    private struct Paused: Error {}

    init(journal: TransferJournal, journalURL: URL) {
        self.journal = journal
        self.journalURL = journalURL
    }

    func start(forceSpace: Bool = false) {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        pauseRequested = false
        lock.unlock()
        queue.async { [self] in
            sessionStart = Date()
            sessionElapsed = journal.elapsed
            lastUpdate = Date()
            lastBytes = journal.copied
            speed = 0
            do {
                journal.forceSpace = forceSpace
                try run()
            } catch is Paused {
                journal.phase = .paused
                journal.message = "Teilübertragung gespeichert. Du kannst hier fortsetzen."
            } catch {
                journal.phase = .failed
                journal.message = error.localizedDescription
            }
            journal.elapsed = sessionElapsed + Date().timeIntervalSince(sessionStart)
            do { try save() } catch {
                journal.phase = .failed
                journal.message = "Transferzustand konnte nicht gespeichert werden: \(error.localizedDescription)"
            }
            // Release the gate before the terminal callback allows a resume.
            lock.lock(); running = false; lock.unlock()
            emit(force: true)
        }
    }

    func pause() { lock.lock(); pauseRequested = true; lock.unlock() }
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    func waitUntilStopped() { queue.sync {} }

    private func checkPause() throws {
        lock.lock(); let paused = pauseRequested; lock.unlock()
        if paused { throw Paused() }
    }

    private func save() throws {
        try fm.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(journal).write(to: journalURL, options: .atomic)
        let file = try FileHandle(forWritingTo: journalURL)
        defer { try? file.close() }
        try file.synchronize()
    }

    private func emit(force: Bool = false) {
        let now = Date()
        let interval = now.timeIntervalSince(lastUpdate)
        guard force || interval >= 0.2 else { return }
        if interval >= 0.2 {
            let instant = max(0, Double(journal.copied - lastBytes) / interval)
            speed = journal.phase == .copying ? (speed == 0 ? instant : speed * 0.65 + instant * 0.35) : 0
            samples.append(speed)
            if samples.count > 120 { samples.removeFirst(samples.count - 120) }
            lastUpdate = now
            lastBytes = journal.copied
        }
        var visible = journal
        visible.elapsed = sessionElapsed + now.timeIntervalSince(sessionStart)
        let snapshot = TransferSnapshot(journal: visible, speed: journal.phase == .copying ? speed : 0,
                                        samples: samples, current: current)
        DispatchQueue.main.async { [weak self] in self?.onUpdate?(snapshot) }
    }

    private func run() throws {
        try validateJournal()
        journal.phase = .preparing
        emit(force: true)
        guard (try fm.attributesOfItem(atPath: journal.destination.path)[.type] as? FileAttributeType) == .typeDirectory else {
            throw TransferFailure("Das Ziel ist kein verfügbarer Ordner.")
        }
        let volume = try journal.destination.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        if let recorded = journal.destinationVolumeID, recorded != volume {
            throw TransferFailure("Am Ziel ist ein anderes Laufwerk eingebunden. Bitte das ursprüngliche Ziellaufwerk verbinden.")
        }
        if journal.destinationVolumeID == nil { journal.destinationVolumeID = volume; try save() }
        if !journal.scanned {
            var entries: [TransferEntry] = []
            for root in journal.roots.indices {
                try scan(root: root, url: journal.roots[root].source, relative: "", into: &entries)
            }
            journal.entries = entries
            journal.scanned = true
            try save()
        }
        // Never create a fresh staging area for a recovered job with data: an
        // unmounted/replaced disk must not silently become a new transfer.
        let marker = journal.stage.appendingPathComponent("owner")
        if fm.fileExists(atPath: journal.stage.path) {
            guard (try String(contentsOf: marker, encoding: .utf8)) == journal.id.uuidString else {
                throw TransferFailure("Der temporäre Transferordner gehört nicht zu diesem Vorgang.")
            }
        } else {
            guard !journal.entries.contains(where: { $0.bytes > 0 && !journal.roots[$0.root].published }) else {
                throw TransferFailure("Temporäre Daten fehlen. Bitte das ursprüngliche Ziellaufwerk verbinden.")
            }
            try fm.createDirectory(at: journal.stage, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try journal.id.uuidString.write(to: marker, atomically: true, encoding: .utf8)
            try fm.createDirectory(at: journal.stage.appendingPathComponent("payload"), withIntermediateDirectories: false)
        }
        // Reconcile a crash between exclusive rename and journal persistence.
        for root in journal.roots.indices where !journal.roots[root].published {
            let staged = journal.stage.appendingPathComponent("payload/\(root)")
            let target = journal.destination.appendingPathComponent(journal.roots[root].name)
            if journal.roots[root].publishing, !exists(staged), exists(target), journal.entries.filter({ $0.root == root && $0.kind == .file }).allSatisfy({ $0.digest != nil }) {
                try verifyRoot(root, at: target)
                journal.roots[root].published = true
                try save()
            }
        }
        let free = try capacity(journal.destination)
        journal.available = free
        let needed = max(0, journal.total - journal.copied)
        // Metadata and directory overhead are covered by a visible safety margin.
        let margin: Int64 = 16 * 1024 * 1024
        if free < needed + margin, !journal.forceSpace {
            journal.phase = .waitingForSpace
            journal.message = "Benötigt: \(Self.bytes(needed)) + 16 MB Reserve. Verfügbar: \(Self.bytes(free)). Trotzdem starten ist möglich."
            try save()
            return
        }
        for root in journal.roots.indices {
            try checkPause()
            if !journal.roots[root].published {
                for index in journal.entries.indices where journal.entries[index].root == root {
                    try checkPause()
                    let entry = journal.entries[index]
                    current = entry.relative.isEmpty ? journal.roots[root].source.lastPathComponent : entry.relative
                    try unchanged(entry)
                    switch entry.kind {
                    case .directory:
                        if !exists(journal.staged(entry)) {
                            try fm.createDirectory(at: journal.staged(entry), withIntermediateDirectories: false)
                        } else if try kind(at: journal.staged(entry)) != .directory {
                            throw TransferFailure("Temporärer Ordner wurde verändert.")
                        }
                    case .symlink:
                        let target = journal.staged(entry)
                        if !exists(target) { try fm.createSymbolicLink(atPath: target.path, withDestinationPath: entry.link!) }
                        guard try fm.destinationOfSymbolicLink(atPath: target.path) == entry.link else {
                            throw TransferFailure("Temporärer symbolischer Link wurde verändert.")
                        }
                        journal.entries[index].digest = Self.hex(SHA256.hash(data: Data((entry.link ?? "").utf8)))
                        try save()
                    case .file: try copyFile(index)
                    }
                    emit()
                }
                // Recheck the complete source tree before publishing, including
                // new/deleted children and changed symbolic links.
                try validateSourceTree(root)
                for entry in journal.entries.reversed() where entry.root == root && entry.kind == .directory {
                    try metadata(from: journal.source(entry), to: journal.staged(entry))
                }
                try publish(root)
            }
            if journal.mode == .move, !journal.roots[root].sourceTrashed {
                journal.phase = .verifying
                journal.message = "Kopie prüfen, danach Original in den Papierkorb verschieben."
                emit(force: true)
                let target = journal.destination.appendingPathComponent(journal.roots[root].name)
                try verifyRoot(root, at: target)
                if exists(journal.roots[root].source) {
                    try validateSourceTree(root)
                    journal.roots[root].removingSource = true
                    try save()
                    // Recoverable removal; publication and the intent are durable
                    // first. A restart after trashing can reconcile safely.
                    try trash(journal.roots[root].source)
                } else if !journal.roots[root].removingSource {
                    throw TransferFailure("Original ist nicht mehr am ursprünglichen Ort. Die geprüfte Zielkopie bleibt erhalten.")
                }
                journal.roots[root].sourceTrashed = true
                try save()
            }
        }
        journal.phase = .completed
        journal.message = journal.mode == .move
            ? "SHA-256 geprüft. Originale liegen wiederherstellbar im Papierkorb."
            : "Alle Dateien übertragen und mit SHA-256 geprüft."
        try save()
        // Retaining the tiny owner marker makes recovery unambiguous if the
        // final journal save was interrupted. Payload is empty after publication.
    }

    private func scan(root: Int, url: URL, relative: String, into entries: inout [TransferEntry]) throws {
        try checkPause()
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let type = try kind(at: url)
        let entry = TransferEntry(root: root, relative: relative, kind: type,
            size: type == .file ? (attrs[.size] as? NSNumber)?.int64Value ?? 0 : 0,
            modified: attrs[.modificationDate] as? Date ?? .distantPast,
            fileNumber: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
            link: type == .symlink ? try fm.destinationOfSymbolicLink(atPath: url.path) : nil)
        entries.append(entry)
        current = url.lastPathComponent
        emit()
        if type == .directory {
            for name in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                try scan(root: root, url: url.appendingPathComponent(name),
                         relative: relative.isEmpty ? name : relative + "/" + name, into: &entries)
            }
        }
    }

    private func kind(at url: URL) throws -> TransferEntry.Kind {
        switch try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType {
        case .typeRegular: return .file
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symlink
        default: throw TransferFailure("Nicht unterstützter Dateityp: \(url.lastPathComponent). Geräte, Sockets und FIFOs werden nicht kopiert.")
        }
    }

    private func unchanged(_ entry: TransferEntry) throws {
        let url = journal.source(entry)
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard try kind(at: url) == entry.kind,
              (attrs[.modificationDate] as? Date) == entry.modified,
              (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == entry.fileNumber,
              entry.kind != .file || (attrs[.size] as? NSNumber)?.int64Value == entry.size,
              try (entry.kind != .symlink || fm.destinationOfSymbolicLink(atPath: url.path) == entry.link) else {
            throw TransferFailure("Quelle wurde seit Transferbeginn verändert: \(url.lastPathComponent). Bitte einen neuen Transfer starten.")
        }
    }

    private func copyFile(_ index: Int) throws {
        let entry = journal.entries[index]
        let source = journal.source(entry)
        let target = journal.staged(entry)
        if let expected = entry.digest {
            // Metadata may already have made this payload read-only. Verified
            // files need no writable handle on recovery.
            journal.phase = .verifying
            current = source.lastPathComponent
            emit(force: true)
            guard try digest(target) == expected, try digest(source) == expected else {
                throw TransferFailure("Bereits geprüfte Daten wurden verändert: \(source.lastPathComponent)")
            }
            try unchanged(entry)
            try metadata(from: source, to: target)
            return
        }
        let sourceFD = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard sourceFD >= 0 else { throw posix("Quelle öffnen") }
        let input = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? input.close() }
        let targetFD = open(target.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard targetFD >= 0 else { throw posix("Temporäre Datei öffnen") }
        let output = FileHandle(fileDescriptor: targetFD, closeOnDealloc: true)
        defer { try? output.close() }
        guard try kind(at: target) == .file else { throw TransferFailure("Temporäre Datei ist keine reguläre Datei.") }
        var offset = min(try output.seekToEnd(), UInt64(entry.size))
        // A journal can lag the disk after a crash. Validate every retained byte
        // against the source rather than trusting either recorded offset.
        journal.phase = .verifying
        current = source.lastPathComponent
        emit(force: true)
        try input.seek(toOffset: 0)
        try output.seek(toOffset: 0)
        var hasher = SHA256()
        var verified: UInt64 = 0
        while verified < offset {
            try checkPause()
            let count = Int(min(1024 * 1024, offset - verified))
            let a = try input.read(upToCount: count) ?? Data()
            let b = try output.read(upToCount: count) ?? Data()
            guard !a.isEmpty, a == b else {
                throw TransferFailure("Teilübertragung stimmt nicht mit der Quelle überein: \(source.lastPathComponent). Daten bleiben zur Prüfung erhalten.")
            }
            hasher.update(data: a)
            verified += UInt64(a.count)
            emit()
        }
        try output.truncate(atOffset: offset)
        journal.entries[index].bytes = Int64(offset)
        journal.phase = .copying
        journal.message = "Übertragung läuft · temporäre Daten bleiben bei Unterbrechungen erhalten."
        emit(force: true)
        var checkpoint = Date()
        do {
            while offset < UInt64(entry.size) {
                try checkPause()
                let data = try input.read(upToCount: Int(min(1024 * 1024, UInt64(entry.size) - offset))) ?? Data()
                guard !data.isEmpty else { throw TransferFailure("Quelldatei wurde während des Lesens verkürzt.") }
                try output.write(contentsOf: data)
                hasher.update(data: data)
                offset += UInt64(data.count)
                journal.entries[index].bytes = Int64(offset)
                try didWriteChunk?(Int64(offset))
                if Date().timeIntervalSince(checkpoint) >= 0.75 {
                    try output.synchronize()
                    journal.elapsed = sessionElapsed + Date().timeIntervalSince(sessionStart)
                    try save()
                    checkpoint = Date()
                }
                emit()
            }
            try output.synchronize()
        } catch {
            try? output.synchronize()
            throw error
        }
        try unchanged(entry)
        journal.phase = .verifying
        emit(force: true)
        let expected = Self.hex(hasher.finalize())
        guard try digest(target) == expected else { throw TransferFailure("Prüfsumme stimmt nicht: \(source.lastPathComponent)") }
        // Re-read the source too: detects changes to previously copied blocks.
        guard try digest(source) == expected else { throw TransferFailure("Quelldatei hat sich während des Transfers verändert.") }
        try unchanged(entry)
        // Persist content verification before metadata can make the payload
        // read-only. A crash in metadata copying is then recoverable as well.
        journal.entries[index].digest = expected
        try save()
        try metadata(from: source, to: target)
    }

    private func digest(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw posix("Datei prüfen") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try checkPause()
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hash.update(data: data)
            emit()
        }
        return Self.hex(hash.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private func metadata(from: URL, to: URL) throws {
        // Resource forks, xattrs, ACLs, permissions and timestamps are part of
        // the copy. Failure is visible and prevents publication/source removal.
        guard copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else {
            throw posix("Dateimetadaten übernehmen")
        }
    }

    private func validateSourceTree(_ root: Int) throws {
        var actual: [TransferEntry] = []
        try scan(root: root, url: journal.roots[root].source, relative: "", into: &actual)
        let expected = journal.entries.filter { $0.root == root }.map { entry -> TransferEntry in
            var entry = entry; entry.bytes = 0; entry.digest = nil; return entry
        }
        guard actual == expected else { throw TransferFailure("Der Quellordner wurde verändert. Originale bleiben erhalten.") }
    }

    private func verifyRoot(_ root: Int, at target: URL) throws {
        for entry in journal.entries where entry.root == root {
            try checkPause()
            let url = entry.relative.isEmpty ? target : target.appendingPathComponent(entry.relative)
            guard try kind(at: url) == entry.kind else { throw TransferFailure("Veröffentlichte Datei wurde verändert.") }
            if entry.kind == .file {
                guard let hash = entry.digest, try digest(url) == hash else { throw TransferFailure("Veröffentlichte Daten stimmen nicht mit der Prüfsumme überein.") }
            } else if entry.kind == .symlink {
                guard try fm.destinationOfSymbolicLink(atPath: url.path) == entry.link else { throw TransferFailure("Symbolischer Link wurde verändert.") }
            }
        }
    }

    private func publish(_ root: Int) throws {
        let source = journal.stage.appendingPathComponent("payload/\(root)")
        let target = journal.destination.appendingPathComponent(journal.roots[root].name)
        // RENAME_EXCL provides the no-overwrite guarantee even if another app
        // creates the chosen target name after preflight.
        journal.roots[root].publishing = true
        try save()
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw posix("Fertige Daten veröffentlichen (vorhandene Ziele werden nicht überschrieben)")
        }
        journal.roots[root].published = true
        try save()
    }

    private func validateJournal() throws {
        guard journal.version == 1, journal.destination.isFileURL, !journal.roots.isEmpty else {
            throw TransferFailure("Unbekanntes Transferformat.")
        }
        for root in journal.roots {
            guard root.source.isFileURL, !root.name.isEmpty, root.name != ".", root.name != "..", !root.name.contains("/") else {
                throw TransferFailure("Ungültiger Transferpfad.")
            }
        }
        for entry in journal.entries {
            guard journal.roots.indices.contains(entry.root), entry.size >= 0, entry.bytes >= 0,
                  entry.bytes <= entry.size, !entry.relative.hasPrefix("/"),
                  !entry.relative.split(separator: "/").contains("..") else {
                throw TransferFailure("Ungültiger Eintrag im Transferzustand.")
            }
        }
    }

    private func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
    private func posix(_ action: String) -> Error {
        let code = errno
        return TransferFailure("\(action): \(String(cString: strerror(code))). Teilübertragung bleibt erhalten.")
    }
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
