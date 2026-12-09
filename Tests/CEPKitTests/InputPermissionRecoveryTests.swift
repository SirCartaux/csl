import XCTest
import CoreGraphics
@testable import CEPKit

final class InputPermissionRecoveryTests: XCTestCase {
    func testGrantReconnectsOnceAndUnchangedStatusDoesNotRestartHID() {
        var recovery = InputPermissionRecovery()
        let blocked = InputPermissionState(accessibility: false, inputMonitoring: false)
        let accessibility = InputPermissionState(accessibility: true, inputMonitoring: false)
        let granted = InputPermissionState(accessibility: true, inputMonitoring: true)
        XCTAssertFalse(recovery.observe(blocked))
        XCTAssertFalse(recovery.observe(blocked))
        XCTAssertTrue(recovery.observe(accessibility))
        XCTAssertFalse(recovery.observe(accessibility))
        XCTAssertTrue(recovery.observe(granted))
        for _ in 0..<100 { XCTAssertFalse(recovery.observe(granted)) }
        XCTAssertTrue(recovery.observe(blocked))
    }
    func testRealFnEventsWorkEvenWhenAnAttachedHIDDeviceDoesNotDeliverReports() {
        let monitor = GlobeKeyMonitor()
        var releases: [Bool] = []
        monitor.onFnUp = { releases.append($0) }
        monitor.observeEvent(type: .flagsChanged, keyCode: 63, flags: .maskSecondaryFn, hardwareFnAvailable: true, at: 1)
        monitor.observeEvent(type: .flagsChanged, keyCode: 63, flags: [], hardwareFnAvailable: true, at: 1.1)
        XCTAssertEqual(releases, [false])
    }
    func testDuplicateHIDAndTapTransitionsToggleOnlyOnce() {
        let monitor = GlobeKeyMonitor()
        var releases: [Bool] = []
        monitor.onFnUp = { releases.append($0) }
        monitor.fnPressed(at: 1)
        monitor.observeEvent(type: .flagsChanged, keyCode: 63, flags: .maskSecondaryFn, hardwareFnAvailable: true, at: 1.01)
        monitor.fnReleased(at: 1.1)
        monitor.observeEvent(type: .flagsChanged, keyCode: 63, flags: [], hardwareFnAvailable: true, at: 1.11)
        XCTAssertEqual(releases, [false])
    }
}
