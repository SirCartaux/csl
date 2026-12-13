import Foundation
import ZIPFoundation
import Darwin

/// ZIPFoundation supplies streaming DEFLATE / ZIP64 decoding. CSL owns all
/// filesystem writes: untrusted archive names never reach an extract-to-URL API.
final class ZIPSource {
    private let archive: Archive
    private var members: [String: Entry] = [:]
    private let quarantine: Data?
    let entries: [TransferEntry]

    init(url: URL, root: Int, checkCancellation: () throws -> Void) throws {
        let count = try Self.declaredEntryCount(url)
        guard count <= 100_000 else { throw TransferFailure("ZIP enthält mehr als 100.000 Einträge.") }
        archive = try Archive(url: url, accessMode: .read)
        quarantine = try Self.readQuarantine(url)
        var planned: [String: TransferEntry] = ["": TransferEntry(root: root, relative: "", kind: .directory,
            size: 0, modified: .distantPast, fileNumber: 0)]
        var canonicalNames: [String: String] = [:]
        var total: UInt64 = 0
        var seen: UInt64 = 0
        for member in archive {
            try checkCancellation()
            seen += 1
            guard seen <= count else { throw TransferFailure("ZIP-Verzeichnis ist beschädigt.") }
            let path = try Self.safePath(member.path)
            guard members[path] == nil else { throw TransferFailure("Doppelter ZIP-Pfad: \(path)") }
            let components = path.split(separator: "/").map(String.init)
            for depth in 1...components.count {
                let part = components.prefix(depth).joined(separator: "/")
                let key = part.precomposedStringWithCanonicalMapping.lowercased()
                if let existing = canonicalNames[key], existing != part {
                    throw TransferFailure("ZIP enthält kollidierende Dateinamen: \(part)")
                }
                canonicalNames[key] = part
                if depth < components.count {
                    if let existing = planned[part], existing.kind != .directory {
                        throw TransferFailure("ZIP verwendet eine Datei oder einen Link als Ordner: \(part)")
                    }
                    planned[part] = planned[part] ?? TransferEntry(root: root, relative: part, kind: .directory,
                        size: 0, modified: .distantPast, fileNumber: 0)
                }
            }
            let kind: TransferEntry.Kind
            switch member.type { case .directory: kind = .directory; case .file: kind = .file; case .symlink: kind = .symlink }
            if let existing = planned[path], existing.kind != kind {
                throw TransferFailure("ZIP-Pfad wird sowohl als Ordner als auch als Datei verwendet: \(path)")
            }
            // Fixed ceilings and per-chunk enforcement prevent declared-size and
            // expansion attacks, even when the user overrides the free-space check.
            let size = member.uncompressedSize
            guard size <= 1_099_511_627_776, total <= 1_099_511_627_776 - size,
                  !(size > 1_073_741_824 && size / max(1, member.compressedSize) > 10_000) else {
                throw TransferFailure("ZIP überschreitet das Entpacklimit (1 TB oder extremes Kompressionsverhältnis).")
            }
            guard kind != .directory || size == 0 else { throw TransferFailure("ZIP-Ordner enthält unerwartete Dateidaten.") }
            total += size
            var link: String?
            if kind == .symlink {
                guard size <= 4096 else { throw TransferFailure("ZIP-Link ist zu lang.") }
                var bytes = Data()
                let crc = try archive.extract(member, bufferSize: 4096) { chunk in
                    guard bytes.count + chunk.count <= 4096 else { throw TransferFailure("ZIP-Link ist zu lang.") }
                    bytes.append(chunk)
                }
                guard crc == member.checksum, UInt64(bytes.count) == size,
                      let target = String(data: bytes, encoding: .utf8) else { throw TransferFailure("ZIP-Link ist beschädigt.") }
                try Self.validateLink(target, from: path)
                link = target
            }
            members[path] = member
            planned[path] = TransferEntry(root: root, relative: path, kind: kind, size: kind == .file ? Int64(size) : 0,
                modified: member.fileAttributes[.modificationDate] as? Date ?? .distantPast, fileNumber: 0, link: link)
        }
        // ZIPFoundation's iterator ends on a malformed header as well as EOF.
        guard seen == count else { throw TransferFailure("ZIP-Verzeichnis ist unvollständig oder verschlüsselt.") }
        try Self.validateLinkChains(planned)
        entries = planned.values.sorted {
            let a = $0.relative.split(separator: "/").count, b = $1.relative.split(separator: "/").count
            if a != b { return a < b }
            return $0.relative < $1.relative
        }
    }

    func extract(_ entry: TransferEntry, consumer: (Data) throws -> Void) throws {
        guard let member = members[entry.relative] else { throw TransferFailure("ZIP-Eintrag fehlt.") }
        var count: Int64 = 0
        let crc = try archive.extract(member, bufferSize: 1024 * 1024, skipCRC32: false) { chunk in
            guard Int64(chunk.count) <= entry.size - count else { throw TransferFailure("ZIP liefert mehr Daten als angekündigt.") }
            try consumer(chunk)
            count += Int64(chunk.count)
        }
        guard count == entry.size, crc == member.checksum else {
            throw TransferFailure("ZIP-Prüfsumme oder Dateigröße stimmt nicht: \(entry.relative)")
        }
    }

    func applyAttributes(_ entry: TransferEntry, to url: URL) throws {
        if entry.kind != .symlink {
            let permissions = (members[entry.relative]?.fileAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            // Do not import owner IDs, setuid/setgid or immutable flags from ZIPs.
            var attrs: [FileAttributeKey: Any] = [.posixPermissions: entry.kind == .directory ? 0o755 : 0o644 | (permissions & 0o111)]
            if entry.modified != .distantPast { attrs[.modificationDate] = entry.modified }
            try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path)
        }
        if let quarantine {
            let result = quarantine.withUnsafeBytes { bytes in
                setxattr(url.path, "com.apple.quarantine", bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
            }
            guard result == 0 else { throw TransferFailure("Download-Quarantäne konnte nicht übernommen werden.") }
        }
    }

    static func safePath(_ raw: String) throws -> String {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), raw.utf8.count <= 4096 else {
            throw TransferFailure("Unsicherer ZIP-Pfad: \(raw.prefix(120))")
        }
        let parts = raw.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, parts.count <= 128, !parts.contains(".."), parts.allSatisfy({ $0.utf8.count <= 255 }) else {
            throw TransferFailure("ZIP-Pfad verlässt den Zielordner oder ist zu lang.")
        }
        return parts.joined(separator: "/")
    }

    static func validateLink(_ target: String, from path: String) throws {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains("\\"), !target.contains(":"),
              !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw TransferFailure("ZIP enthält einen unsicheren symbolischen Link.")
        }
        var depth = path.split(separator: "/").count - 1
        for component in target.split(separator: "/") {
            if component == ".." { depth -= 1 } else if component != "." { depth += 1 }
            guard depth >= 0 else { throw TransferFailure("ZIP-Link verweist außerhalb des Entpackordners.") }
        }
    }

    private static func validateLinkChains(_ entries: [String: TransferEntry]) throws {
        let canonical = Dictionary(uniqueKeysWithValues: entries.map { ($0.key.precomposedStringWithCanonicalMapping.lowercased(), $0.value) })
        for entry in entries.values where entry.kind == .symlink {
            var stack = entry.relative.split(separator: "/").dropLast().map(String.init)
            var pending = (entry.link ?? "").split(separator: "/").map(String.init)
            var hops = 0
            while !pending.isEmpty {
                let part = pending.removeFirst()
                if part == "." { continue }
                if part == ".." {
                    guard !stack.isEmpty else { throw TransferFailure("ZIP-Linkkette verlässt den Entpackordner.") }
                    stack.removeLast()
                    continue
                }
                stack.append(part)
                let key = stack.joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased()
                if let target = canonical[key], target.kind == .symlink {
                    hops += 1
                    guard hops <= 40 else { throw TransferFailure("ZIP enthält eine zyklische oder zu lange Linkkette.") }
                    stack.removeLast()
                    pending.insert(contentsOf: (target.link ?? "").split(separator: "/").map(String.init), at: 0)
                }
            }
        }
    }

    private static func readQuarantine(_ url: URL) throws -> Data? {
        let length = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        if length < 0, errno == ENOATTR { return nil }
        guard length >= 0, length <= 65_536 else { throw TransferFailure("Download-Quarantäne der ZIP-Datei konnte nicht gelesen werden.") }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
        guard read == length else { throw TransferFailure("Download-Quarantäne hat sich geändert.") }
        return data
    }

    /// Check count and disk layout independently, including ZIP64, so truncated
    /// iteration cannot accidentally publish a successful but incomplete result.
    private static func declaredEntryCount(_ url: URL) throws -> UInt64 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        guard length >= 22 else { throw TransferFailure("Keine gültige ZIP-Datei.") }
        let tailSize = min(length, 65_557)
        try handle.seek(toOffset: length - tailSize)
        let tail = try handle.read(upToCount: Int(tailSize)) ?? Data()
        guard tail.count >= 22 else { throw TransferFailure("ZIP-Datei wurde verkürzt.") }
        func uint(_ data: Data, _ at: Int, _ size: Int) -> UInt64 {
            (0..<size).reduce(0) { $0 | UInt64(data[at + $1]) << (8 * $1) }
        }
        for at in stride(from: tail.count - 22, through: 0, by: -1) where uint(tail, at, 4) == 0x06054b50 {
            guard at + 22 + Int(uint(tail, at + 20, 2)) == tail.count else { continue }
            guard uint(tail, at + 4, 2) == 0, uint(tail, at + 6, 2) == 0,
                  uint(tail, at + 8, 2) == uint(tail, at + 10, 2) else { throw TransferFailure("Mehrteilige ZIP-Archive werden nicht unterstützt.") }
            let count = uint(tail, at + 10, 2)
            let endOffset = length - tailSize + UInt64(at)
            // A ZIP64 locator can exist even if its entry count fits in 16 bits.
            if endOffset >= 20 {
                try handle.seek(toOffset: endOffset - 20)
                let locator = try handle.read(upToCount: 20) ?? Data()
                if locator.count == 20, uint(locator, 0, 4) == 0x07064b50 {
                    let offset = uint(locator, 8, 8)
                    guard uint(locator, 4, 4) == 0, uint(locator, 16, 4) == 1,
                          offset <= endOffset - 20, endOffset - 20 - offset >= 56 else {
                        throw TransferFailure("Ungültiger ZIP64-Verzeichnispfad.")
                    }
                    try handle.seek(toOffset: offset)
                    let record = try handle.read(upToCount: 56) ?? Data()
                    guard record.count == 56, uint(record, 0, 4) == 0x06064b50,
                          uint(record, 16, 4) == 0, uint(record, 20, 4) == 0,
                          uint(record, 24, 8) == uint(record, 32, 8) else { throw TransferFailure("Ungültiges ZIP64-Verzeichnis.") }
                    return uint(record, 32, 8)
                }
            }
            guard count != 65_535 else { throw TransferFailure("ZIP64-Verzeichnis fehlt.") }
            return count
        }
        throw TransferFailure("ZIP-Verzeichnis fehlt oder ist beschädigt.")
    }
}
