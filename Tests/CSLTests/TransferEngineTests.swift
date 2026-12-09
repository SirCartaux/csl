import XCTest
import Darwin
@testable import CSL

final class TransferEngineTests: XCTestCase {
    private var temporary: URL!
    private var source: URL { temporary.appendingPathComponent("source") }
    private var destination: URL { temporary.appendingPathComponent("destination") }
    private var stateURL: URL { temporary.appendingPathComponent("job.csltransfer") }

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("CSL-TransferTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temporary) }

    private func file(_ name: String = "file.dat", megabytes: Int = 5) throws -> URL {
        let url = source.appendingPathComponent(name)
        // Non-uniform data makes prefix/offset mistakes observable.
        var block = Data(count: 1024 * 1024)
        for index in block.indices { block[index] = UInt8(truncatingIfNeeded: index &* 37 &+ index / 251) }
        try (0..<megabytes).reduce(into: Data()) { result, _ in result.append(block) }.write(to: url)
        return url
    }
    private func job(_ urls: [URL], mode: TransferMode = .copy) -> TransferJournal {
        TransferJournal(mode: mode, destination: destination, roots: urls.map { TransferRoot(source: $0, name: $0.lastPathComponent) })
    }
    private func saved() throws -> TransferJournal { try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: stateURL)) }
    @discardableResult private func run(_ job: TransferJournal, force: Bool = false) throws -> TransferJournal {
        let engine = TransferEngine(journal: job, journalURL: stateURL)
        engine.start(forceSpace: force); engine.waitUntilStopped()
        return try saved()
    }

    func testCopyChecksumsDataAndPreservesSource() throws {
        let url = try file()
        let final = try run(job([url]))
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertEqual(final.copied, final.total)
        XCTAssertNotNil(final.entries.first?.digest)
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: destination.appendingPathComponent(url.lastPathComponent)))
    }

    func testPauseAndResumeAcrossEngineRestartRetainsOffset() throws {
        let url = try file(megabytes: 8)
        let original = job([url])
        let engine = TransferEngine(journal: original, journalURL: stateURL)
        engine.didWriteChunk = { bytes in if bytes >= 2 * 1024 * 1024 { engine.pause() } }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused, paused.message)
        XCTAssertEqual(paused.copied, 2 * 1024 * 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("file.dat").path))
        var firstWrite: Int64?
        let resumed = TransferEngine(journal: paused, journalURL: stateURL)
        resumed.didWriteChunk = { if firstWrite == nil { firstWrite = $0 } }
        resumed.start(); resumed.waitUntilStopped()
        let final = try saved()
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertEqual(firstWrite, 3 * 1024 * 1024)
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: destination.appendingPathComponent("file.dat")))
    }

    func testLowSpaceRequiresExplicitOverrideAndCanBeRechecked() throws {
        let url = try file(megabytes: 1)
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.capacity = { _ in 0 }
        engine.start(); engine.waitUntilStopped()
        let waiting = try saved()
        XCTAssertEqual(waiting.phase, .waitingForSpace)
        XCTAssertEqual(waiting.copied, 0)
        engine.start(forceSpace: true); engine.waitUntilStopped()
        let final = try saved()
        XCTAssertEqual(final.phase, .completed, final.message)
    }

    func testWriteFailureKeepsPartialDataAndCanResume() throws {
        let url = try file()
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)) }
        engine.start(); engine.waitUntilStopped()
        let failed = try saved()
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(failed.copied, 1024 * 1024)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.staged(failed.entries[0]).path))
        XCTAssertEqual(try run(failed).phase, .completed)
    }

    func testCorruptPartialDataStopsWithoutPublishingOrDeletingSource() throws {
        let url = try file()
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        let handle = try FileHandle(forWritingTo: paused.staged(paused.entries[0]))
        try handle.write(contentsOf: Data([0xff, 0xee, 0xdd])); try handle.close()
        let failed = try run(paused)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertTrue(failed.message.contains("stimmt nicht"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("file.dat").path))
    }

    func testConcurrentDestinationConflictNeverOverwrites() throws {
        let url = try file()
        let target = destination.appendingPathComponent("file.dat")
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in
            if !FileManager.default.fileExists(atPath: target.path) { try Data("other app".utf8).write(to: target) }
        }
        engine.start(); engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .failed)
        XCTAssertEqual(try String(contentsOf: target), "other app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testDirectoryIncludesHiddenFilesEmptyFoldersAndDoesNotFollowSymlinks() throws {
        let folder = source.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "../../outside")
        let final = try run(job([folder]))
        XCTAssertEqual(final.phase, .completed, final.message)
        let target = destination.appendingPathComponent("Folder")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent(".hidden")), "hidden")
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("empty").path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.appendingPathComponent("link").path), "../../outside")
    }

    func testChangedSourcePreventsResume() throws {
        let url = try file()
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        try Data("changed".utf8).write(to: url)
        let result = try run(paused)
        XCTAssertEqual(result.phase, .failed)
        XCTAssertTrue(result.message.contains("verändert"))
        XCTAssertFalse(result.roots[0].published)
    }

    func testSourceTreeChangeDuringCopyPreventsPublication() throws {
        let folder = source.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let data = try file()
        try FileManager.default.moveItem(at: data, to: folder.appendingPathComponent("file.dat"))
        let engine = TransferEngine(journal: job([folder]), journalURL: stateURL)
        engine.didWriteChunk = { _ in try Data("new".utf8).write(to: folder.appendingPathComponent("new.txt")) }
        engine.start(); engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .failed)
        XCTAssertFalse(try saved().roots[0].published)
    }

    func testCrashBetweenPublishAndJournalSaveReconcilesVerifiedDestination() throws {
        let url = try file(megabytes: 1)
        var final = try run(job([url]))
        final.roots[0].published = false
        final.phase = .copying
        XCTAssertTrue(final.roots[0].publishing)
        XCTAssertEqual(try run(final).phase, .completed)
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: destination.appendingPathComponent("file.dat")))
    }

    func testAnExistingEmptyDirectoryIsNeverMistakenForOurPublishedPayload() throws {
        let folder = source.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: destination.appendingPathComponent("empty"), withIntermediateDirectories: false)
        let final = try run(job([folder]))
        XCTAssertEqual(final.phase, .failed)
        XCTAssertFalse(final.roots[0].published)
    }

    func testMissingPartialDataDoesNotSilentlyRestartFromZero() throws {
        let url = try file()
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        try FileManager.default.removeItem(at: paused.stage)
        XCTAssertEqual(try run(paused).phase, .failed)
    }
    func testMovePublishesVerifiedDataBeforeRecoverableRemoval() throws {
        let url = try file(megabytes: 1)
        let expected = try Data(contentsOf: url)
        let engine = TransferEngine(journal: job([url], mode: .move), journalURL: stateURL)
        var removed = false
        engine.trash = { source in
            XCTAssertEqual(try Data(contentsOf: self.destination.appendingPathComponent("file.dat")), expected)
            XCTAssertTrue(try self.saved().roots[0].published)
            XCTAssertTrue(try self.saved().roots[0].removingSource)
            try FileManager.default.removeItem(at: source)
            removed = true
        }
        engine.start(); engine.waitUntilStopped()
        XCTAssertTrue(removed)
        XCTAssertEqual(try saved().phase, .completed)
        XCTAssertTrue(try saved().roots[0].sourceTrashed)
    }

    func testFailedSourceRemovalLeavesVerifiedCopyAndOriginalRecoverable() throws {
        let url = try file(megabytes: 1)
        let engine = TransferEngine(journal: job([url], mode: .move), journalURL: stateURL)
        engine.trash = { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }
        engine.start(); engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .failed)
        XCTAssertTrue(try saved().roots[0].published)
        XCTAssertFalse(try saved().roots[0].sourceTrashed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: destination.appendingPathComponent("file.dat")))
    }

    func testCrashAfterRemovingOriginalCanCompleteWithoutRepeatingRemoval() throws {
        let url = try file(megabytes: 1)
        let engine = TransferEngine(journal: job([url], mode: .move), journalURL: stateURL)
        engine.trash = { source in
            try FileManager.default.removeItem(at: source)
            throw TransferFailure("Simulierter Prozessabbruch nach Entfernen des Originals")
        }
        engine.start(); engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .failed)
        let final = try run(saved())
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertTrue(final.roots[0].sourceTrashed)
    }

    func testDifferentDestinationVolumeIsRejected() throws {
        let url = try file(megabytes: 1)
        var journal = job([url])
        journal.destinationVolumeID = "another-volume"
        let final = try run(journal)
        XCTAssertEqual(final.phase, .failed)
        XCTAssertTrue(final.message.contains("anderes Laufwerk"))
    }

    func testReadOnlyVerifiedPayloadCanResumeAfterPublishConflict() throws {
        let url = try file(megabytes: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let target = destination.appendingPathComponent("file.dat")
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in try Data("conflict".utf8).write(to: target) }
        engine.start(); engine.waitUntilStopped()
        let failed = try saved()
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertNotNil(failed.entries[0].digest)
        try FileManager.default.removeItem(at: target)
        let final = try run(failed)
        XCTAssertEqual(final.phase, .completed, final.message)
        let mode = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual((mode?.intValue ?? 0) & 0o777, 0o444)
    }

}
