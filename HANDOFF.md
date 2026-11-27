# Handoff: HIG / layout pass on the remote panel

Branch `ui/hig-conformance`, based on `origin/modern` (v2.0, the Liquid Glass UI the user actually runs). Worktree: `/Users/max/ATV_Remote/itsytv-macos-hig`. Committed locally, **not pushed**. Nothing here has been built with Xcode or seen on screen.

## Repo map (read this first)

| Where | Branch | What |
|---|---|---|
| `itsytv-macos` (fork `nedymax/itsytv-macos`) `main` | — | 1.6.0, upstream design. **Not** what the user runs. |
| `origin/modern` | tag `v2.0` | The shipped v2.0 UI. Base for all UI work. |
| `origin/NSP` | — | Experiment: remote hosted in an `NSPopover`. |
| `itsytv-macos-hig` | `ui/hig-conformance` | **This work.** |
| `itsytv-macos-modern-fixes` | `fix/review-findings-modern` | Another session's review fixes (ISSUES.md items) off `modern`. **Uncommitted.** |
| `itsytv-macos` | `fix/review-findings` | Same review fixes, shaped for `main`. Uncommitted. |
| `itsytv-core-dev-fixes` / `itsytv-core` | `fix/review-findings-dev` / `fix/review-findings` | Core review fixes. Uncommitted. |

`modern` depends on `nedymax/itsytv-core` **branch `dev` by URL** (see `project.yml`), not on the local `../itsytv-core` checkout. The review-fix app branch uses new core API (`AppleTVManager.onDeviceIdentifierChanged`), so it only builds in CI after the core fixes land on `dev`.

**Merge conflict ahead:** `fix/review-findings-modern` and this branch both rewrite the panel header, the "Taking too long?" unpair hint, `ErrorView`, the old `PanelMenuButton`, `DPadView` and parts of `RemoteTabContent` in `MenuBarView.swift` / `AppController.swift`. Expect to hand-merge; keep this branch's layout and that branch's behaviour fixes.

## Building and checking without Xcode

This Mac has Command Line Tools only: no `xcodebuild`, `swift test` fails, the macOS 27 SDK can't compile SwiftUI (`@State` macro plugin ships with Xcode). Real builds come from the fork's GitHub Actions (`.github/workflows/macos.yml`, macos-26 runner, XcodeGen).

Type-check recipe:

```bash
git -C ../itsytv-core archive origin/dev | tar -x -C /tmp/core-dev
cd /tmp/core-dev && swift build --build-system native --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk --build-path .build-265
cd <worktree> && swiftc -typecheck -swift-version 5 -enable-bare-slash-regex [-DAPPSTORE] \
  -target arm64-apple-macos14.0 -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
  -I /tmp/core-dev/.build-265/debug/Modules -parse-as-library $(find itsytv -name '*.swift')
```

Both variants (with and without `-DAPPSTORE`) type-check clean at this commit. `itsytvTests/DPadHitRegionTests.swift` is new; its logic was run locally against a stand-in `CompanionButton`, the real test only runs in CI.

## What changed

**Layout (`MenuBarView.swift`, `RemoteLayout` enum)**
- Remote tab geometry is measured from the physical Siri Remote, scaled so the clickpad is 150 pt: buttons 60, gaps 12, button group inset ~9 from the clickpad edges, clickpad 6 pt above Back/TV, Select 56 % of the clickpad, direction dots 9 pt inside the rim.
- Fixed an overflow: the direction-dot stacks padded *outside* their frame, making the remote content 190 pt wide in a 176 pt panel and shifting every inset by 7 pt.
- Everything else (title, tabs, text entry, app search, tiles, Now Playing) on a 12 pt gutter. Title 13 pt semibold. App tiles 72×43, radius 8, 12 pt row gap.
- Header: device name, then **keyboard and power** as 30 pt untinted glass circles (Messages' title-bar button size), 8 pt apart. **No close button, no "…" button.**
- Clickpad 16 pt below the tabs (the tab control's frame is 32 pt high around a ~24 pt visible control).

**Interaction**
- Whole clickpad is clickable: centre = Select, ring split into four 90° wedges (`DPadHitRegion`, `DPadGestureNSView`). Per-region tooltips; releasing outside the pressed region cancels; corners outside the circle pass clicks through.
- Panel options (Always on Top, Show App Search, Assign/Change/Remove Keyboard Shortcut, Unpair…) moved to a **right-click context menu** (`PanelOptionsMenu`), and mirrored in the menu-bar icon's menu while a remote is open (`buildPanelOptions`), because HIG requires context-menu items to also be in the main interface. The shortcut recorder popover is anchored to the header; the status menu opens it via `Notification.Name.showShortcutRecorder`.
- Unpair from any entry point now asks first (`AppController.confirmAndUnpair`, `NSAlert` raised above the panel's level; resign-key dismissal is suppressed while it is up).
- ⌘F switches to Apps, shows the search field and focuses it (was: toggled a preference).
- Keyboard button works from the Apps tab (switches to Remote).

**HIG copy and accessibility**
- Title-style menu items with real "…": Launch at Login, Check for Updates…, Quit Itsytv, Always on Top, Show App Search, Assign Keyboard Shortcut… ("hotkey" → "keyboard shortcut").
- Status-menu icons removed from the settings group (no symbol fit; HIG says all or none per group).
- Remote buttons, D-pad regions and Select are VoiceOver buttons with "Press and hold" actions; tooltips describe the action plus the key; Now Playing buttons have 28 pt hit regions, labels, tooltips; scrubber is VoiceOver-adjustable (±10 s); time labels 10 pt (macOS minimum).
- Placeholders use the system placeholder colour; "Type on Apple TV" is a plain text field, app search an `NSSearchField`.

## User design decisions (treat as fixed)

- **The Siri Remote hardware is the reference** for the remote tab. Measure it before changing proportions; grid/gutter rules apply only to app chrome.
- **Glass on glass is fine** (Apple's Find My does it). Don't propose replacing the remote buttons' glass with solid fills.
- Header = name + keyboard + power; options live in the context menu; no close / "…" buttons.
- The user judges against Apple's shipped apps (Messages, Find My) at real pixel sizes; screenshots are at 2× (48 px = 24 pt).

## Unverified — check in the first real build

1. Tab control in a 32 pt frame: clipped? (Raise to 36 if so.)
2. 30 pt header circles: size and look of `glassEffect(.regular.interactive(), in: Circle())`.
3. Right-click over the remote buttons/clickpad (AppKit gesture views) reaches the SwiftUI `.contextMenu`.
4. Panel closes on an outside click with **Always on Top** on (code says yes: `windowDidResignKey` dismisses unconditionally).
5. Shortcut recorder popover from the status menu appears and anchors correctly.
6. Unpair alert appears above the status-bar-level panel and Cancel returns to the remote.

## Open ideas (not done)

- Clicking the menu-bar icon while the remote is open shows the menu instead of closing the panel; most menu-bar apps toggle.
- ISSUES.md items are being handled on the review-fix branches above, not here.

HIG text source: developer.apple.com is JS-rendered; fetch `https://developer.apple.com/tutorials/data/design/human-interface-guidelines/<page>.json`.
