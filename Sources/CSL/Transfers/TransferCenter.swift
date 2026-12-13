import AppKit

/// One queue across jobs avoids competing disk writers. Recovery always waits
/// for explicit Resume; attaching a drive never starts IO unexpectedly.
final class TransferCenter {
    static let shared = TransferCenter()
    private(set) var snapshots: [TransferSnapshot] = []
    private var engines: [UUID: TransferEngine] = [:]
    private var pending: [UUID] = []
    private(set) var activeID: UUID?
    var onChange: (() -> Void)?
    var onStart: ((UUID) -> Void)?
    private let directory: URL

    init(directory: URL = AppPaths.baseDirectory.appendingPathComponent("transfers", isDirectory: true)) {
        self.directory = directory
    }

    func restore() {
        guard engines.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where url.pathExtension == "csltransfer" {
                do {
                    var journal = try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: url))
                    guard journal.version == 1 else { continue }
                    if journal.phase.canStart {
                        journal.phase = .paused
                        journal.message = "Gespeicherter Transfer. Quelle und Ziellaufwerk verbinden, dann fortsetzen."
                    }
                    attach(journal, at: url)
                } catch { Log.always("Transferjournal konnte nicht gelesen werden: \(url.lastPathComponent): \(error)") }
            }
            snapshots.sort { $0.journal.created > $1.journal.created }
            onChange?()
        } catch { Log.always("Transferverzeichnis nicht verfügbar: \(error)") }
    }

    func begin(sources: [URL], destination: URL, mode: TransferMode) throws {
        let fm = FileManager.default
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        guard fm.isWritableFile(atPath: target.path),
              (try fm.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType) == .typeDirectory else {
            throw TransferFailure("Ziel ist nicht verfügbar oder nicht beschreibbar.")
        }
        // Keep an explicitly selected symlink itself; only canonicalize parent.
        let normalized = sources.map { $0.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent($0.lastPathComponent) }
        let unique = Array(Set(normalized)).sorted { $0.path < $1.path }
        // Search only the selected parents, not every pair of selected files.
        let selected = Set(unique.map(\.path))
        let roots = unique.filter { url in
            var parent = url.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                if selected.contains(parent.path),
                   (try? fm.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType) == .typeDirectory {
                    return false
                }
                parent.deleteLastPathComponent()
            }
            return true
        }
        guard !roots.isEmpty else { throw TransferFailure("Bitte Dateien oder Ordner auswählen.") }
        var used = Set<String>()
        var plans: [TransferRoot] = []
        for source in roots {
            let isDirectory = (try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType) == .typeDirectory
            guard source.path != "/", !(isDirectory && (target == source || target.path.hasPrefix(source.path + "/"))) else {
                throw TransferFailure("Ein Ordner kann nicht in sich selbst übertragen werden.")
            }
            if mode == .move && source.deletingLastPathComponent() == target { continue }
            if mode == .extract {
                guard source.pathExtension.lowercased() == "zip", !isDirectory else { throw TransferFailure("Zum Entpacken bitte ZIP-Dateien auswählen.") }
                _ = try TransferSourceIdentity.read(source)
            }
            var name = mode == .extract ? source.deletingPathExtension().lastPathComponent : source.lastPathComponent
            if name.isEmpty || name == "." || name == ".." { name = "Archiv" }
            let ext = mode == .extract ? "" : source.pathExtension
            let stem = ext.isEmpty || isDirectory ? name : source.deletingPathExtension().lastPathComponent
            var number = 1
            while used.contains(name.lowercased()) || (try? fm.attributesOfItem(atPath: target.appendingPathComponent(name).path)) != nil {
                let suffix = number == 1 ? " Kopie" : " Kopie \(number)"
                name = stem + suffix + (ext.isEmpty || isDirectory ? "" : "." + ext)
                number += 1
            }
            used.insert(name.lowercased())
            plans.append(TransferRoot(source: source, name: name))
        }
        guard !plans.isEmpty else { throw TransferFailure("Die Dateien befinden sich bereits im Zielordner.") }
        let journal = TransferJournal(mode: mode, destination: target, roots: plans)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(journal.id.uuidString + ".csltransfer")
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
        attach(journal, at: url)
        resume(journal.id)
        onChange?()
    }

    private func attach(_ journal: TransferJournal, at url: URL) {
        let engine = TransferEngine(journal: journal, journalURL: url)
        engines[journal.id] = engine
        snapshots.insert(TransferSnapshot(journal: journal), at: 0)
        engine.onUpdate = { [weak self] snapshot in
            guard let self, let index = self.snapshots.firstIndex(where: { $0.journal.id == snapshot.journal.id }) else { return }
            // A progress or pause event queued before the click may still be
            // awaiting delivery. Keep the queue blocked until cleanup finishes.
            if self.snapshots[index].journal.phase == .cancelling,
               snapshot.journal.phase.canStart { return }
            self.snapshots[index] = snapshot
            if !snapshot.journal.phase.active, self.activeID == snapshot.journal.id {
                self.activeID = nil
                self.startNext()
            }
            self.onChange?()
        }
    }

    func resume(_ id: UUID, forceSpace: Bool = false) {
        guard let engine = engines[id], !engine.isRunning,
              let index = snapshots.firstIndex(where: { $0.journal.id == id }), snapshots[index].journal.phase.canStart else { return }
        snapshots[index].journal.forceSpace = forceSpace
        if !pending.contains(id) { pending.append(id) }
        snapshots[index].journal.phase = .paused
        snapshots[index].journal.message = "In der Warteschlange · startet nach dem laufenden Transfer."
        startNext()
        onChange?()
    }

    private func startNext() {
        guard activeID == nil, !pending.isEmpty else { return }
        let id = pending.removeFirst()
        guard let snapshot = snapshots.first(where: { $0.journal.id == id }), snapshot.journal.phase.canStart else { startNext(); return }
        activeID = id
        if let index = snapshots.firstIndex(where: { $0.journal.id == id }) {
            snapshots[index].journal.phase = .preparing
            snapshots[index].journal.message = "Dateien und Ziel werden geprüft."
        }
        onStart?(id)
        engines[id]?.start(forceSpace: snapshot.journal.forceSpace)
    }

    func pause(_ id: UUID) {
        guard let index = snapshots.firstIndex(where: { $0.journal.id == id }), snapshots[index].journal.phase.canStart else { return }
        pending.removeAll { $0 == id }
        engines[id]?.pause()
        if activeID != id {
            snapshots[index].journal.message = "Pausiert. Bereit zum Fortsetzen."
            onChange?()
        }
    }

    func cancel(_ id: UUID) {
        guard let engine = engines[id], let index = snapshots.firstIndex(where: { $0.journal.id == id }),
              snapshots[index].journal.phase.canCancel else { return }
        pending.removeAll { $0 == id }
        snapshots[index].journal.phase = .cancelling
        snapshots[index].journal.message = "Temporäre Daten werden entfernt."
        snapshots[index].speed = 0
        engine.cancel()
        onChange?()
    }

    func shutdown() {
        pending.removeAll()
        for engine in engines.values { engine.pause() }
        // Finish the current chunk/checkpoint before the process exits.
        for engine in engines.values { engine.waitUntilStopped() }
    }
}
