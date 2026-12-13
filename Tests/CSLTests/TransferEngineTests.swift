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

    func testCancelMoveDuringWriteKeepsOriginalAndCannotResume() throws {
        let url = try file()
        let original = try Data(contentsOf: url)
        let engine = TransferEngine(journal: job([url], mode: .move), journalURL: stateURL)
        engine.trash = { _ in XCTFail("Cancelled move touched the original") }
        engine.didWriteChunk = { [weak engine] _ in
            engine?.pause()
            engine?.cancel()
            engine?.cancel()
        }
        engine.start()
        engine.waitUntilStopped()
        let stopped = try saved()
        XCTAssertEqual(stopped.phase, .cancelled, stopped.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stopped.stage.path))
        XCTAssertEqual(try Data(contentsOf: url), original)
        engine.start()
        engine.waitUntilStopped()
        XCTAssertEqual(try run(stopped).phase, .cancelled)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    func testCancelCopyKeepsPublishedRootsAndRemovesPartialTree() throws {
        let first = try file("first", megabytes: 1)
        let folder = source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("a"), withDestinationURL: first)
        let second = try file("folder/b")
        let engine = TransferEngine(journal: job([first, folder]), journalURL: stateURL)
        engine.didWriteChunk = { [weak engine] bytes in
            if bytes > 1024 * 1024 { engine?.cancel() }
        }
        engine.start()
        engine.waitUntilStopped()
        let stopped = try saved()
        XCTAssertEqual(stopped.phase, .cancelled, stopped.message)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["first"])
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("first")), try Data(contentsOf: first))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testCancelPausedJobRequiresOwnerAndCanRetryCleanupAfterRestart() throws {
        let url = try file()
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { [weak engine] _ in engine?.pause() }
        engine.start()
        engine.waitUntilStopped()
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused)
        let marker = paused.stage.appendingPathComponent("owner")
        try UUID().uuidString.write(to: marker, atomically: true, encoding: .utf8)
        engine.cancel()
        engine.waitUntilStopped()
        let pending = try saved()
        XCTAssertEqual(pending.phase, .cleanupRequired)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paused.staged(paused.entries[0]).path))
        XCTAssertEqual(try run(pending).phase, .cleanupRequired)
        try pending.id.uuidString.write(to: marker, atomically: true, encoding: .utf8)
        let retry = TransferEngine(journal: pending, journalURL: stateURL)
        retry.cancel()
        retry.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paused.stage.path))
    }

    func testCancelFailedMoveAfterPublicationKeepsBothCopies() throws {
        let url = try file(megabytes: 1)
        let engine = TransferEngine(journal: job([url], mode: .move), journalURL: stateURL)
        engine.trash = { _ in throw TransferFailure("Simulated unavailable Trash") }
        engine.start()
        engine.waitUntilStopped()
        let failed = try saved()
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertTrue(failed.roots[0].published)
        engine.trash = { _ in XCTFail("Cancellation retried the move") }
        engine.cancel()
        engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .cancelled)
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: destination.appendingPathComponent("file.dat")))
    }

    func testCancelNeverFollowsReplacedPayloadParent() throws {
        let url = try file()
        let original = try Data(contentsOf: url)
        let engine = TransferEngine(journal: job([source]), journalURL: stateURL)
        engine.didWriteChunk = { [weak engine] _ in engine?.pause() }
        engine.start()
        engine.waitUntilStopped()
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused)
        let parent = paused.stage.appendingPathComponent("payload/0")
        try FileManager.default.moveItem(at: parent, to: temporary.appendingPathComponent("displaced"))
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: source)
        engine.cancel()
        engine.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .cleanupRequired)
        XCTAssertEqual(try Data(contentsOf: url), original)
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

    func testJournalSpaceGuardPausesBeforeWritesAndAllowsResume() throws {
        let source = try file(megabytes: 1)
        let engine = TransferEngine(journal: job([source]), journalURL: stateURL)
        engine.journalCapacity = { _ in 32 * 1024 * 1024 }
        engine.start(forceSpace: true)
        engine.waitUntilStopped()
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertTrue(paused.message.contains("Transferprotokoll"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paused.stage.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let retry = TransferEngine(journal: paused, journalURL: stateURL)
        retry.journalCapacity = { _ in 10 * 1024 * 1024 * 1024 }
        retry.start()
        retry.waitUntilStopped()
        XCTAssertEqual(try saved().phase, .completed)
    }

    func testJournalDoesNotReservePayloadSizeOnSystemDisk() throws {
        let source = try file(megabytes: 0)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 32 * 1024 * 1024 * 1024)
        try handle.close()
        let engine = TransferEngine(journal: job([source]), journalURL: stateURL)
        engine.journalCapacity = { _ in 10 * 1024 * 1024 * 1024 }
        engine.capacity = { url in
            XCTAssertEqual(url.path, self.destination.path)
            return 128 * 1024 * 1024 * 1024
        }
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start()
        engine.waitUntilStopped()
        engine.didWriteChunk = nil
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused, paused.message)
        XCTAssertEqual(paused.copied, 1024 * 1024)
        XCTAssertLessThan(try Data(contentsOf: stateURL).count, 16 * 1024)
        XCTAssertTrue(try Data(contentsOf: paused.staged(paused.entries[0])).allSatisfy { $0 == 0 })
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

    func testClonedCopyRemainsIndependentWhenSourceChanges() throws {
        let url = try file(megabytes: 2)
        let original = try Data(contentsOf: url)
        let final = try run(job([url]))
        XCTAssertEqual(final.phase, .completed, final.message)
        let target = destination.appendingPathComponent(url.lastPathComponent)
        let sourceID = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        let targetID = try FileManager.default.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
        XCTAssertNotEqual(sourceID, targetID)
        try Data("changed after copy".utf8).write(to: url)
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testReplacementWithIdenticalContentCannotMasqueradeAsPublishedRoot() throws {
        let url = try file(megabytes: 1)
        var final = try run(job([url]))
        let target = destination.appendingPathComponent(url.lastPathComponent)
        // Keep the original inode alive so the filesystem cannot reuse it.
        try FileManager.default.moveItem(at: target, to: destination.appendingPathComponent("original"))
        try Data(contentsOf: url).write(to: target)
        final.roots[0].published = false
        final.phase = .copying
        let result = try run(final)
        XCTAssertEqual(result.phase, .failed)
        XCTAssertTrue(result.message.contains("zuordnen"))
    }

    func testUnexpectedPublishedChildStopsMoveBeforeRemovingOriginal() throws {
        let folder = source.appendingPathComponent("Folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("data".utf8).write(to: folder.appendingPathComponent("file"))
        var final = try run(job([folder]))
        try Data("foreign".utf8).write(to: destination.appendingPathComponent("Folder/extra"))
        final.mode = .move
        final.phase = .paused
        let result = try run(final)
        XCTAssertEqual(result.phase, .failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testHardLinkedPartialCannotModifyAnUnrelatedFile() throws {
        let url = try file(megabytes: 4)
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        let partial = paused.staged(paused.entries[0])
        let outside = destination.appendingPathComponent("outside")
        try FileManager.default.linkItem(at: partial, to: outside)
        let original = try Data(contentsOf: outside)
        let final = try run(paused)
        XCTAssertEqual(final.phase, .failed)
        XCTAssertEqual(try Data(contentsOf: outside), original)
    }

    func testSymlinkedStagingRootFailsWithoutTouchingExternalFolder() throws {
        let url = try file(megabytes: 4)
        let engine = TransferEngine(journal: job([url]), journalURL: stateURL)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        let relocated = destination.appendingPathComponent("relocated")
        try FileManager.default.moveItem(at: paused.stage, to: relocated)
        try FileManager.default.createSymbolicLink(at: paused.stage, withDestinationURL: relocated)
        let final = try run(paused)
        XCTAssertEqual(final.phase, .failed)
        XCTAssertFalse(final.roots[0].published)
    }

    func testZeroLengthAndManySmallFiles() throws {
        let folder = source.appendingPathComponent("small")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for number in 0..<120 { try Data(repeating: UInt8(number), count: number).write(to: folder.appendingPathComponent("\(number)")) }
        let final = try run(job([folder]))
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertEqual(final.entries.filter { $0.kind == .file && $0.digest != nil }.count, 120)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("small/119")), Data(repeating: 119, count: 119))
    }

}
