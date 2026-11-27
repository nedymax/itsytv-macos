# Upstream comparison

Reviewed on 2026-11-27 against the original repositories

- `nickustinov/itsytv-macos` `main` at `201cd790e9e1ec171c5fb9e7251ad15c067ce5fb` (`v1.10.0`)
- `nickustinov/itsytv-core` `main` at `0a09f06f5bd52287ae415d7a210eea7e181bbf27`

The fork histories share the older work. The fork's macOS `origin/modern` and HIG branches also contain a separate Liquid Glass layout, and the local `fix/review-findings-modern` work is uncommitted. The core fork's `origin/dev` ends at `1cb661b`, with additional uncommitted reliability changes in `fix/review-findings-dev`.

## macOS commits after the fork

### Reuse after adaptation

- `2065649` gates the D-pad scroll monitor to the Remote tab. The HIG branch still installs a global scroll monitor while the remote view stays in the Apps layout, so this behavior should be ported with the current `DPadSwipeCapture` API. The upstream patch's `isEnabled` gate and `end()` on disable are the right shape.
- `1c0b89d` brings an already-open panel to the active Space. The HIG branch lacks `.moveToActiveSpace` and returns from `showPanel()` when a panel already exists, so switching Spaces or opening a device from the menu can leave the panel out of view. Port the behavior into `KeyablePanel` and keep the HIG positioning code.
- `6da7deb` fixes switching between Apple TVs while the panel is open. The HIG branch still keys saved positions, hotkey toggles, and the panel identity from `panelDeviceID` without updating it when the manager changes devices. Port the small state-machine idea and its tests rather than the upstream `RemoteWindow` type wholesale.
- `7156998` keeps the PIN menu item and spinner alive after submit. The release branch now retains the `PairingMenuItem` for the duration of the pairing state and locks its four digits until the fresh-connection verification completes. This is a focused adaptation of the upstream fix and preserves the HIG menu and left-click routing.

### Coordinated changes

- `7156998` keeps the PIN menu item and spinner alive after submit. It depends on the core fresh-connection fix below. The HIG branch currently creates a new `PairingMenuItem` on each menu rebuild, so the PIN can be lost while tvOS 27 finishes pairing.
- `917516b` and the core `0770bc9` report Local Network permission denial. The core adds a new public `ConnectionStatus.localNetworkDenied` case, which requires every macOS and iOS status switch to add a view or recovery path. The upstream code correctly recognizes both `NWPath.UnsatisfiedReason.localNetworkDenied` and Bonjour policy denial. It should be merged as one API change, not cherry-picked into core alone.
- `648163a` and `4891930` add real press-and-hold commands and shortcut handling. The HIG UI has its own visual hold timers, but the current core does not expose `pressDown`/`release`, so this is a larger coordinated change. The merged core commit `0a09f06` correctly makes `heldButton` read-only outside the manager and adds bookkeeping tests.

### Already present or optional

- `f834cb1`'s editable shortcut flow is already represented by `ShortcutRecorderView` and `HotkeyManager` in the HIG branch.
- `46a727e`'s artwork toggle is optional product behavior and is not needed for the requested menu interaction.
- `201cd79` adds an optional click-outside preference and changes the menu-bar icon asset. The HIG branch already dismisses the panel on focus loss, and this task defines left-click as the explicit toggle, so the commit should not be merged wholesale.
- Release-only commits and version bumps do not carry code to merge.

## Core commits after the fork

- `5538245` reconnects with the newly created credentials before pair-verify. This addresses tvOS 27's failure to complete pair-verify on the pair-setup socket. It is a useful fix, but the upstream `DispatchQueue.main.async` reconnect can run after the user has called `disconnect()`, because it captures `device` without a session or cancellation check. Port it with the fork's session identity guard and a regression test.
- `0770bc9` is the Local Network permission change described above. It is useful but changes the public status enum and all clients.
- `4891930` adds press-down and release commands. `0a09f06` is the merged version to use because it restricts writes to `heldButton` and includes tests.

The fork already contains the older discovery retry, command queue, MRP resilience, identity, AirPlay lifecycle, and malformed-input work. The fork's newer local commits `b691b19`, `2e626ca`, and `1cb661b` are absent from the original `main`, so replacing the fork with the original branch would discard local reliability fixes. The uncommitted review-fix branches also touch the same manager and channel files. A selective port is safer than merging the original branch.

## Native menu migration

### Upsides

- `NSPopover` or a menu-style presentation gets native placement under the status item, system dismissal, animation, shadow, and Space behavior.
- The panel no longer needs saved coordinates, drag handling, window-level changes, or an outside-click monitor.
- VoiceOver, keyboard navigation, and menu-bar interaction follow AppKit conventions with less custom window code.

### Limitations

- A native popover is anchored to the status item and cannot remain open while the user drags it. It removes per-device panel positions and the current Always on Top option.
- Transient behavior dismisses on focus changes, which conflicts with text entry, the shortcut recorder, pairing, and long-running connection states unless each child view manages focus carefully.
- A popover lives in a different window hierarchy. Keyboard monitors, first-responder checks, context menus, alerts, and AppKit gesture views need new routing and testing.
- The current panel can move to another Space and span full-screen content. A popover follows the menu-bar item and can be hidden by menu-bar availability or notch pressure.
- The current remote is taller and interactive than a conventional menu. A menu presentation is better for device selection and settings, while a popover is the closest native replacement for the full remote surface.

The practical migration path is a native `NSPopover` spike behind the existing `PanelContentView`. Keep the floating panel as the fallback until text entry, pairing persistence, active-Space behavior, right-click context menus, and keyboard routing have been tested on a real Xcode build.
