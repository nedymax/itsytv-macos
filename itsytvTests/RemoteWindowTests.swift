import XCTest
@testable import Itsytv

final class RemoteWindowTests: XCTestCase {
    func testClosedRemoteConnectsWhenDeviceIsPicked() {
        XCTAssertEqual(RemoteWindow().pick("living-room", connectionOpen: false), .connect)
    }

    func testPickingShownDeviceBringsRemoteForward() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        XCTAssertEqual(window.pick("living-room", connectionOpen: true), .bringForward)
    }

    func testPickingAnotherDeviceConnectsAndUpdatesWindowIdentity() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        XCTAssertEqual(window.pick("bedroom", connectionOpen: true), .connect)
        window.connecting(to: "bedroom")
        XCTAssertEqual(window.deviceID, "bedroom")
    }

    func testSwitchingBackToFirstDeviceConnectsThenBringsItForward() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        window.connecting(to: "bedroom")
        XCTAssertEqual(window.pick("living-room", connectionOpen: true), .connect)
        window.connecting(to: "living-room")
        XCTAssertEqual(window.pick("living-room", connectionOpen: true), .bringForward)
    }

    func testConnectingWithClosedRemoteLeavesItClosed() {
        var window = RemoteWindow()
        window.connecting(to: "living-room")
        XCTAssertFalse(window.isOpen)
    }

    func testEndedConnectionRequiresReconnect() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        XCTAssertEqual(window.pick("living-room", connectionOpen: false), .connect)
    }

    func testHotkeyClosesOnlyOnCurrentDesktop() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        XCTAssertEqual(window.hotkey("living-room", remoteOnCurrentDesktop: true), .close)
        XCTAssertEqual(window.hotkey("living-room", remoteOnCurrentDesktop: false), .open)
    }

    func testHotkeyAfterSwitchTargetsCurrentDevice() {
        var window = RemoteWindow()
        window.opened(for: "living-room")
        window.connecting(to: "bedroom")
        XCTAssertEqual(window.hotkey("living-room", remoteOnCurrentDesktop: true), .open)
        XCTAssertEqual(window.hotkey("bedroom", remoteOnCurrentDesktop: true), .close)
    }
}
