import XCTest
import ZIPFoundation
import Darwin
@testable import CSL

final class ZIPTransferTests: XCTestCase {
    private var temporary: URL!
    private var destination: URL { temporary.appendingPathComponent("destination") }
    private var state: URL { temporary.appendingPathComponent("job.csltransfer") }
    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("CSL-ZIPTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: temporary) }

    private func archive(_ items: [(String, Data, Entry.EntryType)], compressed: Bool = true) throws -> URL {
        let url = temporary.appendingPathComponent(UUID().uuidString + ".zip")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data, type) in items {
            try archive.addEntry(with: path, type: type, uncompressedSize: Int64(data.count),
                                 compressionMethod: compressed ? .deflate : .none) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return url
    }
    private func job(_ url: URL) -> TransferJournal {
        TransferJournal(mode: .extract, destination: destination, roots: [TransferRoot(source: url, name: "Extracted")])
    }
    private func saved() throws -> TransferJournal { try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: state)) }
    private func run(_ journal: TransferJournal) throws -> TransferJournal {
        let engine = TransferEngine(journal: journal, journalURL: state)
        engine.start(); engine.waitUntilStopped()
        return try saved()
    }
    private func text(_ value: String) -> Data { Data(value.utf8) }
    private func target(_ name: String) -> URL { destination.appendingPathComponent("Extracted/" + name) }

    func testStreamingExtractIncludesHiddenUnicodeEmptyAndSafeLinks() throws {
        let data = Data((0..<2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let zip = try archive([("folder/Grüße.txt", data, .file), (".hidden", text("secret"), .file),
                               ("empty/", Data(), .directory), ("zero", Data(), .file),
                               ("folder/link", text("../.hidden"), .symlink)])
        let result = try run(job(zip))
        XCTAssertEqual(result.phase, .completed, result.message)
        XCTAssertEqual(try Data(contentsOf: target("folder/Grüße.txt")), data)
        XCTAssertEqual(try Data(contentsOf: target(".hidden")), text("secret"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target("empty").path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target("folder/link").path), "../.hidden")
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        XCTAssertTrue(result.entries.filter { $0.kind == .file }.allSatisfy { $0.digest != nil })
    }

    func testCancelExtractionRemovesUnpublishedTreeAndPreservesArchive() throws {
        let zip = try archive([("a.txt", text("done"), .file), ("folder/b.bin", Data(repeating: 93, count: 4_000_000), .file)])
        let before = try Data(contentsOf: zip)
        let engine = TransferEngine(journal: job(zip), journalURL: state)
        engine.didWriteChunk = { [weak engine] bytes in if bytes >= 1_000_000 { engine?.cancel() } }
        engine.start()
        engine.waitUntilStopped()
        let stopped = try saved()
        XCTAssertEqual(stopped.phase, .cancelled, stopped.message)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: zip), before)
    }

    func testPauseRetainsVerifiedMembersAndRestartsOnlyIncompleteMember() throws {
        let zip = try archive([("a.txt", text("finished"), .file), ("b.bin", Data(repeating: 93, count: 4_000_000), .file)])
        let engine = TransferEngine(journal: job(zip), journalURL: state)
        engine.didWriteChunk = { bytes in if bytes >= 1_000_000 { engine.pause() } }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        XCTAssertEqual(paused.phase, .paused, paused.message)
        XCTAssertNotNil(paused.entries.first { $0.relative == "a.txt" }?.digest)
        XCTAssertNil(paused.entries.first { $0.relative == "b.bin" }?.digest)
        let result = try run(paused)
        XCTAssertEqual(result.phase, .completed, result.message)
        XCTAssertEqual(try Data(contentsOf: target("b.bin")), Data(repeating: 93, count: 4_000_000))
    }

    func testTraversalAbsolutePathsAndCollisionsFailBeforePublication() throws {
        for members in [["../escape"], ["/absolute"], ["a/../../escape"], ["A.txt", "a.txt"], ["a", "a/child"], ["é", "e\u{301}"]] {
            let zip = try archive(members.map { ($0, text("payload"), .file) })
            let result = try run(job(zip))
            XCTAssertEqual(result.phase, .failed, "\(members): \(result.message)")
            XCTAssertFalse(result.roots[0].published)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target("").path))
        }
    }

    func testSymlinkEscapesChainsAndCyclesAreRejected() throws {
        let cases: [[(String, Data, Entry.EntryType)]] = [
            [("link", text("../escape"), .symlink)],
            [("link", text("/tmp/escape"), .symlink)],
            [("a", text("."), .symlink), ("folder/b", text("../a/../outside"), .symlink)],
            [("a", text("b"), .symlink), ("b", text("a"), .symlink)],
            [("a", text("."), .symlink), ("a/child", text("escape"), .file)]
        ]
        for members in cases {
            let result = try run(job(archive(members)))
            XCTAssertEqual(result.phase, .failed, result.message)
            XCTAssertFalse(result.roots[0].published)
        }
    }

    func testCorruptCRCAndTruncatedDirectoryNeverPublish() throws {
        let zip = try archive([("file", text("payload"), .file)], compressed: false)
        var bytes = try Data(contentsOf: zip)
        let content = try XCTUnwrap(bytes.range(of: text("payload")))
        bytes[content.lowerBound] ^= 0xff
        try bytes.write(to: zip)
        let corrupt = try run(job(zip))
        XCTAssertEqual(corrupt.phase, .failed, corrupt.message)
        XCTAssertFalse(corrupt.roots[0].published)
        let valid = try archive([("file", text("payload"), .file)])
        var truncated = try Data(contentsOf: valid)
        let central = try XCTUnwrap(truncated.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        truncated[central.lowerBound] = 0
        try truncated.write(to: valid)
        XCTAssertEqual(try run(job(valid)).phase, .failed)
    }

    func testExistingDestinationIsNeverOverwritten() throws {
        try FileManager.default.createDirectory(at: target(""), withIntermediateDirectories: true)
        try text("keep").write(to: target("existing"))
        let zip = try archive([("file", text("payload"), .file)])
        let result = try run(job(zip))
        XCTAssertEqual(result.phase, .failed)
        XCTAssertEqual(try Data(contentsOf: target("existing")), text("keep"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target("file").path))
    }

    func testArchiveChangesPreventResume() throws {
        let zip = try archive([("large", Data(repeating: 2, count: 3_000_000), .file)])
        let engine = TransferEngine(journal: job(zip), journalURL: state)
        engine.didWriteChunk = { _ in engine.pause() }
        engine.start(); engine.waitUntilStopped(); engine.didWriteChunk = nil
        let paused = try saved()
        try text("changed").write(to: zip)
        XCTAssertEqual(try run(paused).phase, .failed)
    }

    func testQuarantineIsPropagatedToExtractedContent() throws {
        let zip = try archive([("file", text("payload"), .file)])
        let quarantine = text("0081;65000000;CSLTests;")
        let result = quarantine.withUnsafeBytes { setxattr(zip.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        XCTAssertEqual(result, 0)
        let final = try run(job(zip))
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertGreaterThan(getxattr(target("file").path, "com.apple.quarantine", nil, 0, 0, 0), 0)
        XCTAssertGreaterThan(getxattr(target("").path, "com.apple.quarantine", nil, 0, 0, 0), 0)
    }

    func testZIP64DirectoryWithSmallPayload() throws {
        let zip = try archive([("file", text("ZIP64"), .file)])
        var bytes = try Data(contentsOf: zip)
        let eocd = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4b, 0x05, 0x06]))).lowerBound
        let original = bytes.subdata(in: eocd..<bytes.count)
        func uint(_ at: Int) -> UInt64 { (0..<4).reduce(0) { $0 | UInt64(original[at + $1]) << (8 * $1) } }
        func le(_ value: UInt64, _ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var record = le(0x06064b50, 4) + le(44, 8) + le(45, 2) + le(45, 2) + le(0, 4) + le(0, 4)
        record.append(le(1, 8)); record.append(le(1, 8)); record.append(le(uint(12), 8)); record.append(le(uint(16), 8))
        let locator = le(0x07064b50, 4) + le(0, 4) + le(UInt64(eocd), 8) + le(1, 4)
        bytes = bytes.prefix(eocd) + record + locator + original
        let newEnd = bytes.count - 22
        for offset in [8, 9, 10, 11] { bytes[newEnd + offset] = 0xff }
        try bytes.write(to: zip)
        let final = try run(job(zip))
        XCTAssertEqual(final.phase, .completed, final.message)
        XCTAssertEqual(try Data(contentsOf: target("file")), text("ZIP64"))
    }
}
