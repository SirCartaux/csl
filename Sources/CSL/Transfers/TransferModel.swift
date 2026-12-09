import Foundation

// The journal is deliberately versioned, plain JSON. Partial data lives on the
// destination volume, so publication can use an atomic, exclusive rename.
enum TransferPhase: String, Codable {
    case preparing, waitingForSpace, copying, verifying, paused, failed, completed
    var title: String {
        switch self {
        case .preparing: return "Wird vorbereitet"
        case .waitingForSpace: return "Speicherplatz prüfen"
        case .copying: return "Wird übertragen"
        case .verifying: return "Daten werden geprüft"
        case .paused: return "Pausiert · fortsetzbar"
        case .failed: return "Unterbrochen · fortsetzbar"
        case .completed: return "Übertragung abgeschlossen"
        }
    }
    var active: Bool { self == .preparing || self == .copying || self == .verifying }
}

enum TransferMode: String, Codable { case copy, move }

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
    var total: Int64 { entries.reduce(0) { $0 + $1.size } }
    var copied: Int64 { entries.reduce(0) { $0 + $1.bytes } }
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
