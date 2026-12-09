import Foundation

/// One mounted disk the launcher can report on.
struct StorageVolume: Equatable {
    /// Stable identity: the mount path survives ejecting and remounting.
    let path: String
    let name: String
    let url: URL
    let freeBytes: Int64

    /// The startup disk is the one mounted at `/`.
    var isMain: Bool { path == "/" }
}

/// Reads mounted volumes and their free space for the footer readout.
///
/// Free space comes from `volumeAvailableCapacityForImportantUsage` when the
/// system offers it: that is the number Finder and the storage pane show,
/// including purgeable space, so the footer does not disagree with them.
enum VolumeSpace {
    static let mainPath = "/"

    private static let keys: [URLResourceKey] = [
        .volumeNameKey,
        .volumeIsBrowsableKey,
        .volumeIsReadOnlyKey,
        .volumeAvailableCapacityForImportantUsageKey,
        .volumeAvailableCapacityKey
    ]

    /// Browsable volumes, startup disk first, then by name. Internal system
    /// volumes (Preboot, VM, …) are hidden by `skipHiddenVolumes` and by the
    /// browsable check.
    static func volumes() -> [StorageVolume] {
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) ?? []
        var found: [StorageVolume] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.volumeIsBrowsable == false { continue }
            if values.volumeIsReadOnly == true { continue }
            guard let free = freeBytes(from: values) else { continue }
            let name = values.volumeName?.trimmingCharacters(in: .whitespacesAndNewlines)
            found.append(
                StorageVolume(
                    path: url.path,
                    name: (name?.isEmpty == false ? name! : url.lastPathComponent),
                    url: url,
                    freeBytes: free
                )
            )
        }
        return found.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The stored volume when it is mounted, otherwise the startup disk.
    static func selected(path: String?) -> StorageVolume? {
        let mounted = volumes()
        if let path, let match = mounted.first(where: { $0.path == path }) { return match }
        return mounted.first(where: \.isMain) ?? mounted.first
    }

    private static func freeBytes(from values: URLResourceValues) -> Int64? {
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let plain = values.volumeAvailableCapacity, plain > 0 {
            return Int64(plain)
        }
        return nil
    }

    /// `312.4 GB` — one decimal, decimal units like Finder uses.
    static func label(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}
