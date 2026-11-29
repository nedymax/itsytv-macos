import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Itsytv

final class ShellStateTests: XCTestCase {
    func testStatusItemLeftClickTogglesRemote() {
        XCTAssertEqual(
            StatusItemClickAction.resolve(eventType: .leftMouseUp, modifierFlags: []),
            .toggleRemote
        )
    }

    func testStatusItemRightClickOpensMenu() {
        XCTAssertEqual(
            StatusItemClickAction.resolve(eventType: .rightMouseUp, modifierFlags: []),
            .showMenu
        )
    }

    func testStatusItemControlClickOpensMenu() {
        XCTAssertEqual(
            StatusItemClickAction.resolve(eventType: .leftMouseUp, modifierFlags: .control),
            .showMenu
        )
    }

    func testLeftClickWithRemoteOnAnotherSpaceBringsItForward() {
        XCTAssertEqual(
            StatusItemClickAction.resolve(
                eventType: .leftMouseUp,
                modifierFlags: [],
                panelIsVisible: true,
                panelIsOnActiveSpace: false
            ),
            .bringRemoteForward
        )
    }

    func testEmptyDeviceIDsAreRejectedForHotkeys() {
        XCTAssertFalse(HotkeyStorage.isValidDeviceID(""))
        XCTAssertFalse(HotkeyStorage.isValidDeviceID("   \n"))
        XCTAssertTrue(HotkeyStorage.isValidDeviceID("living-room"))
    }

    func testStandardWindowAndHideShortcutsAreReserved() {
        let command = NSEvent.ModifierFlags.command.rawValue
        XCTAssertTrue(ShortcutKeys(modifiers: command, keyCode: UInt16(kVK_ANSI_W)).isReservedMacShortcut)
        XCTAssertTrue(ShortcutKeys(modifiers: command, keyCode: UInt16(kVK_ANSI_H)).isReservedMacShortcut)
        XCTAssertFalse(ShortcutKeys(modifiers: command, keyCode: UInt16(kVK_ANSI_K)).isReservedMacShortcut)
    }

    func testVersionComparisonHandlesDifferentComponentCounts() {
        XCTAssertTrue(VersionComparison.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertTrue(VersionComparison.isNewer("v2.0", than: "1.99.99"))
        XCTAssertFalse(VersionComparison.isNewer("1.6", than: "1.6.0"))
        XCTAssertFalse(VersionComparison.isNewer("1.5.9", than: "1.6.0"))
    }

    func testVersionComparisonToleratesPrereleaseSuffix() {
        XCTAssertTrue(VersionComparison.isNewer("1.7.0-beta.1", than: "1.6.9"))
    }

    func testUpdateCheckerUsesForkReleases() {
        XCTAssertEqual(UpdateChecker.releasesAPIURL.host, "api.github.com")
        XCTAssertEqual(UpdateChecker.releasesAPIURL.path, "/repos/nedymax/itsytv-macos/releases/latest")
    }

    func testRemoteButtonReleaseOutsideCancelsClick() {
        XCTAssertFalse(RemoteButtonTracking.shouldFireClick(holdFired: false, releasedInside: false))
        XCTAssertFalse(RemoteButtonTracking.shouldFireClick(holdFired: true, releasedInside: true))
        XCTAssertTrue(RemoteButtonTracking.shouldFireClick(holdFired: false, releasedInside: true))
    }

    func testDeviceMenuPresentationSeparatesConnectionAndPairingState() {
        XCTAssertEqual(DeviceMenuPresentationState(isConnected: true, isPaired: true), .connected)
        XCTAssertEqual(DeviceMenuPresentationState(isConnected: false, isPaired: true), .paired)
        XCTAssertEqual(DeviceMenuPresentationState(isConnected: false, isPaired: false), .available)
        XCTAssertTrue(DeviceMenuPresentationState.connected.usesAccentColor)
        XCTAssertFalse(DeviceMenuPresentationState.paired.usesAccentColor)
        XCTAssertFalse(DeviceMenuPresentationState.available.usesAccentColor)
    }

    func testNowPlayingRefreshPolicyIsBoundedToMissingPresentationData() {
        XCTAssertFalse(NowPlayingRefreshPolicy.shouldRefresh(NowPlayingRefreshKey(
            isConnected: false,
            title: nil,
            artist: nil,
            album: nil,
            hasArtwork: false
        )))
        XCTAssertTrue(NowPlayingRefreshPolicy.shouldRefresh(NowPlayingRefreshKey(
            isConnected: true,
            title: nil,
            artist: nil,
            album: nil,
            hasArtwork: false
        )))
        XCTAssertTrue(NowPlayingRefreshPolicy.shouldRefresh(NowPlayingRefreshKey(
            isConnected: true,
            title: "Episode",
            artist: nil,
            album: nil,
            hasArtwork: false
        )))
        XCTAssertFalse(NowPlayingRefreshPolicy.shouldRefresh(NowPlayingRefreshKey(
            isConnected: true,
            title: "Episode",
            artist: nil,
            album: nil,
            hasArtwork: true
        )))
        XCTAssertEqual(NowPlayingRefreshPolicy.retryDelays, [0, 2, 5, 10, 20, 30])
    }

    func testArtworkCacheFileNameEscapesPathSeparators() {
        let name = AppIconLoader.cacheFileName(bundleID: "com.example/app")
        XCTAssertFalse(name.contains("/"))
        XCTAssertTrue(name.hasSuffix(".image"))
    }

    // MARK: - Hotkeys need a real modifier

    func testCapsLockAndFunctionFlagsAreNotHotkeyModifiers() {
        let flags: NSEvent.ModifierFlags = [.capsLock, .function, .numericPad]
        let keys = ShortcutKeys(modifiers: flags.rawValue, keyCode: UInt16(kVK_ANSI_A))
        XCTAssertTrue(keys.menuModifierFlags.isEmpty)

        let withCommand = ShortcutKeys(
            modifiers: flags.union(.command).rawValue,
            keyCode: UInt16(kVK_ANSI_A)
        )
        XCTAssertEqual(withCommand.menuModifierFlags, .command)
    }

    func testBareKeyIsNeverRegisteredAsAGlobalHotkey() {
        let deviceID = "hotkey-test-\(UUID().uuidString)"
        defer { HotkeyManager.shared.unregister(deviceID: deviceID) }
        let bareA = ShortcutKeys(
            modifiers: NSEvent.ModifierFlags.capsLock.rawValue,
            keyCode: UInt16(kVK_ANSI_A)
        )

        let result = HotkeyManager.shared.register(deviceID: deviceID, keys: bareA)

        XCTAssertEqual(result.failure, .missingModifier)
        XCTAssertEqual(HotkeyManager.shared.registrationFailures[deviceID], .missingModifier)
    }

    // MARK: - Artwork lookups only accept the app that was asked for

    func testArtworkLookupPrefersMatchingBundleID() throws {
        let data = try JSONSerialization.data(withJSONObject: ["results": [
            ["bundleId": "com.other.app", "trackName": "Other", "artworkUrl512": "https://example.com/other.png"],
            ["bundleId": "com.example.tv", "trackName": "Example", "artworkUrl512": "https://example.com/right.png"],
        ]])
        let url = AppArtworkFallbackFetcher.matchingArtworkURL(in: data, bundleID: "com.example.tv", name: "Example")
        XCTAssertEqual(url?.absoluteString, "https://example.com/right.png")
    }

    func testArtworkLookupIgnoresADifferentApp() throws {
        let data = try JSONSerialization.data(withJSONObject: ["results": [
            ["bundleId": "com.unrelated", "trackName": "Example TV Guide Pro", "artworkUrl512": "https://example.com/wrong.png"],
        ]])
        XCTAssertNil(AppArtworkFallbackFetcher.matchingArtworkURL(in: data, bundleID: "com.vendor.tvos", name: "Example TV"))
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
