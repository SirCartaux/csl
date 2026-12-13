import Foundation

// The journal is deliberately versioned, plain JSON. Partial data lives on the
// destination volume, so publication can use an atomic, exclusive rename.
enum TransferPhase: String, Codable {
    case preparing, waitingForSpace, copying, verifying, paused, failed, completed
    case cancelling, cleanupRequired, cancelled
    var title: String {
        switch self {
        case .preparing: return "Wird vorbereitet"
        case .waitingForSpace: return "Speicherplatz prüfen"
        case .copying: return "Wird übertragen"
        case .verifying: return "Daten werden geprüft"
        case .paused: return "Pausiert · fortsetzbar"
        case .failed: return "Unterbrochen · fortsetzbar"
        case .completed: return "Übertragung abgeschlossen"
        case .cancelling: return "Wird abgebrochen"
        case .cleanupRequired: return "Aufräumen ausstehend"
        case .cancelled: return "Abgebrochen"
        }
    }
    var active: Bool { self == .preparing || self == .copying || self == .verifying }
    var finished: Bool { self == .completed || self == .cancelled }
    var canStart: Bool { !finished && self != .cancelling && self != .cleanupRequired }
    var canCancel: Bool { canStart || self == .cleanupRequired }
}

enum TransferMode: String, Codable {
    case copy, move, extract
    var title: String {
        switch self { case .copy: return "Kopieren"; case .move: return "Verschieben"; case .extract: return "Entpacken" }
    }
}

struct TransferSourceIdentity: Codable, Equatable {
    let size: UInt64
    let inode: UInt64
    let modified: Date
    static func read(_ url: URL) throws -> Self {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date else {
            throw TransferFailure("ZIP-Quelle ist keine reguläre Datei.")
        }
        return Self(size: size.uint64Value, inode: inode.uint64Value, modified: modified)
    }
}

struct TransferEntry: Codable, Equatable {
    enum Kind: String, Codable { case file, directory, symlink }
    var root: Int
    var relative: String
    var kind: Kind
    var size: Int64
    var modified: Date
    var fileNumber: UInt64
    var link: String?
    var bytes: Int64 = 0
    var digest: String?
}

struct TransferRoot: Codable {
    var source: URL
    var name: String
    var publishing = false
    var published = false
    var removingSource = false
    var sourceTrashed = false
    var archiveIdentity: TransferSourceIdentity?
    // Inode of the staged root, persisted BEFORE publication; a same-name
    // unrelated file must never be accepted after an interrupted rename.
    var publishedFileNumber: UInt64?
}

struct TransferJournal: Codable {
    var version = 1
    var id = UUID()
    var created = Date()
    var mode: TransferMode
    var destination: URL
    var roots: [TransferRoot]
    var entries: [TransferEntry] = []
    var scanned = false
    var phase: TransferPhase = .preparing
    var message = "Dateien und Ziel werden geprüft."
    var available: Int64?
    var forceSpace = false
    var destinationVolumeID: String?
    var elapsed: TimeInterval = 0
    var total: Int64 { sum(\.size) }
    var copied: Int64 { sum(\.bytes) }
    // Recovery UI must remain usable even when a journal is corrupt. The
    // worker validates exact bounds before performing any filesystem writes.
    private func sum(_ keyPath: KeyPath<TransferEntry, Int64>) -> Int64 {
        entries.reduce(0) { total, entry in
            let (value, overflow) = total.addingReportingOverflow(max(0, entry[keyPath: keyPath]))
            return overflow ? Int64.max : value
        }
    }
    var stage: URL { destination.appendingPathComponent(".csl-transfer-\(id.uuidString)", isDirectory: true) }
    func staged(_ entry: TransferEntry) -> URL {
        let root = stage.appendingPathComponent("payload/\(entry.root)")
        return entry.relative.isEmpty ? root : root.appendingPathComponent(entry.relative)
    }
    func source(_ entry: TransferEntry) -> URL {
        let root = roots[entry.root].source
        return entry.relative.isEmpty ? root : root.appendingPathComponent(entry.relative)
    }
}

struct TransferSnapshot {
    var journal: TransferJournal
    var speed: Double = 0
    var samples: [Double] = []
    var current = ""
    var fraction: Double {
        journal.phase == .completed ? 1 : (journal.total > 0 ? min(1, Double(journal.copied) / Double(journal.total)) : 0)
    }
    var remaining: TimeInterval? {
        speed > 0 && journal.copied < journal.total ? Double(journal.total - journal.copied) / speed : nil
    }
    var finishedFiles: Int { journal.entries.filter { $0.kind != .directory && $0.digest != nil }.count }
    var fileCount: Int { journal.entries.filter { $0.kind != .directory }.count }
}

struct TransferFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension Notification.Name {
    static let cslOpenTransfers = Notification.Name("csl.openTransfers")
}
