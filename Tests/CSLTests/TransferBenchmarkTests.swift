import XCTest
import ZIPFoundation
@testable import CSL

final class TransferBenchmarkTests: XCTestCase {
    func testCompareVerifiedTransferStrategies() throws {
        guard ProcessInfo.processInfo.environment["CSL_TRANSFER_BENCH"] == "1" else { throw XCTSkip("Set CSL_TRANSFER_BENCH=1 for filesystem benchmarks.") }
        let fm = FileManager.default
        let temporary = fm.temporaryDirectory.appendingPathComponent("CSL-Benchmark-" + UUID().uuidString)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temporary) }
        let large = temporary.appendingPathComponent("large.dat")
        let handle = try FileHandle(forWritingTo: {
            fm.createFile(atPath: large.path, contents: nil)
            return large
        }())
        let block = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 251) })
        for _ in 0..<128 { try handle.write(contentsOf: block) }
        try handle.close()
        let small = temporary.appendingPathComponent("small")
        try fm.createDirectory(at: small, withIntermediateDirectories: false)
        for number in 0..<1000 { try block.prefix(1024).write(to: small.appendingPathComponent("\(number).dat")) }
        for source in [large, small] {
            for strategy in ["stream", "clone", "native"] {
                let destination = temporary.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at: destination, withIntermediateDirectories: false)
                let state = temporary.appendingPathComponent(UUID().uuidString + ".json")
                let job = TransferJournal(mode: .copy, destination: destination, roots: [TransferRoot(source: source, name: source.lastPathComponent)])
                let started = ProcessInfo.processInfo.systemUptime
                if strategy == "native" {
                    try fm.copyItem(at: source, to: destination.appendingPathComponent(source.lastPathComponent))
                } else {
                    let engine = TransferEngine(journal: job, journalURL: state)
                    engine.useClones = strategy == "clone"
                    engine.start(); engine.waitUntilStopped()
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                if strategy != "native" {
                    let result = try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: state))
                    XCTAssertEqual(result.phase, .completed, result.message)
                }
                print(String(format: "TRANSFER BENCH %@ %@: %.4f seconds", source.lastPathComponent, strategy, elapsed))
            }
        }
        let zip = temporary.appendingPathComponent("large.zip")
        try fm.zipItem(at: large, to: zip, compressionMethod: .deflate)
        for method in ["CSL", "ditto"] {
            let dest = temporary.appendingPathComponent(method)
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
            let start = ProcessInfo.processInfo.systemUptime
            let extracted: URL
            if method == "CSL" {
                let state = temporary.appendingPathComponent("extract.json")
                let job = TransferJournal(mode: .extract, destination: dest, roots: [TransferRoot(source: zip, name: "result")])
                let engine = TransferEngine(journal: job, journalURL: state)
                engine.start(); engine.waitUntilStopped()
                let result = try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: state))
                XCTAssertEqual(result.phase, .completed, result.message)
                extracted = dest.appendingPathComponent("result/large.dat")
            } else {
                let tool = Process()
                tool.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                tool.arguments = ["-x", "-k", zip.path, dest.path]
                try tool.run(); tool.waitUntilExit()
                XCTAssertEqual(tool.terminationStatus, 0)
                extracted = dest.appendingPathComponent("large.dat")
            }
            print(String(format: "ZIP BENCH %@: %.4f seconds", method, ProcessInfo.processInfo.systemUptime - start))
            XCTAssertTrue(fm.contentsEqual(atPath: large.path, andPath: extracted.path))
        }
    }
}
