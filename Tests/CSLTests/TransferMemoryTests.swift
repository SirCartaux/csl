import XCTest
import Darwin
@testable import CSL

final class TransferMemoryTests: XCTestCase {
    private func footprint() throws -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw TransferFailure("task_info: \(result)") }
        return Int64(info.phys_footprint)
    }

    /// Check while the IO queue is still executing. Autoreleased buffers may
    /// already have disappeared by the time waitUntilStopped returns.
    func testBoundedMemoryDuringMoveAndVerification() throws {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let local = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: local, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: local) }
        let sourceParent = env["CSL_TEST_SOURCE_VOLUME"].map { URL(fileURLWithPath: $0) } ?? local
        let targetParent = env["CSL_TEST_TARGET_VOLUME"].map { URL(fileURLWithPath: $0) } ?? local
        let folder = sourceParent.appendingPathComponent("CSL-MemoryTest-" + UUID().uuidString)
        let destination = targetParent.appendingPathComponent("CSL-MemoryTest-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: destination, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: destination) }
        let source = folder.appendingPathComponent("large.bin")
        let mib = 1024 * 1024
        let size = Int(env["CSL_TEST_SIZE_MIB"] ?? "") ?? 192
        let block = Data((0..<mib).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 251) })
        XCTAssertTrue(fm.createFile(atPath: source.path, contents: nil))
        let file = try FileHandle(forWritingTo: source)
        for _ in 0..<size { try file.write(contentsOf: block) }
        try file.synchronize()
        try file.close()
        let journal = TransferJournal(mode: .move, destination: destination, roots: [TransferRoot(source: source, name: "result")])
        let state = local.appendingPathComponent("test.csltransfer")
        let engine = TransferEngine(journal: journal, journalURL: state)
        let baseline = try footprint()
        var peak: Int64 = 0
        var checked = false
        let start = ProcessInfo.processInfo.systemUptime
        engine.didWriteChunk = { bytes in
            if (bytes / Int64(mib)) % 16 == 0 {
                peak = max(peak, try self.footprint() - baseline)
                if peak > 256 * 1024 * 1024 { throw TransferFailure("Excessive memory growth") }
            }
        }
        engine.trash = { url in
            peak = max(peak, try self.footprint() - baseline)
            XCTAssertEqual(url.path, source.path)
            try fm.moveItem(at: url, to: folder.appendingPathComponent("recoverable"))
            checked = true
        }
        engine.start()
        engine.waitUntilStopped()
        let result = try JSONDecoder().decode(TransferJournal.self, from: Data(contentsOf: state))
        print("CSL MOVE: \(size) MiB, peak sampled growth \(peak / 1024) KiB, journal \(try Data(contentsOf: state).count) bytes, elapsed \(ProcessInfo.processInfo.systemUptime - start) s")
        XCTAssertTrue(checked)
        XCTAssertEqual(result.phase, .completed, result.message)
        XCTAssertEqual(result.copied, Int64(size * mib))
        XCTAssertLessThan(peak, 64 * 1024 * 1024)
        XCTAssertTrue(fm.contentsEqual(atPath: folder.appendingPathComponent("recoverable").path, andPath: destination.appendingPathComponent("result").path))
    }
}
