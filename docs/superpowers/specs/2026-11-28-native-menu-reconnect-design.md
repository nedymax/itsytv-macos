# Native Menu Behavior and Reconnect Design

## Intent

Make the Apple TV device row feel like the macOS Sound and headphones menus while keeping its pairing and shortcut status. Restore a reconnect path that reaches PIN entry after a disconnect instead of timing out while the UI still says connecting. Add a persistent context-menu switch for the Now Playing controls.

## Goals

- Use a full-row neutral translucent selection surface with native menu font, padding, tracking, and sizing behavior.
- Keep the Apple TV icon, device name, pairing status, and shortcut status.
- Ensure a fresh pairing attempt exposes PIN entry as soon as the pair-setup exchange is started, while retaining session guards and cancellation safety.
- Allow a user to hide or show Now Playing controls from the panel context menu and the mirrored status menu.

## Non-goals

- Replacing the floating remote with an `NSPopover` in this change.
- Changing the Siri Remote layout proportions.
- Reintroducing click-outside preference behavior.

## Approaches

- Plain `NSMenuItem` rows provide the most AppKit behavior but cannot retain the current rich status row without splitting it into multiple items.
- A custom rich row with AppKit-style tracking preserves the content and is the selected approach. Its tracking area follows the row bounds, its highlight uses `unemphasizedSelectedContentBackgroundColor`, and its layout derives from the current width and native menu metrics.
- A full native popover remains a future experiment because it changes focus, positioning, and text-entry behavior.

## Design

The app's `DeviceMenuItemView` will use tracking-area enter/exit state in addition to menu delegate highlighting. It will draw a rounded, inset neutral selection surface across the row and keep icon tint independent from selection. The view will lay out subviews from `bounds`, use a native menu-row height, and invalidate its tracking area when resized. Mouse activation remains the existing left-click action.

The core manager will keep connection/session identity checks and cancellation guards. Fresh pair setup will publish `.pairing` before waiting for M2, so the PIN field is available during a normal reconnect without credentials. The connect timeout will only terminate an attempt after the protocol has not advanced to pairing or connected state. Tests will cover the state transition and timeout guard through the existing stand-in XCTest harness.

The app will add `@AppStorage("showNowPlaying")` with a default of `true`, render `NowPlayingBar` only when enabled, and expose the setting in both `PanelOptionsMenu` and `buildPanelOptions()`.

## Verification

- Core native build and stand-in XCTest harness.
- App type-check with and without `-DAPPSTORE` against core `release/2.1`.
- Source-level checks for the menu row's tracking and Now Playing preference.
- GitHub Actions app run after both release branches are pushed.
