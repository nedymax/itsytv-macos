# Status Menu Interaction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make a left click on the menu-bar item toggle the remote, make a right or Control-click open its menu, give Apple TV rows a native-sized full-row selection highlight, and remove the Itsyhome promotion.

**Architecture:** Keep the existing floating panel and temporary `NSMenu` attachment. Isolate the mouse-event decision in a small pure enum/function so the left/right behavior is testable without AppKit event simulation. Keep the existing 40-point custom device row, but draw the menu highlight across the row and use the same content colors for labels and status text.

**Tech Stack:** Swift 5.10, AppKit, SwiftUI, XCTest.

**Spec:** User request and `HANDOFF.md` in the repository root.

## Global Constraints

- Target the shipped `origin/modern` UI line represented by this HIG worktree.
- Preserve right-click and Control-click as menu actions.
- Remove all user-visible `Try Itsyhome` menu code.
- Do not migrate the floating panel to an `NSPopover` in this change.

## Review Focus

- Left-click with the panel closed opens the last reachable paired device, and with the panel open dismisses it. Test both states.
- Right-click and Control-click always request the status menu. Test both event forms.
- Menu rows remain 40 points high and highlight the complete row while hovered or pressed. Keep the existing `DeviceMenuPresentationState` tests and source-level size check.
- The removed promo does not leave dead helper code or menu separators. Verify by searching the source.

### Task 1: Status-item click routing

**Files:**
- Modify: `itsytvTests/ShellStateTests.swift`
- Modify: `itsytv/UI/AppController.swift:181-199`

**Interfaces:**
- Produces `StatusItemClickAction` and `StatusItemClickAction.resolve(eventType:modifierFlags:)`.

- [ ] Write tests for left mouse up, right mouse up, and Control-click.
- [ ] Run the focused test and observe the missing symbol failure.
- [ ] Implement the pure decision and use it in `statusItemClicked` so left-click calls a new toggle path while menu clicks call `showMenu()`.
- [ ] Run the focused test and then the full available test/type-check command.

### Task 2: Device-row cleanup

**Files:**
- Modify: `itsytv/UI/AppController.swift:260-270, 304-314, 440-448, 942-981`

**Interfaces:**
- Keeps `DeviceMenuItemView` at `DS.ControlSize.deviceMenuItemHeight` and applies highlight state to the full row.

- [ ] Remove `shouldShowItsyhomePromo`, its menu insertion, and `createItsyhomePromoItem`.
- [ ] Ensure the row's highlight fill is inset only by the native menu's horizontal padding and covers the full 40-point row.
- [ ] Run a source search for the removed promo and verify no references remain.

### Task 3: Upstream comparison and migration report

**Files:**
- Create: `docs/upstream-review.md`

- [ ] Record the original repository commits reviewed, reusable fixes, fixes already present in the fork, and issues found in upstream patches.
- [ ] Record native menu versus floating panel upsides and limitations, with the current implementation's focus, positioning, and keyboard implications.

