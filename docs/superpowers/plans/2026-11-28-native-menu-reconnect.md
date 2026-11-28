# Native Menu Behavior and Reconnect Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Match macOS menu-row behavior, restore usable reconnect pairing, and make Now Playing visibility user-controlled on `release/2.1`.

**Architecture:** Keep the floating panel and rich status row. Add AppKit-style tracking and sizing to the custom row, publish pairing state at pair-setup start while preserving session guards, and share one `UserDefaults` key between SwiftUI and AppKit menus.

**Tech Stack:** Swift, SwiftUI, AppKit, SwiftPM, stand-in XCTest harness.

**Spec:** `docs/superpowers/specs/2026-11-28-native-menu-reconnect-design.md`

## Global Constraints

- Work only on app and core `release/2.1` branches.
- Do not modify `modern`, `dev`, or `main`.
- Keep commit author `nedymax <100966885+nedymax@users.noreply.github.com>`.
- End each commit message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Do not add dependencies or change Siri Remote proportions.

## Review Focus

- A row resized by AppKit must keep tracking and text layout aligned.
- A row highlight must remain neutral in both active and inactive menu states.
- A reconnect that has entered pairing must not be failed by the connecting timeout.
- A cancelled or replaced session must ignore delayed pair-setup callbacks.
- The Now Playing preference must update both menu surfaces immediately.

### Task 1: Core reconnect state

**Files:**
- Modify: `/Users/max/ATV_Remote/itsytv-core-dev-fixes/Sources/ItsytvCore/Protocol/AppleTVManager.swift`
- Test: `/Users/max/ATV_Remote/itsytv-core-dev-fixes/Tests/ItsytvCoreTests/AppleTVManagerPairingTests.swift`

- [ ] Add a failing test for fresh pair setup entering `.pairing` before M2 and for a pairing attempt not being failed by the connecting timeout.
- [ ] Run the focused stand-in test and confirm the expected failure.
- [ ] Set `.pairing` at the start of `startPairSetup`, and make the timeout guard apply only while status remains `.connecting`.
- [ ] Preserve `sessionID`, connection identity, and cancellation checks on all delayed callbacks.
- [ ] Run the focused test and the full stand-in suite.
- [ ] Commit with the required author and trailer.

### Task 2: App menu-row behavior

**Files:**
- Modify: `/Users/max/ATV_Remote/itsytv-macos-hig/itsytv/UI/AppController.swift`

- [ ] Add a focused source-level or helper test for row geometry and highlight state if the app test target can compile it without AppKit UI execution.
- [ ] Add tracking-area enter/exit handling, resize-aware layout, and native neutral highlight drawing to `DeviceMenuItemView`.
- [ ] Use the menu row's actual bounds for icon, name, and shortcut positions and keep left-click activation.
- [ ] Run app type-check with and without `-DAPPSTORE`.
- [ ] Commit with the required author and trailer.

### Task 3: Now Playing preference

**Files:**
- Modify: `/Users/max/ATV_Remote/itsytv-macos-hig/itsytv/UI/MenuBarView.swift`
- Modify: `/Users/max/ATV_Remote/itsytv-macos-hig/itsytv/UI/AppController.swift`

- [ ] Add a failing source-level check for the shared `showNowPlaying` key and menu labels.
- [ ] Add `@AppStorage("showNowPlaying")` defaulting to true, conditionally render `NowPlayingBar`, and add matching checkboxes to SwiftUI and AppKit menus.
- [ ] Run app type-check with and without `-DAPPSTORE`.
- [ ] Commit with the required author and trailer.

### Task 4: Release verification and documentation

**Files:**
- Modify: `/Users/max/ATV_Remote/itsytv-macos-hig/HANDOFF.md`

- [ ] Build core with the native SDK and run the stand-in XCTest harness.
- [ ] Type-check the app variants against core `release/2.1`.
- [ ] Push core and app release branches, watch the app workflow, and record the run and artifact URLs.
- [ ] Add real-device checks for reconnect PIN entry, neutral row highlight, and Now Playing visibility.
