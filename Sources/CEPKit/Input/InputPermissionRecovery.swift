/// Tracks permission transitions without an idle retry loop. A failed HID open
/// is rebuilt once after permissions change, rather than remaining stuck until
/// the app is relaunched.
struct InputPermissionState: Equatable {
    let accessibility: Bool
    let inputMonitoring: Bool
}
struct InputPermissionRecovery {
    private var last: InputPermissionState?
    mutating func observe(_ state: InputPermissionState) -> Bool {
        defer { last = state }
        guard let last else { return false }
        return last != state
    }
}
