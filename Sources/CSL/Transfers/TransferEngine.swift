import Foundation
import CryptoKit
import Darwin

/// One worker owns the journal. A second reader can verify a separate source
/// volume. The main queue only receives the most recent pending snapshot.
final class TransferEngine {
    private var journal: TransferJournal
    private let journalURL: URL
    private let queue = DispatchQueue(label: "csl.transfer.io", qos: .utility)
    private let lock = NSLock()
    private var pendingSnapshot: TransferSnapshot?
    private var running = false
    private var pauseRequested = false
    private var cancelRequested = false
    private let fm = FileManager.default
    private var lastUpdate = Date.distantPast
    private var lastSave = Date.distantPast
    private var lastJournalSpaceCheck = Date.distantPast
    private struct JournalSpaceLow: Error {}
    var journalCapacity: (URL) throws -> Int64 = { directory in
        let stats = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let bytes = stats[.systemFreeSize] as? NSNumber else {
            throw TransferFailure("Freier Speicher für das Transferprotokoll ist nicht verfügbar.")
        }
        return bytes.int64Value
    }
    // Engines remain addressable from the history after completion. Only a
    // running engine should own IO buffers or open ZIP archives.
    private var transferBuffer: TransferBuffer?
    private var buffer: TransferBuffer {
        if let transferBuffer { return transferBuffer }
        let created = TransferBuffer()
        transferBuffer = created
        return created
    }
    var useClones = true
    private var lastBytes: Int64 = 0
    private var speed: Double = 0
    private var samples: [Double] = []
    private var current = ""
    private var archives: [Int: ZIPSource] = [:]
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
        guard !running, journal.phase.canStart else { lock.unlock(); return }
        running = true
        pauseRequested = false
        lock.unlock()
        queue.async { [self] in
            sessionStart = Date()
            lastJournalSpaceCheck = .distantPast
            sessionElapsed = journal.elapsed
            lastUpdate = Date()
            lastBytes = journal.copied
            speed = 0
            do {
                journal.forceSpace = forceSpace
                try run()
            } catch is JournalSpaceLow {
                journal.phase = .paused
                journal.message = "Zu wenig Platz für das Transferprotokoll auf dem Systemlaufwerk. Bitte Speicher freigeben und fortsetzen."
            } catch is Paused {
                journal.phase = .paused
                journal.message = "Teilübertragung gespeichert. Du kannst hier fortsetzen."
            } catch {
                journal.phase = .failed
                journal.message = error.localizedDescription
            }
            journal.elapsed = sessionElapsed + Date().timeIntervalSince(sessionStart)
            if !isCancelling || journal.phase == .completed {
                do { try save() } catch {
                    journal.phase = .failed
                    journal.message = "Transferzustand konnte nicht gespeichert werden: \(error.localizedDescription)"
                }
            }
            transferBuffer = nil
            archives.removeAll()
            // Atomically hand a late request to this worker or the idle path.
            lock.lock()
            if cancelRequested && !journal.phase.finished {
                lock.unlock()
                finishCancellation()
                return
            }
            cancelRequested = false
            running = false
            lock.unlock()
            emit(force: true)
        }
    }

    func pause() { lock.lock(); pauseRequested = true; lock.unlock() }
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelRequested else { return }
        if running {
            cancelRequested = true
        } else if journal.phase.canCancel {
            running = true
            cancelRequested = true
            queue.async { [self] in
                sessionStart = Date()
                sessionElapsed = journal.elapsed
                finishCancellation()
            }
        }
    }

    // Called on the serial worker after all readers and writers have stopped.
    // Persist the intent before removing anything. A restart during cleanup
    // must never offer to resume a partly discarded move.
    private func finishCancellation() {
        current = ""
        journal.phase = .cleanupRequired
        journal.message = "Abbruch angefordert. Temporäre Daten müssen noch entfernt werden."
        do {
            try save()
            try validateJournal()
            try TransferCleanup.removeStaging(for: journal)
            journal.phase = .cancelled
            journal.message = "Abgebrochen. Bereits abgeschlossene Übertragungen bleiben erhalten."
            try save()
        } catch {
            journal.phase = .cleanupRequired
            journal.message = "Abbruch nicht vollständig. Bitte erneut aufräumen. \(error.localizedDescription)"
            try? save()
        }
        lock.lock()
        cancelRequested = false
        running = false
        lock.unlock()
        emit(force: true)
    }

    private var isCancelling: Bool { lock.lock(); defer { lock.unlock() }; return cancelRequested }
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    func waitUntilStopped() { queue.sync {} }

    private func checkPause() throws {
        lock.lock(); let paused = pauseRequested || cancelRequested; lock.unlock()
        if paused { throw Paused() }
    }

    private func save(force: Bool = true) throws {
        guard force || Date().timeIntervalSince(lastSave) >= 1 else { return }
        try autoreleasepool {
            let directory = journalURL.deletingLastPathComponent()
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            // Leave room to save the paused state. The payload size only
            // matters on the destination, never on this volume.
            if journal.phase.active, Date().timeIntervalSince(lastJournalSpaceCheck) >= 2 {
                guard try journalCapacity(directory) >= 64 * 1024 * 1024 else { throw JournalSpaceLow() }
                lastJournalSpaceCheck = Date()
            }
            try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
            let file = try FileHandle(forWritingTo: journalURL)
            defer { try? file.close() }
            try file.synchronize()
        }
        lastSave = Date()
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
        // An unresponsive UI must not retain one full journal per progress tick.
        lock.lock()
        let needsDelivery = pendingSnapshot == nil
        pendingSnapshot = snapshot
        lock.unlock()
        guard needsDelivery else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let latest = self.pendingSnapshot
            self.pendingSnapshot = nil
            self.lock.unlock()
            if let latest { self.onUpdate?(latest) }
        }
    }

    private func run() throws {
        try checkPause()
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
        if journal.destinationVolumeID == nil { journal.destinationVolumeID = volume }
        try save()
        archives.removeAll()
        if journal.mode == .extract {
            for root in journal.roots.indices where !journal.roots[root].published {
                try checkPause()
                let source = journal.roots[root].source
                let identity = try TransferSourceIdentity.read(source)
                if let original = journal.roots[root].archiveIdentity, original != identity {
                    throw TransferFailure("ZIP-Quelle wurde verändert. Bitte einen neuen Entpackvorgang starten.")
                }
                journal.roots[root].archiveIdentity = identity
                archives[root] = try ZIPSource(url: source, root: root, checkCancellation: checkPause)
                guard try TransferSourceIdentity.read(source) == identity else { throw TransferFailure("ZIP-Quelle wurde während der Prüfung verändert.") }
            }
        }
        if !journal.scanned {
            var entries: [TransferEntry] = []
            for root in journal.roots.indices {
                try checkPause()
                if let archive = archives[root] { entries.append(contentsOf: archive.entries) }
                else { try scan(root: root, url: journal.roots[root].source, relative: "", into: &entries) }
            }
            journal.entries = entries
            journal.scanned = true
            try save()
        }
        try checkPause()
        // Never create a fresh staging area for a recovered job with data: an
        // unmounted/replaced disk must not silently become a new transfer.
        let marker = journal.stage.appendingPathComponent("owner")
        if fm.fileExists(atPath: journal.stage.path) {
            guard try kind(at: journal.stage) == .directory, try kind(at: marker) == .file,
                  try kind(at: journal.stage.appendingPathComponent("payload")) == .directory,
                  (try String(contentsOf: marker, encoding: .utf8)) == journal.id.uuidString else {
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
            try checkPause()
            let staged = journal.stage.appendingPathComponent("payload/\(root)")
            let target = journal.destination.appendingPathComponent(journal.roots[root].name)
            if journal.roots[root].publishing, !exists(staged), exists(target), journal.entries.filter({ $0.root == root && $0.kind == .file }).allSatisfy({ $0.digest != nil }) {
                guard let inode = journal.roots[root].publishedFileNumber,
                      (try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber)?.uint64Value == inode else {
                    throw TransferFailure("Zieldatei lässt sich dem unterbrochenen Transfer nicht eindeutig zuordnen.")
                }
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
        if (free < margin || free - margin < needed), !journal.forceSpace {
            journal.phase = .waitingForSpace
            journal.message = "Benötigt: \(Self.bytes(needed)) + 16 MB Reserve. Verfügbar: \(Self.bytes(free)). Trotzdem starten ist möglich."
            try save()
            return
        }
        let indicesByRoot = Dictionary(grouping: journal.entries.indices, by: { journal.entries[$0].root })
        for root in journal.roots.indices {
            try checkPause()
            guard let indices = indicesByRoot[root], !indices.isEmpty else {
                throw TransferFailure("Dateiliste im Transferzustand ist unvollständig.")
            }
            if !journal.roots[root].published {
                for index in indices {
                    try checkPause()
                    try autoreleasepool {
                        try processEntry(index, root: root)
                    }
                }
                // Recheck the complete source tree before publishing, including
                // new/deleted children and changed symbolic links.
                try validateSourceTree(root, indices: indices)
                for index in indices.reversed() where journal.entries[index].kind == .directory {
                    try checkPause()
                    let entry = journal.entries[index]
                    if let archive = archives[root] { try archive.applyAttributes(entry, to: journal.staged(entry)) }
                    else { try metadata(from: journal.source(entry), to: journal.staged(entry)) }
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
                    try validateSourceTree(root, indices: indices)
                    try checkPause()
                    journal.roots[root].removingSource = true
                    try save()
                    // Recoverable removal; publication and the intent are durable
                    // first. A restart after trashing can reconcile safely.
                    try checkPause()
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
            : (journal.mode == .extract ? "ZIP entpackt · CRC32 und SHA-256 geprüft. Archiv bleibt erhalten." : "Alle Dateien übertragen und mit SHA-256 geprüft.")
        // The terminal save in start() persists completion.
        // Retaining the tiny owner marker makes recovery unambiguous if the
        // final journal save was interrupted. Payload is empty after publication.
    }

    private func processEntry(_ index: Int, root: Int) throws {
        let entry = journal.entries[index]
        current = entry.relative.isEmpty ? journal.roots[root].source.lastPathComponent : entry.relative
        try validateStagingParents(entry)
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
            if let archive = archives[root] { try archive.applyAttributes(entry, to: target) }
            else { try metadata(from: journal.source(entry), to: target) }
            try save(force: false)
        case .file:
            if let archive = archives[root] { try extractFile(index, archive: archive) }
            else { try copyFile(index) }
        }
        emit()
    }

    private func scan(root: Int, url: URL, relative: String, into entries: inout [TransferEntry]) throws {
        try checkPause()
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let type = try kind(at: url, attributes: attrs)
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

    private func kind(at url: URL, attributes: [FileAttributeKey: Any]? = nil) throws -> TransferEntry.Kind {
        let attrs = try attributes ?? fm.attributesOfItem(atPath: url.path)
        switch attrs[.type] as? FileAttributeType {
        case .typeRegular: return .file
        case .typeDirectory: return .directory
        case .typeSymbolicLink: return .symlink
        default: throw TransferFailure("Nicht unterstützter Dateityp: \(url.lastPathComponent). Geräte, Sockets und FIFOs werden nicht kopiert.")
        }
    }

    private func unchanged(_ entry: TransferEntry) throws {
        if journal.mode == .extract {
            guard try TransferSourceIdentity.read(journal.roots[entry.root].source) == journal.roots[entry.root].archiveIdentity else {
                throw TransferFailure("ZIP-Quelle wurde seit Beginn verändert.")
            }
            return
        }
        let url = journal.source(entry)
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard try kind(at: url, attributes: attrs) == entry.kind,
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
            emit()
            guard try digest(target) == expected, try digest(source) == expected else {
                throw TransferFailure("Bereits geprüfte Daten wurden verändert: \(source.lastPathComponent)")
            }
            try unchanged(entry)
            try metadata(from: source, to: target)
            return
        }
        // APFS clones share extents until either copy changes. They avoid data
        // writes while keeping independent files; other filesystems stream below.
        if useClones, didWriteChunk == nil, !exists(target),
           clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 {
            journal.phase = .verifying
            journal.message = "APFS-Kopie erstellt · Inhalt wird geprüft."
            journal.entries[index].bytes = entry.size
            emit()
            let expected = try digest(source)
            guard try digest(target) == expected else { throw TransferFailure("Prüfsumme der APFS-Kopie stimmt nicht.") }
            try unchanged(entry)
            journal.entries[index].digest = expected
            try metadata(from: source, to: target)
            try save(force: false)
            return
        }
        // A crash may leave a complete, read-only payload before a batched
        // checkpoint. Validate it without requiring a writable handle.
        if let attributes = try? fm.attributesOfItem(atPath: target.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           (attributes[.size] as? NSNumber)?.int64Value == entry.size {
            journal.phase = .verifying
            let expected = try digest(source)
            guard try digest(target) == expected else { throw TransferFailure("Teilübertragung stimmt nicht mit der Quelle überein.") }
            try unchanged(entry)
            journal.entries[index].bytes = entry.size
            journal.entries[index].digest = expected
            try metadata(from: source, to: target)
            try save(force: false)
            return
        }
        let sourceFD = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard sourceFD >= 0 else { throw posix("Quelle öffnen") }
        let input = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? input.close() }
        var sourceInfo = stat()
        guard fstat(sourceFD, &sourceInfo) == 0, sourceInfo.st_mode & S_IFMT == S_IFREG,
              sourceInfo.st_ino == entry.fileNumber, sourceInfo.st_size == entry.size else {
            throw TransferFailure("Quelldatei wurde beim Öffnen ersetzt.")
        }
        let targetFD = open(target.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard targetFD >= 0 else { throw posix("Temporäre Datei öffnen") }
        let output = FileHandle(fileDescriptor: targetFD, closeOnDealloc: true)
        defer { try? output.close() }
        var targetInfo = stat()
        guard fstat(targetFD, &targetInfo) == 0, targetInfo.st_mode & S_IFMT == S_IFREG, targetInfo.st_nlink == 1 else {
            throw TransferFailure("Temporäre Datei ist keine unabhängige reguläre Datei.")
        }
        var offset = try output.seekToEnd()
        guard offset <= UInt64(entry.size) else {
            throw TransferFailure("Temporäre Datei ist größer als die Quelle. Daten bleiben zur Prüfung erhalten.")
        }
        // A journal can lag the disk after a crash. Validate every retained byte
        // against the source rather than trusting either recorded offset.
        journal.phase = .verifying
        current = source.lastPathComponent
        emit()
        try input.seek(toOffset: 0)
        try output.seek(toOffset: 0)
        var hasher = SHA256()
        let stream = buffer
        if offset > 0 {
            let retained = TransferBuffer()
            var verified: UInt64 = 0
            while verified < offset {
                try checkPause()
                let count = Int(min(UInt64(TransferBuffer.capacity), offset - verified))
                let a = try stream.read(from: sourceFD, count: count)
                let b = try retained.read(from: targetFD, count: count)
                guard a.count == count, b.count == count,
                      memcmp(a.baseAddress!, b.baseAddress!, count) == 0 else {
                    throw TransferFailure("Teilübertragung stimmt nicht mit der Quelle überein: \(source.lastPathComponent). Daten bleiben zur Prüfung erhalten.")
                }
                hasher.update(bufferPointer: a)
                verified += UInt64(count)
                emit()
            }
        }
        try output.truncate(atOffset: offset)
        journal.entries[index].bytes = Int64(offset)
        journal.phase = .copying
        journal.message = "Übertragung läuft · temporäre Daten bleiben bei Unterbrechungen erhalten."
        emit()
        var checkpoint = Date()
        do {
            while offset < UInt64(entry.size) {
                try checkPause()
                let count = Int(min(UInt64(TransferBuffer.capacity), UInt64(entry.size) - offset))
                let data = try stream.read(from: sourceFD, count: count)
                guard !data.isEmpty else { throw TransferFailure("Quelldatei wurde während des Lesens verkürzt.") }
                try TransferBuffer.write(data, to: targetFD)
                hasher.update(bufferPointer: data)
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
        emit()
        let expected = Self.hex(hasher.finalize())
        try verifyStream(source: source, target: target, expected: expected,
                         parallel: sourceInfo.st_dev != targetInfo.st_dev && entry.size >= 16 * 1024 * 1024)
        try unchanged(entry)
        // A crash before the next checkpoint is handled by the full-length
        // recovery path above, even if metadata made the payload read-only.
        journal.entries[index].digest = expected
        try metadata(from: source, to: target)
        try save(force: false)
    }

    /// On separate volumes we can re-read the card and the destination at
    /// the same time. Only the primary worker touches the journal or emits UI.
    private func verifyStream(source: URL, target: URL, expected: String, parallel: Bool) throws {
        if parallel {
            let comparison = SourceComparison()
            let sourceCheck = DispatchWorkItem { [self] in
                comparison.result = Result {
                    try TransferBuffer().digest(source, checkProgress: checkPause)
                }
            }
            DispatchQueue.global(qos: .utility).async(execute: sourceCheck)
            let destinationResult = Result { try digest(target) }
            // Join also on cancellation / read failure, before releasing the
            // worker gate or letting another transfer use either drive.
            sourceCheck.wait()
            guard try destinationResult.get() == expected else {
                throw TransferFailure("Prüfsumme stimmt nicht: \(source.lastPathComponent)")
            }
            guard try comparison.result?.get() == expected else {
                throw TransferFailure("Quelldatei hat sich während des Transfers verändert.")
            }
        } else {
            guard try digest(target) == expected else { throw TransferFailure("Prüfsumme stimmt nicht: \(source.lastPathComponent)") }
            guard try digest(source) == expected else { throw TransferFailure("Quelldatei hat sich während des Transfers verändert.") }
        }
    }

    /// One writer. Read only after DispatchWorkItem.wait() joins the worker.
    private final class SourceComparison {
        var result: Result<String, Error>?
    }

    private func validateStagingParents(_ entry: TransferEntry) throws {
        if entry.kind == .file, exists(journal.staged(entry)) {
            var info = stat()
            guard lstat(journal.staged(entry).path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw TransferFailure("Temporäre Datei wurde durch einen Link ersetzt.")
            }
        }
        var parent = journal.staged(entry).deletingLastPathComponent()
        while parent.path.hasPrefix(journal.stage.path + "/") || parent == journal.stage {
            guard try kind(at: parent) == .directory else { throw TransferFailure("Temporärer Ordner wurde durch einen Link ersetzt.") }
            if parent == journal.stage { break }
            parent.deleteLastPathComponent()
        }
    }

    private func extractFile(_ index: Int, archive: ZIPSource) throws {
        let entry = journal.entries[index]
        let target = journal.staged(entry)
        if let expected = entry.digest {
            journal.phase = .verifying
            guard try digest(target) == expected else { throw TransferFailure("Bereits entpackte Datei wurde verändert: \(entry.relative)") }
            try archive.applyAttributes(entry, to: target)
            return
        }
        // DEFLATE has no random-access checkpoint. Retain verified members and
        // restart only the interrupted member; never pretend to resume mid-stream.
        let fd = open(target.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw posix("ZIP-Zieldatei öffnen") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw TransferFailure("ZIP-Zieldatei ist keine unabhängige reguläre Datei.")
        }
        try output.truncate(atOffset: 0)
        journal.entries[index].bytes = 0
        journal.phase = .copying
        journal.message = "ZIP wird entpackt · abgeschlossene Dateien bleiben bei Unterbrechungen erhalten."
        emit()
        var hash = SHA256()
        do {
            try archive.extract(entry) { data in
                try checkPause()
                try data.withUnsafeBytes { bytes in
                    try TransferBuffer.write(bytes, to: fd)
                    hash.update(bufferPointer: bytes)
                }
                journal.entries[index].bytes += Int64(data.count)
                try didWriteChunk?(journal.entries[index].bytes)
                emit()
            }
            try output.synchronize()
        } catch { try? output.synchronize(); throw error }
        try unchanged(entry)
        journal.phase = .verifying
        emit()
        let expected = Self.hex(hash.finalize())
        guard try digest(target) == expected else { throw TransferFailure("Entpackte Datei stimmt nicht mit den ZIP-Daten überein.") }
        journal.entries[index].digest = expected
        try archive.applyAttributes(entry, to: target)
        try save(force: false)
    }

    private func digest(_ url: URL) throws -> String {
        try buffer.digest(url) {
            try checkPause()
            emit()
        }
    }

    private static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private func metadata(from: URL, to: URL) throws {
        // Resource forks, xattrs, ACLs, permissions and timestamps are part of
        // the copy. Failure is visible and prevents publication/source removal.
        guard copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW)) == 0 else {
            throw posix("Dateimetadaten übernehmen")
        }
    }

    private func validateSourceTree(_ root: Int, indices: [Int]) throws {
        if journal.mode == .extract {
            guard try TransferSourceIdentity.read(journal.roots[root].source) == journal.roots[root].archiveIdentity else {
                throw TransferFailure("ZIP-Quelle wurde während des Entpackens verändert.")
            }
            return
        }
        var actual: [TransferEntry] = []
        try scan(root: root, url: journal.roots[root].source, relative: "", into: &actual)
        guard actual.count == indices.count, zip(actual, indices).allSatisfy({ item, index in
            var original = journal.entries[index]
            original.bytes = 0
            original.digest = nil
            return item == original
        }) else { throw TransferFailure("Der Quellordner wurde verändert. Originale bleiben erhalten.") }
    }

    private func verifyRoot(_ root: Int, at target: URL) throws {
        let planned = journal.entries.filter { $0.root == root }
        var actual: [TransferEntry] = []
        try scan(root: root, url: target, relative: "", into: &actual)
        let expectedPaths = Dictionary(uniqueKeysWithValues: planned.map { ($0.relative, $0.kind) })
        guard actual.count == planned.count, actual.allSatisfy({ expectedPaths[$0.relative] == $0.kind }) else {
            throw TransferFailure("Veröffentlichter Ordner enthält fehlende oder unerwartete Einträge.")
        }
        for entry in planned {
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
        try checkPause()
        let source = journal.stage.appendingPathComponent("payload/\(root)")
        let target = journal.destination.appendingPathComponent(journal.roots[root].name)
        // RENAME_EXCL provides the no-overwrite guarantee even if another app
        // creates the chosen target name after preflight.
        journal.roots[root].publishedFileNumber = (try fm.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        journal.roots[root].publishing = true
        try save()
        try checkPause()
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
        var rootNames = Set<String>()
        for root in journal.roots {
            guard rootNames.insert(root.name.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  root.source.isFileURL, !root.name.isEmpty, root.name != ".", root.name != "..", !root.name.contains("/"), !root.name.contains("\0") else {
                throw TransferFailure("Ungültiger Transferpfad.")
            }
        }
        var paths = Set<String>()
        var total: Int64 = 0
        for entry in journal.entries {
            guard paths.insert("\(entry.root)/\(entry.relative)").inserted,
                  entry.size <= Int64.max - total,
                  journal.roots.indices.contains(entry.root), entry.size >= 0, entry.bytes >= 0,
                  entry.bytes <= entry.size, entry.kind != .symlink || entry.link != nil,
                  !entry.relative.hasPrefix("/"),
                  !entry.relative.contains("\0"),
                  !entry.relative.split(separator: "/", omittingEmptySubsequences: false).contains(".."),
                  !entry.relative.split(separator: "/").contains(".") else {
                throw TransferFailure("Ungültiger Eintrag im Transferzustand.")
            }
            total += entry.size
        }
    }

    private func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
    private func posix(_ action: String) -> Error {
        let code = errno
        return TransferFailure("\(action): \(String(cString: strerror(code))). Teilübertragung bleibt erhalten.")
    }
    static func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
