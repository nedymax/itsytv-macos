# Handoff: release/2.1 integration

`release/2.1` is based on `origin/modern` v2.0 in `/Users/max/ATV_Remote/itsytv-macos-hig`. The app dependency points to `nedymax/itsytv-core` branch `release/2.1` in `project.yml`. The core release branch is based on `origin/dev` in `/Users/max/ATV_Remote/itsytv-core-dev-fixes`.

This Mac has Command Line Tools and no Xcode. The fork's GitHub Actions workflows are the source of a runnable app build. The local checkouts `itsytv-macos` and `itsytv-core` on `fix/review-findings` are old `main`-line review work and are not part of this release.

## What landed

- HIG panel layout and Siri Remote proportions from `ui/hig-conformance` through `f13c500`.
- Left click toggles the floating remote, brings an open panel back from another Space, and falls back to the device menu when no paired TV is in range. Right click opens the context menu.
- The header contains the device name, keyboard and power as 30 pt glass circles. Panel options are in `PanelOptionsMenu` and mirrored in the status menu. The close and ellipsis buttons and the “Try Itsyhome” item are removed.
- Review fixes from `fix/review-findings-modern` and `fix/review-findings-dev`, including pairing migration, safe hotkey handling, bounded retries, malformed-input checks and `Pairing.forget`.
- Core upstream behavior ported selectively. Press-and-hold, Local Network denial reporting and fresh-connection pair verification are included with a session and cancellation guard.
- App upstream behavior ported selectively. D-pad swipe capture is Remote-tab-only, an open panel follows the active Space, switching devices updates panel state and saved per-device settings, and PIN entry stays visible with a spinner while tvOS confirms a submitted code.
- The 0.3-second app polling loop is replaced with Observation tracking. Incoming Companion and DataStream frame sizes are bounded. MRP reports connected only after its data channel is ready. Keychain saves update existing records without deleting the previous credential first. Companion response handlers expire, and App Store icon downloads validate HTTP status and image data.
- The stray `docs/superpowers/plans/2026-11-27-status-menu-interaction.md` file is deleted.

The upstream click-outside preference is skipped because the required behavior is left-click toggling the remote. Artwork toggles, menu-bar icon changes, release and version bumps and unrelated documentation are also skipped. The native `NSPopover` experiment remains evaluation material only.

## Verification without Xcode

Core was built with the native SwiftPM command below.

```bash
swift build --build-system native --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX27.0.sdk
```

The complete core test list passed through the stand-in XCTest harness described in `/Users/max/.claude/projects/-Users-max-ATV-Remote/memory/build-and-test-without-xcode.md`. `swift test` itself cannot run on this host because XCTest is unavailable in the Command Line Tools toolchain.

On SDK 26, the app and app-test sources passed local type-checks with and without `-DAPPSTORE`. On SDK 27, the local CLT-only type-check below stops at a missing `SwiftUIMacros.StateMacro` plugin. The release workflow runs the direct build and tests and compiles the App Store configuration with full Xcode. XcodeGen generation, focused `RemoteWindow` executable checks and source parsing passed locally. A complete Xcode build and XCTest run require the GitHub Actions runner.

```bash
swiftc -typecheck -swift-version 5 -enable-bare-slash-regex \
  -target arm64-apple-macos14.0 \
  -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX27.0.sdk \
  -I <release-core-build>/arm64-apple-macosx/debug/Modules \
  -parse-as-library $(find itsytv -name '*.swift')
```

Repeat the command with `-DAPPSTORE` for the App Store variant.

The app workflow passed on the release branch after the final status-item routing fix.

- Run: https://github.com/nedymax/itsytv-macos/actions/runs/46058475912
- Artifact: https://github.com/nedymax/itsytv-macos/actions/artifacts/15228122404 (`Itsytv-macOS-26.tar.gz`)


## Real-device checklist

Six on-screen checks from the design pass are required in the first real build.

1. Check whether the tab control is clipped inside its 32 pt frame.
2. Check the size and appearance of the 30 pt keyboard and power glass circles.
3. Right-click over the remote buttons and clickpad and confirm that `PanelOptionsMenu` opens.
4. Enable **Always on Top**, click outside the panel and confirm that the panel closes.
5. Open the status-menu options while the remote is open, launch the shortcut recorder and confirm its anchor and save or remove behavior.
6. Open Unpair, confirm that the alert is above the status-bar-level panel, then cancel and confirm that the remote returns.

Each fixed audit item should also be checked against a real Apple TV.

- Frame bounds. Leave the TV connected while sending normal remote, app-list and now-playing traffic. Confirm that an oversized peer response, including one buffered after a valid frame, disconnects cleanly instead of growing memory.
- AirPlay request serialization and completion. Open the remote, switch tabs and start or stop playback repeatedly. Confirm requests complete in order and a TV that stops responding recovers within the timeout.
- MRP readiness and stale callbacks. Use the remote immediately during MRP setup, disconnect, reconnect and switch TVs. Confirm commands never go to the previous tunnel.
- Companion response expiry. Start text entry and app-list requests, turn the TV off, wait past the timeout, reconnect and confirm stale callbacks do not fire.
- Pairing save and upsert. Pair a TV, pair again or rename it, and confirm an interrupted save leaves the previous pairing usable.
- HTTP and binary-input validation. Exercise pair verification, app discovery and now-playing startup. Confirm malformed replies produce an error or reconnect path without a crash.
- App-icon downloads. Open Apps with a valid network, an HTTP error and a non-image response. Confirm only the matching app image is shown.
- Playback queue growth. Play a long queue and change tracks repeatedly. Confirm now-playing updates remain responsive and memory does not grow without bound.
- Launch at Login. Toggle it in the menu, quit and relaunch the app, and confirm the setting persists.
- Seek timeout. Seek to a position, stop or change tracks before the TV confirms it, and confirm the progress display returns to live playback within five seconds.
- Version comparison. Install a prerelease and a stable update candidate and confirm update prompts follow semantic version ordering.
- Status-menu re-entry and click routing. Left-click with an open remote, right-click, switch Spaces and left-click with no TV in range. Confirm each route is deterministic.
- Unpair and pairing cancellation. Start PIN entry, press Escape or Cancel and confirm the connection returns to the device menu without deleting unrelated pairings.
- D-pad gesture bounds. Swipe on Apps, outside the clickpad and across its edge. Confirm only Remote-tab swipes send navigation commands.
- Device switching. Open TV A, activate TV B from the menu or hotkey, switch Spaces and return. Confirm the panel title, shortcut, position and commands follow TV B.
- Observation-driven state updates. Connect, disconnect, pair, unpair and rediscover a TV. Confirm the menu updates without a periodic polling delay or stale state.

## Native menu migration evaluation

A native `NSPopover` or menu presentation would provide status-item anchoring, native dismissal and animation, better Space behavior and less custom window-management code. It would remove saved coordinates, drag handling, window-level management and much of the outside-click routing.

The remote is taller and more interactive than a conventional menu. A popover cannot remain open while focus moves to another app, removes per-device positions and the current Always on Top option, and complicates text entry, shortcut recording, pairing and alerts. It follows the status item, so notch pressure and menu-bar availability can constrain its size. AppKit gesture views, keyboard routing and context menus would need a new integration test pass. Keep the floating panel for this release. A future spike can host the existing `PanelContentView` in an `NSPopover`, with the floating panel as fallback until those interactions work on a real Xcode build.

## Follow-up fixes

- Fresh pair setup enters PIN mode before the first challenge arrives, so a slow reconnect no longer remains on “Connecting…” until the 15-second timeout. Initial credential checks no longer enter the healthy-session reconnect loop before the companion session is ready.
- The device row uses a 32 pt selection, a 26 pt badge and a neutral translucent hover and press fill measured against the supplied Sound screenshot. The material remains visible underneath. Only the connected TV gets the accent badge. A paired, disconnected TV uses gray.
- **Show Now Playing Controls** is a persisted option in the panel context menu and the mirrored status menu. It defaults on and removes the artwork, metadata, transport buttons and progress bar when off.

Real-device checks for this follow-up:

- Disconnect a paired Apple TV, select it again, and confirm that a normal reconnect reaches the remote. If the TV needs fresh pairing, confirm the PIN entry row appears before the timeout and accepts the PIN.
- Open the status menu while connected. Confirm the active TV is colored, then close the remote and reopen the menu. Confirm the same paired TV is gray. Move between two devices and check that the highlight tracks the pointer and leaves the underlying material visible. Check shortcut labels and test both appearances.
- With a connected remote, click another app, close with ⌘W, then use the menu-bar toggle repeatedly. Check for a dim frame, flashing glass, or a second remote opening. Repeat with Always on Top off and Reduce Motion on. The panel starts its AppKit dismissal during the resign-key event, before disconnecting, and the hosted controls keep their active appearance. Reduce Motion uses immediate dismissal. A screen-recorded macOS 27.0.1 run of the panel with a simulated connected TV reproduced the old bright frame on focus transfer. With this change, the sampled D-pad region faded monotonically on both focus transfer and ⌘W. The local probe compiled with SDK 26.5. Also verify the shortcut recorder, the Cancel button in the unpair alert and a right-click menu while the remote is open. The status menu uses AppKit’s menu tracking and dismissal.
- Right-click the remote, turn **Show Now Playing Controls** off and on, then repeat from the status-menu options while the remote is open. Confirm the Now Playing block disappears and returns without changing the remote layout.

The follow-up app build passed on GitHub Actions after the release branches were updated.

- Run: https://github.com/nedymax/itsytv-macos/actions/runs/46171299331
- Artifact: https://github.com/nedymax/itsytv-macos/actions/artifacts/15274505136 (`Itsytv-macOS-26.tar.gz`)

The last SDK 26 build included core commit `48edfc5` for paired-handshake reconnects. These links are historical.

- SDK 26 run: https://github.com/nedymax/itsytv-macos/actions/runs/46177586329
- SDK 26 artifact: https://github.com/nedymax/itsytv-macos/actions/artifacts/15275868277 (`Itsytv-macOS-26.tar.gz`)

## macOS 27 build

The hosted runner label is `xcode-27`. The app build checks the SDK major version and keeps a macOS 14.0 deployment target. CI ad-hoc signs the direct app with its sandbox and network entitlements and verifies the bundle before packaging. This test artifact has no Developer ID notarization and may require approval under Privacy & Security.

- Core release commit `fb830fe` passed 182 XCTest cases on GitHub. The SDK 27 native build and a regenerated 182-case stand-in harness also passed locally. [Core run](https://github.com/nedymax/itsytv-core/actions/runs/46272217081)
- App release commit `b704bc6` passed 36 hosted app tests and compiled the App Store variant. The downloaded direct build matched GitHub’s SHA-256 digest, passed strict bundle-signature verification, and contained both the sandbox and outgoing network entitlements. The executable records SDK 27.0 and minimum macOS 14.0. [App run](https://github.com/nedymax/itsytv-macos/actions/runs/46272216603) · [Verified app artifact](https://github.com/nedymax/itsytv-macos/actions/artifacts/15314279327)

For the first download, extract the archive in Finder and launch the app. Check whether Privacy & Security offers approval if prompted, then run the reconnect, hover and Now Playing checks above. Gatekeeper first launch and physical Apple TV behavior still need a user test.
