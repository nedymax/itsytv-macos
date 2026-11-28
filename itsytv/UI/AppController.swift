import AppKit
import SwiftUI
import Observation
import ServiceManagement
import os.log
import ItsytvCore

private let log = Logger(subsystem: "com.itsytv.app", category: "Panel")

extension Notification.Name {
    /// Posted for ⌘F: show the Apps search field and put the insertion point in it.
    static let focusAppSearch = Notification.Name("com.itsytv.focusAppSearch")
    /// Posted by the menu bar icon's menu to open the open remote's shortcut recorder.
    static let showShortcutRecorder = Notification.Name("com.itsytv.showShortcutRecorder")
}

enum RemoteKeyboardMapping {
    static func button(for keyCode: UInt16) -> CompanionButton? {
        switch keyCode {
        case 126: .up
        case 125: .down
        case 123: .left
        case 124: .right
        case 36:  .select
        case 51:  .home
        case 53:  .menu
        case 49:  .playPause
        case 24:  .volumeUp
        case 27:  .volumeDown
        default:  nil
        }
    }
}

enum StatusItemClickAction: Equatable {
    case toggleRemote
    case showMenu
    case bringRemoteForward

    static func resolve(
        eventType: NSEvent.EventType?,
        modifierFlags: NSEvent.ModifierFlags,
        panelIsVisible: Bool = false,
        panelIsOnActiveSpace: Bool = true
    ) -> Self {
        if eventType == .rightMouseUp || modifierFlags.contains(.control) {
            return .showMenu
        }
        if panelIsVisible && !panelIsOnActiveSpace {
            return .bringRemoteForward
        }
        return .toggleRemote
    }
}

@MainActor
@Observable
final class RemoteKeyboardHighlightState {
    private(set) var heldButtons: [CompanionButton] = []

    func press(_ button: CompanionButton) {
        guard !heldButtons.contains(button) else { return }
        heldButtons.append(button)
    }

    @discardableResult
    func release(_ button: CompanionButton) -> Bool {
        let wasHeld = heldButtons.contains(button)
        heldButtons.removeAll { $0 == button }
        return wasHeld
    }

    func reset() {
        heldButtons.removeAll()
    }
}

@MainActor
final class AppController: NSObject, NSMenuDelegate {

    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    private let manager: AppleTVManager
    private let iconLoader: AppIconLoader
    private let keyboardHighlight = RemoteKeyboardHighlightState()
    private var isObservingManager = true
    private var panel: NSPanel?
    private var panelDeviceID: String?
    private var remoteWindow = RemoteWindow()
    private var keyboardMonitor: Any?
    private var alwaysOnTopObserver: NSObjectProtocol?
    private var lastAlwaysOnTopValue: Bool?
    private var pendingOpenTimeoutWorkItem: DispatchWorkItem?
    private var isReconfiguringPanel = false
    private var isPresentingAlert = false
    private var isDismissingPanel = false
    private var disconnectsOnDismissal = true

    init(manager: AppleTVManager, iconLoader: AppIconLoader) {
        self.manager = manager
        self.iconLoader = iconLoader
        super.init()
        setupStatusItem()
        rebuildMenu()
        startObserving()
        setupHotkeyHandler()
        manager.startScanning()
    }

    func cleanup() {
        removeKeyboardMonitor()
        if let observer = alwaysOnTopObserver {
            NotificationCenter.default.removeObserver(observer)
            alwaysOnTopObserver = nil
        }
        isObservingManager = false
        pendingOpenTimeoutWorkItem?.cancel()
        pendingOpenTimeoutWorkItem = nil
        HotkeyManager.shared.unregisterAll()
        panel?.close()
        panel = nil
        panelDeviceID = nil
        remoteWindow.closed()
        isDismissingPanel = false
    }

    private func setupHotkeyHandler() {
        HotkeyManager.shared.reregisterAll()
        HotkeyManager.shared.onHotkeyPressed = { [weak self] deviceID in
            guard let self else { return }
            // A hotkey only ever opens a paired device. Connecting to an
            // unpaired one starts pairing, which puts a PIN on the TV.
            guard KeychainStorage.load(for: deviceID) != nil else { return }
            let remoteOnCurrentDesktop = self.panel.map { $0.isVisible && $0.isOnActiveSpace } ?? false
            switch self.remoteWindow.hotkey(deviceID, remoteOnCurrentDesktop: remoteOnCurrentDesktop) {
            case .close:
                self.dismissPanel()
            case .open:
                self.openRemote(for: deviceID)
            }
        }
        manager.onDeviceIdentifierChanged = { [weak self] oldID, newID in
            self?.migrateDeviceSettings(from: oldID, to: newID)
        }
    }

    /// The Apple TV was renamed and the core moved its pairing to the new
    /// name. Bring along what the app stores per device.
    private func migrateDeviceSettings(from oldID: String, to newID: String) {
        HotkeyStorage.move(from: oldID, to: newID)

        let defaults = UserDefaults.standard
        if let origin = defaults.dictionary(forKey: "panelOrigin_\(oldID)") {
            if defaults.dictionary(forKey: "panelOrigin_\(newID)") == nil {
                defaults.set(origin, forKey: "panelOrigin_\(newID)")
            }
            defaults.removeObject(forKey: "panelOrigin_\(oldID)")
        }
        ItsyTVShortcuts.updateAppShortcutParameters()
    }

    private var pendingOpenDeviceID: String?

    func openRemote(for deviceID: String? = nil) {
        let targetID: String?
        if let deviceID {
            targetID = deviceID
        } else {
            // Pick the first discovered device that has stored credentials
            targetID = manager.discoveredDevices.first(where: { KeychainStorage.load(for: $0.id) != nil })?.id
        }
        guard let targetID else {
            log.debug("openRemote: no paired device to open")
            return
        }

        if remoteWindow.pick(targetID, connectionOpen: manager.connectionStatus != .disconnected) == .bringForward {
            bringPanelHere()
            return
        }

        if let device = manager.discoveredDevices.first(where: { $0.id == targetID }) {
            pendingOpenTimeoutWorkItem?.cancel()
            pendingOpenTimeoutWorkItem = nil
            connectAndShow(device)
        } else {
            log.debug("openRemote: device not discovered yet, waiting briefly")
            pendingOpenDeviceID = targetID
            pendingOpenTimeoutWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard self?.pendingOpenDeviceID == targetID else { return }
                self?.pendingOpenDeviceID = nil
                log.warning("openRemote: timed out waiting for device")
            }
            pendingOpenTimeoutWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: workItem)
        }
    }

    private func connectAndShow(_ device: AppleTVDevice) {
        if remoteWindow.isOpen, remoteWindow.deviceID != device.id {
            savePanelPosition()
            remoteWindow.connecting(to: device.id)
            panelDeviceID = device.id
        }
        manager.connect(to: device)
        if KeychainStorage.load(for: device.id) != nil {
            showPanel()
        }
    }

    // MARK: - Setup

    private func setupStatusItem() {
        if let button = statusItem.button {
            let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            if let icon = NSImage(systemSymbolName: "appletvremote.gen4.fill", accessibilityDescription: "ItsyTV")
                ?? NSImage(systemSymbolName: "appletvremote.gen4", accessibilityDescription: "ItsyTV")
                ?? NSImage(systemSymbolName: "appletv.fill", accessibilityDescription: "ItsyTV") {
                icon.isTemplate = true
                button.image = icon.withSymbolConfiguration(configuration)
            }
            // Handle clicks ourselves instead of attaching the menu permanently.
            // Left-click toggles the remote, while right-click opens the menu.
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        menu.delegate = self
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        let action = StatusItemClickAction.resolve(
            eventType: event?.type,
            modifierFlags: event?.modifierFlags ?? [],
            panelIsVisible: panel?.isVisible == true,
            panelIsOnActiveSpace: panel?.isOnActiveSpace ?? true
        )
        switch action {
        case .showMenu:
            showMenu()
        case .bringRemoteForward:
            bringPanelHere()
        case .toggleRemote:
            toggleRemote()
        }
    }

    private func toggleRemote() {
        if panel?.isVisible == true {
            dismissPanel()
            return
        }

        if manager.connectionStatus == .connected {
            showPanel()
            return
        }

        if let lastID = manager.lastConnectedDeviceID,
           KeychainStorage.load(for: lastID) != nil,
           manager.discoveredDevices.contains(where: { $0.id == lastID }) {
            openRemote(for: lastID)
        } else if manager.discoveredDevices.contains(where: { KeychainStorage.load(for: $0.id) != nil }) {
            openRemote()
        } else {
            // Nothing paired in range (first launch, or the TV is off): show the
            // device list so the click still does something and pairing is reachable.
            showMenu()
        }
    }

    /// Pop the status menu by temporarily attaching it, then detach on close
    /// (see `menuDidClose`) so the next click routes back to `statusItemClicked`.
    private func showMenu() {
        guard let button = statusItem.button else { return }
        let target = button.target
        let action = button.action
        statusItem.menu = menu
        // `performClick` is the AppKit path that gives an NSStatusItem its
        // native menu placement. Clear the action for the synthetic click so
        // it cannot re-enter `statusItemClicked` and toggle the panel.
        button.target = nil
        button.action = nil
        button.performClick(nil)
        button.target = target
        button.action = action
    }

    private func startObserving() {
        observeManagerChanges()
    }

    /// Register one observation pass. Observation invalidates the pass after a
    /// tracked manager property changes, so re-register from the main queue.
    private func observeManagerChanges() {
        guard isObservingManager else { return }
        withObservationTracking { [weak self] in
            guard let self else { return }
            _ = self.manager.connectionStatus
            _ = self.manager.discoveredDevices
            _ = self.manager.connectedDeviceID
            _ = self.manager.connectedDeviceName
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isObservingManager else { return }
                self.handleStateChange()
                self.observeManagerChanges()
            }
        }
    }

    private var lastKnownStatus: ConnectionStatus = .disconnected
    private var lastKnownDeviceCount: Int = 0
    private var pairingItem: PairingMenuItem?
    private func handleStateChange() {
        let currentStatus = manager.connectionStatus
        let currentDeviceCount = manager.discoveredDevices.count

        // Fulfill pending openRemote when the target device is discovered
        if let pendingID = pendingOpenDeviceID,
           let device = manager.discoveredDevices.first(where: { $0.id == pendingID }) {
            pendingOpenDeviceID = nil
            pendingOpenTimeoutWorkItem?.cancel()
            pendingOpenTimeoutWorkItem = nil
            connectAndShow(device)
            return
        }

        // The panel stays up when the manager moves straight to another device
        // (a hotkey or a Shortcut for a second Apple TV), so re-key it.
        // Otherwise the hotkey toggle, the saved position and the per-device
        // menu would all still refer to the previous Apple TV.
        if panel != nil, let currentID = manager.connectedDeviceID, currentID != panelDeviceID {
            savePanelPosition()
            panelDeviceID = currentID
            remoteWindow.connecting(to: currentID)
        }

        guard currentStatus != lastKnownStatus || currentDeviceCount != lastKnownDeviceCount else { return }
        lastKnownStatus = currentStatus
        lastKnownDeviceCount = currentDeviceCount
        if currentStatus != .pairing { pairingItem = nil }

        switch currentStatus {
        case .disconnected:
            // A transient connection loss must not dismiss an active remote.
            // The panel follows normal popover behavior and closes when focus
            // moves outside it or when the user explicitly closes it.
            rebuildMenu()
        case .connecting:
            if panel != nil {
                // Panel already open — SwiftUI will update content
            } else {
                rebuildMenu()
            }
        case .pairing:
            // PIN entry lives in the menu, and opening the menu takes focus
            // from the panel. Left up, the panel would be dismissed by that
            // focus change and take the pairing attempt down with it.
            dismissPanel(disconnecting: false)
            rebuildMenu()
        case .localNetworkDenied:
            rebuildMenu()
        case .error:
            rebuildMenu()
        case .connected:
            menu.cancelTracking()
            showPanel()
        }
    }

    // MARK: - Menu building

    private func rebuildMenu() {
        menu.removeAllItems()

        switch manager.connectionStatus {
        case .disconnected:
            buildDeviceList()
        case .connecting:
            if panel != nil { return }
            let item = NSMenuItem(title: "Connecting…", action: nil, keyEquivalent: "")
            item.image = menuSymbol(named: "arrow.triangle.2.circlepath", accessibilityDescription: "Connecting")
            item.isEnabled = false
            menu.addItem(item)
        case .pairing:
            // Reuse the item across menu reopens so typed digits and the
            // post-submit spinner survive while tvOS confirms the PIN.
            let pairing = pairingItem ?? PairingMenuItem(manager: manager)
            pairingItem = pairing
            menu.addItem(pairing)
        case .localNetworkDenied:
            let title = NSMenuItem(title: "Local network access is off", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            let details = NSMenuItem(title: "Turn on Itsytv under Local Network", action: nil, keyEquivalent: "")
            details.isEnabled = false
            menu.addItem(details)
            menu.addItem(NSMenuItem.separator())
            menu.addItem(createActionItem(title: "Open Privacy & Security…", symbolName: "hand.raised") {
                SystemSettingsPane.privacySecurity.open()
            })
            menu.addItem(createActionItem(title: "Cancel") { [weak self] in
                self?.manager.disconnect()
            })
        case .error(let message):
            let errorItem = NSMenuItem(title: message, action: nil, keyEquivalent: "")
            errorItem.image = menuSymbol(named: "exclamationmark.triangle.fill", accessibilityDescription: "Connection error")
            errorItem.isEnabled = false
            menu.addItem(errorItem)
            menu.addItem(NSMenuItem.separator())
            let dismissItem = createActionItem(title: "Dismiss", symbolName: "xmark.circle") { [weak self] in
                self?.manager.disconnect()
            }
            menu.addItem(dismissItem)
        case .connected:
            buildDeviceList()
            buildPanelOptions()
        }

        switch manager.connectionStatus {
        case .pairing, .connecting, .localNetworkDenied:
            break
        default:
            menu.addItem(NSMenuItem.separator())
            let loginItem = createCheckboxItem(
                title: "Launch at Login",
                isOn: SMAppService.mainApp.status == .enabled
            ) {
                do {
                    if SMAppService.mainApp.status == .enabled {
                        try SMAppService.mainApp.unregister()
                    } else {
                        try SMAppService.mainApp.register()
                    }
                } catch {
                    log.error("Failed to toggle login item: \(error.localizedDescription)")
                    let alert = NSAlert()
                    alert.messageText = "Could not update Launch at Login"
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
            menu.addItem(loginItem)
            #if !APPSTORE
            let updateItem = createActionItem(title: "Check for Updates…") {
                UpdateChecker.check()
            }
            menu.addItem(updateItem)
            #endif
            let quitItem = createActionItem(title: "Quit Itsytv") {
                NSApplication.shared.terminate(nil)
            }
            menu.addItem(quitItem)
        }
    }

    /// Mirrors the panel's context menu so its options are reachable without it.
    private func buildPanelOptions() {
        guard panel != nil, let deviceID = manager.connectedDeviceID else { return }
        let defaults = UserDefaults.standard
        menu.addItem(NSMenuItem.separator())
        menu.addItem(createCheckboxItem(
            title: "Always on Top",
            isOn: defaults.object(forKey: "alwaysOnTop") as? Bool ?? true
        ) {
            defaults.set(!(defaults.object(forKey: "alwaysOnTop") as? Bool ?? true), forKey: "alwaysOnTop")
        })
        menu.addItem(createCheckboxItem(
            title: "Show App Search",
            isOn: defaults.bool(forKey: "showAppsSearch")
        ) {
            defaults.set(!defaults.bool(forKey: "showAppsSearch"), forKey: "showAppsSearch")
        })
        menu.addItem(createCheckboxItem(
            title: "Show Now Playing Controls",
            isOn: defaults.object(forKey: "showNowPlaying") as? Bool ?? true
        ) {
            defaults.set(!(defaults.object(forKey: "showNowPlaying") as? Bool ?? true), forKey: "showNowPlaying")
        })
        let shortcut = HotkeyStorage.load(deviceID: deviceID)
        menu.addItem(createActionItem(title: PanelOptions.shortcutTitle(for: shortcut)) {
            NotificationCenter.default.post(name: .showShortcutRecorder, object: nil)
        })
        if shortcut != nil {
            menu.addItem(createActionItem(title: "Remove Keyboard Shortcut") {
                HotkeyStorage.save(deviceID: deviceID, keys: nil)
            })
        }
        menu.addItem(createActionItem(title: "Unpair…") { [weak self] in
            self?.confirmAndUnpair()
        })
    }

    private func buildDeviceList() {
        if manager.discoveredDevices.isEmpty {
            let scanning = NSMenuItem(title: "Scanning for Devices…", action: nil, keyEquivalent: "")
            scanning.image = menuSymbol(named: "antenna.radiowaves.left.and.right", accessibilityDescription: "Scanning for devices")
            scanning.isEnabled = false
            menu.addItem(scanning)
        } else {
            let sorted = manager.discoveredDevices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            for device in sorted {
                let isPaired = KeychainStorage.load(for: device.id) != nil
                let item = createDeviceItem(device: device, isPaired: isPaired)
                menu.addItem(item)
            }
        }
    }

    private func createDeviceItem(device: AppleTVDevice, isPaired: Bool) -> NSMenuItem {
        let isConnected = manager.connectionStatus == .connected && manager.connectedDeviceID == device.id
        let state = DeviceMenuPresentationState(isConnected: isConnected, isPaired: isPaired)
        let view = DeviceMenuItemView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: DS.ControlSize.menuItemWidth,
                height: DS.ControlSize.menuItemHeight
            ),
            deviceName: device.name,
            state: state,
            closesMenuOnAction: isPaired
        )
        view.onAction = { [weak self] in self?.openRemote(for: device.id) }
        let item = NSMenuItem(title: device.name, action: nil, keyEquivalent: "")
        item.view = view

        if let keys = HotkeyStorage.load(deviceID: device.id) {
            if let registrationError = HotkeyManager.shared.registrationFailures[device.id] {
                view.setShortcutStatus("Shortcut inactive", isError: true)
                view.toolTip = registrationError.localizedDescription
            } else if let keyEquivalent = keys.menuKeyEquivalent {
                view.setShortcutStatus(keys.displayString, isError: false)
                item.keyEquivalent = keyEquivalent
                item.keyEquivalentModifierMask = keys.menuModifierFlags
            }
        }
        return item
    }

    private func createActionItem(title: String, symbolName: String? = nil, action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, action: action)
        if let symbolName {
            item.image = menuSymbol(named: symbolName, accessibilityDescription: title)
        }
        return item
    }

    private func createCheckboxItem(title: String, isOn: Bool, action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, action: action)
        item.state = isOn ? .on : .off
        return item
    }

    private func menuSymbol(named name: String, accessibilityDescription: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(configuration) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    // MARK: - Panel

    private func showPanel() {
        if panel != nil {
            bringPanelHere()
            return
        }

        let panelContent = PanelContentView(
            onUnpair: { [weak self] in self?.confirmAndUnpair() },
            onDismiss: { [weak self] in self?.dismissPanel() }
        )
            .environment(manager)
            .environment(iconLoader)
            .environment(keyboardHighlight)

        let hostingView = NSHostingView(rootView: panelContent)
        hostingView.safeAreaRegions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        let surface = makePanelSurface(hostingView: hostingView)

        let alwaysOnTop = UserDefaults.standard.object(forKey: "alwaysOnTop") as? Bool ?? true
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 176, height: 400),
            styleMask: alwaysOnTop ? [.nonactivatingPanel] : [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.contentView = surface
        panel.onRequestClose = { [weak self] in
            self?.dismissPanel()
        }
        panel.isFloatingPanel = alwaysOnTop
        lastAlwaysOnTopValue = alwaysOnTop
        panel.level = alwaysOnTop ? .statusBar : .normal
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.animationBehavior = .none
        panel.alphaValue = 0
        // Match system popovers: retain AppKit's soft window shadow. The glass
        // surface itself supplies the rounded edge treatment.
        panel.hasShadow = true

        panel.makeKeyAndOrderFront(nil)

        // AppKit constrains status-bar-level panels while ordering them. Resolve
        // and restore the position only after the window is on screen, while it
        // is still transparent, so no offscreen movement is exposed.
        if let origin = PanelPositioning.resolvedOrigin(
            savedOrigin: savedPanelOrigin(panelHeight: panel.frame.height),
            panelSize: panel.frame.size,
            visibleFrames: NSScreen.screens.map(\.visibleFrame),
            statusItemFrame: statusItem.button?.window?.frame
        ) {
            panel.setFrameOrigin(origin)
        }

        panel.contentView?.layoutSubtreeIfNeeded()
        panel.contentView?.displayIfNeeded()
        panel.invalidateShadow()
        panel.alphaValue = 1

        // Do not assign initial keyboard focus to the first SwiftUI control.
        // The normal key-view loop remains available as soon as the user presses Tab.
        DispatchQueue.main.async { [weak panel] in
            panel?.makeFirstResponder(nil)
        }

        self.panel = panel
        self.panelDeviceID = manager.connectedDeviceID
        if let deviceID = manager.connectedDeviceID { remoteWindow.opened(for: deviceID) }
        installKeyboardMonitor()

        // Observe "Always on top" toggle changes while panel is open
        alwaysOnTopObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel else { return }
                let onTop = UserDefaults.standard.object(forKey: "alwaysOnTop") as? Bool ?? true
                guard onTop != self.lastAlwaysOnTopValue else { return }
                self.lastAlwaysOnTopValue = onTop
                self.isReconfiguringPanel = true
                panel.isFloatingPanel = onTop
                panel.level = onTop ? .statusBar : .normal
                panel.styleMask = onTop ? [.nonactivatingPanel] : [.borderless]
                panel.orderOut(nil)
                panel.makeKeyAndOrderFront(nil)
                panel.invalidateShadow()
                DispatchQueue.main.async { [weak self] in
                    self?.isReconfiguringPanel = false
                }
            }
        }
    }

    private func makePanelSurface(hostingView: NSView) -> NSView {
        let panelCornerRadius: CGFloat = 14
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            hostingView.translatesAutoresizingMaskIntoConstraints = true
            hostingView.frame = NSRect(x: 0, y: 0, width: 176, height: 400)
            hostingView.autoresizingMask = [.width, .height]
            let glass = NSGlassEffectView(frame: hostingView.frame)
            glass.style = .regular
            glass.cornerRadius = panelCornerRadius
            glass.wantsLayer = true
            glass.layer?.cornerRadius = panelCornerRadius
            glass.layer?.cornerCurve = .continuous
            glass.layer?.masksToBounds = true
            glass.contentView = hostingView
            return glass
        }
        #endif

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        let vibrancy = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 176, height: 400))
        vibrancy.material = .popover
        vibrancy.state = .active
        vibrancy.wantsLayer = true
        vibrancy.layer?.cornerRadius = panelCornerRadius
        vibrancy.layer?.cornerCurve = .continuous
        vibrancy.layer?.masksToBounds = true
        vibrancy.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: vibrancy.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: vibrancy.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: vibrancy.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: vibrancy.trailingAnchor),
        ])
        return vibrancy
    }

    /// Show the existing panel on the user's current Space and bring it forward.
    private func bringPanelHere() {
        guard let panel else { return }
        panel.collectionBehavior.insert(.moveToActiveSpace)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if let origin = PanelPositioning.resolvedOrigin(
            savedOrigin: panel.frame.origin,
            panelSize: panel.frame.size,
            visibleFrames: NSScreen.screens.map(\.visibleFrame),
            statusItemFrame: nil
        ) {
            panel.setFrameOrigin(origin)
        }
    }

    /// Close the panel. By default that also ends the session; pass `false`
    /// when the connection has moved on to something the panel doesn't show.
    private func dismissPanel(disconnecting: Bool = true) {
        guard let panel, !isDismissingPanel else { return }
        isDismissingPanel = true
        disconnectsOnDismissal = disconnecting
        removeKeyboardMonitor()
        if let observer = alwaysOnTopObserver {
            NotificationCenter.default.removeObserver(observer)
            alwaysOnTopObserver = nil
        }
        savePanelPosition()
        panel.ignoresMouseEvents = true

        let fadeDuration = panelFadeDuration
        guard fadeDuration > 0 else {
            finishPanelDismissal(panel)
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = fadeDuration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak panel] in
            DispatchQueue.main.async {
                guard let self, let panel else { return }
                self.finishPanelDismissal(panel)
            }
        }
    }

    /// Unpairing deletes the stored credentials and needs a new PIN to undo,
    /// so ask first. The alert takes key status from the panel; hold off the
    /// resign-key dismissal while it is up so Cancel returns to the remote.
    private func confirmAndUnpair() {
        guard !isPresentingAlert else { return }
        guard let deviceID = manager.connectedDeviceID else {
            manager.disconnect()
            return
        }
        let deviceName = manager.connectedDeviceName ?? "Apple TV"

        let alert = NSAlert()
        alert.messageText = "Unpair “\(deviceName)”?"
        alert.informativeText = "To use this remote again, you’ll need to pair with a new PIN from your Apple TV."
        alert.addButton(withTitle: "Unpair")
        alert.addButton(withTitle: "Cancel")
        if let panel {
            // The remote can float at status-bar level; keep the alert above it.
            alert.window.level = NSWindow.Level(rawValue: max(panel.level.rawValue, NSWindow.Level.modalPanel.rawValue) + 1)
        }

        isPresentingAlert = true
        NSApp.activate(ignoringOtherApps: true)
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        isPresentingAlert = false

        guard confirmed else {
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        Pairing.forget(deviceID)
        manager.disconnect()
    }

    private var panelFadeDuration: TimeInterval {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
    }

    private func finishPanelDismissal(_ panel: NSPanel) {
        guard self.panel === panel else {
            isDismissingPanel = false
            return
        }

        // Hide the complete composited window before changing connection state;
        // otherwise SwiftUI redraws the glass while it is still fading onscreen.
        panel.animationBehavior = .none
        panel.orderOut(nil)
        panel.delegate = nil
        panel.close()
        self.panel = nil
        panelDeviceID = nil
        remoteWindow.closed()
        lastAlwaysOnTopValue = nil
        isDismissingPanel = false
        if disconnectsOnDismissal, manager.connectionStatus != .disconnected {
            manager.disconnect()
        }
        disconnectsOnDismissal = true
    }

    private func savePanelPosition() {
        guard let frame = panel?.frame else {
            log.debug("save: no panel frame")
            return
        }
        guard let deviceID = panelDeviceID else {
            log.debug("save: no panelDeviceID")
            return
        }
        // Save top-left corner (x, maxY) — the visual anchor point.
        // AppKit origin is bottom-left, but top-left stays stable
        // regardless of panel height changes from SwiftUI layout.
        let dict: [String: CGFloat] = ["x": frame.minX, "topY": frame.maxY]
        UserDefaults.standard.set(dict, forKey: "panelOrigin_\(deviceID)")
        log.info("save: topLeft (\(frame.minX), \(frame.maxY)) for device \(deviceID)")
    }

    private func savedPanelOrigin(panelHeight: CGFloat) -> NSPoint? {
        guard let deviceID = manager.connectedDeviceID else {
            log.debug("restore: no connectedDeviceID")
            return nil
        }
        let key = "panelOrigin_\(deviceID)"
        guard let dict = UserDefaults.standard.dictionary(forKey: key) else {
            log.debug("restore: no saved value for key \(key)")
            return nil
        }
        guard let x = dict["x"] as? CGFloat, let topY = dict["topY"] as? CGFloat else {
            log.debug("restore: bad dict format: \(dict)")
            return nil
        }
        // Convert top-left back to AppKit bottom-left origin
        let origin = NSPoint(x: x, y: topY - panelHeight)
        log.info("restore: topLeft (\(x), \(topY)) → origin (\(origin.x), \(origin.y)) for device \(deviceID)")
        return origin
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, let panel = self.panel,
                  PanelKeyboardRouting.shouldHandle(
                    panelIsVisible: panel.isVisible,
                    panelIsKey: panel.isKeyWindow,
                    panelIsApplicationKeyWindow: NSApp.keyWindow === panel,
                    eventTargetsPanel: event.window === panel
                  ) else { return event }
            if event.type == .keyUp {
                if self.handleRemoteKeyUp(event) { return nil }
            } else if self.handleRemoteKeyDown(event) {
                return nil
            }
            return event
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyboardMonitor {
            NSEvent.removeMonitor(monitor)
            keyboardMonitor = nil
        }
        keyboardHighlight.reset()
    }

    private func handleRemoteKeyDown(_ event: NSEvent) -> Bool {
        // Cmd shortcuts work even when text input is focused
        if event.modifierFlags.contains(.command) {
            switch event.keyCode {
            case 40: // Cmd+K
                manager.keyboardToggleCounter &+= 1
                manager.triggerKeyboardBlink(.siri)
                return true
            case 3: // Cmd+F
                NotificationCenter.default.post(name: .focusAppSearch, object: nil)
                return true
            default:
                break
            }
        }

        // Cmd+Shift shortcuts
        if event.modifierFlags.contains([.command, .shift]) {
            switch event.keyCode {
            case 46: // Cmd+Shift+M
                manager.toggleMute()
                manager.triggerKeyboardBlink(.siri)
                return true
            default:
                break
            }
        }

        // Ignore when any text input is focused (field editor, NSTextField, or SwiftUI text)
        if let responder = panel?.firstResponder {
            var r: NSResponder? = responder
            while let current = r {
                if current is NSText || current is NSTextField { return false }
                r = current.nextResponder
            }
        }

        let button = RemoteKeyboardMapping.button(for: event.keyCode)
        guard let button else { return false }
        keyboardHighlight.press(button)
        manager.pressButton(button)
        if !event.isARepeat {
            manager.triggerKeyboardBlink(button)
        }
        return true
    }

    private func handleRemoteKeyUp(_ event: NSEvent) -> Bool {
        guard let button = RemoteKeyboardMapping.button(for: event.keyCode) else { return false }
        return keyboardHighlight.release(button)
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        manager.refreshScanning()
        rebuildMenu()
    }

    func menuDidClose(_ menu: NSMenu) {
        setHighlightedDeviceItem(nil)
        // Detach so the next status-item click routes to `statusItemClicked`
        // rather than re-opening the menu automatically.
        statusItem.menu = nil
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        setHighlightedDeviceItem(item)
    }

    private func setHighlightedDeviceItem(_ highlightedItem: NSMenuItem?) {
        for item in menu.items {
            (item.view as? DeviceMenuItemView)?.setMenuHighlighted(item === highlightedItem)
        }
    }
}

// MARK: - Panel SwiftUI content

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() {
        handler()
    }
}

enum DeviceMenuPresentationState: Equatable {
    case connected
    case paired
    case available

    init(isConnected: Bool, isPaired: Bool) {
        if isConnected {
            self = .connected
        } else if isPaired {
            self = .paired
        } else {
            self = .available
        }
    }

    var detail: String {
        switch self {
        case .connected: "Connected"
        case .paired: "Paired"
        case .available: "Not paired"
        }
    }

    var usesAccentColor: Bool { self != .available }
}

private final class DeviceStatusIconView: NSView {
    let usesAccentColor: Bool
    private let imageView: NSImageView

    init(frame: NSRect, usesAccentColor: Bool, accessibilityDescription: String) {
        self.usesAccentColor = usesAccentColor
        imageView = NSImageView(frame: frame.insetBy(dx: 6, dy: 6))
        super.init(frame: frame)
        imageView.frame.origin = NSPoint(x: 6, y: 6)
        imageView.image = NSImage(systemSymbolName: "appletv.fill", accessibilityDescription: accessibilityDescription)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.contentTintColor = .white
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        imageView.frame = bounds.insetBy(dx: 5, dy: 5)
    }

    override func draw(_ dirtyRect: NSRect) {
        (usesAccentColor ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

private final class DeviceMenuItemView: NSView {
    var onAction: (() -> Void)?
    private let closesMenuOnAction: Bool
    private let icon: DeviceStatusIconView
    private let nameLabel: NSTextField
    private let shortcutLabel: NSTextField
    private var isMenuHighlighted = false
    private var isPointerInside = false
    private var isPressed = false

    init(
        frame: NSRect,
        deviceName: String,
        state: DeviceMenuPresentationState,
        closesMenuOnAction: Bool
    ) {
        self.closesMenuOnAction = closesMenuOnAction
        icon = DeviceStatusIconView(
            frame: .zero,
            usesAccentColor: state.usesAccentColor,
            accessibilityDescription: deviceName
        )
        nameLabel = NSTextField(labelWithString: deviceName)
        shortcutLabel = NSTextField(labelWithString: "")
        super.init(frame: frame)

        setAccessibilityLabel("\(deviceName), \(state.detail)")
        setAccessibilityRole(.button)

        addSubview(icon)
        nameLabel.font = .menuFont(ofSize: 0)
        nameLabel.lineBreakMode = .byTruncatingTail
        addSubview(nameLabel)

        shortcutLabel.font = .menuFont(ofSize: 11)
        shortcutLabel.textColor = .tertiaryLabelColor
        shortcutLabel.alignment = .right
        addSubview(shortcutLabel)
        updateTrackingAreas()
        layoutSubtreeIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setShortcutStatus(_ value: String, isError: Bool) {
        shortcutLabel.stringValue = value
        shortcutLabel.textColor = isError ? .systemRed : .tertiaryLabelColor
    }

    func setMenuHighlighted(_ highlighted: Bool) {
        isMenuHighlighted = highlighted
        if !highlighted { isPressed = false }
        updateContentColors()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func layout() {
        super.layout()
        let verticalInset = max(0, (bounds.height - 22) / 2)
        icon.frame = NSRect(x: 10, y: verticalInset, width: 22, height: 22)

        let textX = icon.frame.maxX + 8
        let shortcutWidth: CGFloat = 72
        let shortcutX = max(textX, bounds.width - 10 - shortcutWidth)
        nameLabel.frame = NSRect(
            x: textX,
            y: (bounds.height - 17) / 2,
            width: max(0, shortcutX - textX - 8),
            height: 17
        )
        shortcutLabel.frame = NSRect(
            x: shortcutX,
            y: (bounds.height - 16) / 2,
            width: max(0, bounds.width - shortcutX - 10),
            height: 16
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        updateContentColors()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        updateContentColors()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPointerInside = true
        isPressed = true
        updateContentColors()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let releasedInside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateContentColors()
        needsDisplay = true
        guard releasedInside else { return }
        if closesMenuOnAction {
            enclosingMenuItem?.menu?.cancelTracking()
            DispatchQueue.main.async { [weak self] in self?.onAction?() }
        } else {
            onAction?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isMenuHighlighted || isPointerInside || isPressed else { return }
        NSColor.unemphasizedSelectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 6, yRadius: 6).fill()
    }

    private func updateContentColors() {
        let isHighlighted = isMenuHighlighted || isPointerInside || isPressed
        nameLabel.textColor = isHighlighted ? .selectedMenuItemTextColor : .labelColor
        if shortcutLabel.textColor != .systemRed {
            shortcutLabel.textColor = isHighlighted ? .selectedMenuItemTextColor.withAlphaComponent(0.7) : .tertiaryLabelColor
        }
    }
}

// MARK: - Key-capable panel

private final class KeyablePanel: NSPanel {
    var onRequestClose: (() -> Void)?

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "w":
            onRequestClose?()
            return true
        case "h":
            NSApp.hide(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// The panel's options, shown when people Control-click or right-click the
/// remote. The same items appear in the menu bar icon's menu while a remote is
/// open, since a context menu is hidden by default.
struct PanelOptionsMenu: View {
    let deviceID: String?
    @Binding var currentShortcut: ShortcutKeys?
    let onAssignShortcut: () -> Void
    let onUnpair: () -> Void
    @AppStorage("alwaysOnTop") private var alwaysOnTop = true
    @AppStorage("showAppsSearch") private var showAppsSearch = false
    @AppStorage("showNowPlaying") private var showNowPlaying = true

    var body: some View {
        Toggle("Always on Top", isOn: $alwaysOnTop)
        Toggle("Show App Search", isOn: $showAppsSearch)
        Toggle("Show Now Playing Controls", isOn: $showNowPlaying)
        Divider()
        Button(PanelOptions.shortcutTitle(for: currentShortcut), action: onAssignShortcut)
            .disabled(deviceID == nil)
        if let deviceID, currentShortcut != nil {
            Button("Remove Keyboard Shortcut") {
                HotkeyStorage.save(deviceID: deviceID, keys: nil)
                currentShortcut = nil
            }
        }
        Divider()
        Button("Unpair…", role: .destructive, action: onUnpair)
    }
}

enum PanelOptions {
    static func shortcutTitle(for keys: ShortcutKeys?) -> String {
        if let keys {
            return "Change Keyboard Shortcut (\(keys.displayString))…"
        }
        return "Assign Keyboard Shortcut…"
    }
}

struct ShortcutRecorderView: View {
    let deviceID: String
    let onRecorded: (ShortcutKeys?) -> Void
    @State private var isRecording = false
    @State private var recordedKeys: ShortcutKeys?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 12) {
            Text(displayText)
                .font(.system(.title2, design: .monospaced))
                .foregroundStyle(isRecording && recordedKeys == nil ? .secondary : .primary)
                .frame(minWidth: 100, minHeight: 30)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.secondary.opacity(0.15))
                .cornerRadius(8)

            Text("Use ⌘, ⌥, ⌃, ⇧ with a key")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Shortcut error: \(errorMessage)")
            }

            HStack(spacing: 12) {
                Button("Cancel") {
                    onRecorded(HotkeyStorage.load(deviceID: deviceID))
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    if let keys = recordedKeys {
                        switch HotkeyStorage.save(deviceID: deviceID, keys: keys) {
                        case .success:
                            errorMessage = nil
                            onRecorded(keys)
                        case .failure(let error):
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recordedKeys == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 220, idealWidth: 240)
        .background(ShortcutRecorderHelper(isRecording: $isRecording, recordedKeys: $recordedKeys))
        .onAppear {
            isRecording = true
            recordedKeys = HotkeyStorage.load(deviceID: deviceID)
        }
        .onDisappear {
            isRecording = false
        }
    }

    private var displayText: String {
        if let keys = recordedKeys {
            return keys.displayString
        }
        return isRecording ? "Press keys…" : "None"
    }
}

struct ShortcutRecorderHelper: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var recordedKeys: ShortcutKeys?

    func makeNSView(context: Context) -> ShortcutRecorderNSView {
        let view = ShortcutRecorderNSView()
        view.onShortcutRecorded = { keys in
            recordedKeys = keys
        }
        return view
    }

    func updateNSView(_ nsView: ShortcutRecorderNSView, context: Context) {
        nsView.isRecording = isRecording
    }
}

final class ShortcutRecorderNSView: NSView {
    var isRecording = false
    var onShortcutRecorded: ((ShortcutKeys) -> Void)?
    private var monitor: Any?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            setupMonitor()
        } else {
            removeMonitor()
        }
    }

    private func setupMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording, let window = self.window,
                  window.isKeyWindow, NSApp.keyWindow === window, event.window === window else { return event }

            // Only the four real modifiers count. The device-independent mask
            // also carries Caps Lock, Fn and the numeric-pad flag, which would
            // let a bare key through — and a bare key registered as a global
            // hotkey stops working in every other app.
            let modifiers = event.modifierFlags.intersection(ShortcutKeys.allowedModifiers)

            // Require at least one modifier
            guard !modifiers.isEmpty else { return event }

            // Ignore if only modifier keys pressed (no actual key)
            let keyCode = event.keyCode
            let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63] // Cmd, Shift, Option, Ctrl variants
            if modifierKeyCodes.contains(keyCode) { return event }

            let keys = ShortcutKeys(modifiers: modifiers.rawValue, keyCode: keyCode)
            DispatchQueue.main.async {
                self.onShortcutRecorded?(keys)
            }
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        removeMonitor()
    }
}

struct PanelContentView: View {
    @Environment(AppleTVManager.self) private var manager
    let onUnpair: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            switch manager.connectionStatus {
            case .disconnected, .connecting, .connected:
                RemoteControlView(onUnpair: onUnpair)
            case .localNetworkDenied:
                LocalNetworkDeniedView()
            case .error(let message):
                ErrorView(message: message, onUnpair: onUnpair, onDismiss: onDismiss)
            default:
                EmptyView()
            }
        }
        .frame(width: 176)
    }
}

// MARK: - NSWindowDelegate

extension AppController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSPanel) === panel,
              !isReconfiguringPanel, !isPresentingAlert else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel,
                  !panel.isKeyWindow,
                  !self.isReconfiguringPanel, !self.isPresentingAlert else { return }
            self.dismissPanel()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSPanel) === panel {
            savePanelPosition()
            if manager.connectionStatus != .disconnected {
                manager.disconnect()
            }
            panel = nil
            panelDeviceID = nil
            remoteWindow.closed()
        }
    }
}

// MARK: - Pairing menu item

final class PairingMenuItem: NSMenuItem {

    private let manager: AppleTVManager
    private var digits: [Int?] = [nil, nil, nil, nil]
    private var digitLabels: [NSTextField] = []
    private var digitBoxes: [NSView] = []
    private weak var containerView: PairingContainerView?
    private weak var titleLabel: NSTextField?
    private weak var spinner: NSProgressIndicator?
    private(set) var isSubmitted = false

    init(manager: AppleTVManager) {
        self.manager = manager
        super.init(title: "Pairing", action: nil, keyEquivalent: "")
        self.view = buildView()
    }

    required init(coder: NSCoder) {
        fatalError()
    }

    private var currentIndex: Int {
        digits.firstIndex(where: { $0 == nil }) ?? 4
    }

    private func buildView() -> NSView {
        let width = DS.ControlSize.menuItemWidth
        let padding = DS.Spacing.lg

        // Layout
        let digitBoxSize: CGFloat = 44
        let digitBoxSpacing: CGFloat = DS.Spacing.sm
        let allDigitsWidth = digitBoxSize * 4 + digitBoxSpacing * 3
        let titleHeight: CGFloat = 17
        let closeButtonSize: CGFloat = 20
        let topPadding = DS.Spacing.md
        let afterTitle = DS.Spacing.md
        let bottomPadding = DS.Spacing.lg

        let totalHeight = topPadding + titleHeight + afterTitle + digitBoxSize + bottomPadding

        let container = PairingContainerView(
            frame: NSRect(x: 0, y: 0, width: width, height: totalHeight),
            onDigit: { [weak self] digit in self?.enterDigit(digit) },
            onBackspace: { [weak self] in self?.backspace() },
            onCancel: { [weak self] in self?.manager.disconnect() }
        )
        containerView = container

        // Title
        let titleY = totalHeight - topPadding - titleHeight
        let title = NSTextField(labelWithString: "Enter PIN from your Apple TV")
        title.frame = NSRect(x: padding, y: titleY, width: width - padding * 2 - closeButtonSize - DS.Spacing.sm, height: titleHeight)
        title.font = DS.Typography.labelMedium
        title.textColor = DS.Colors.foreground
        container.addSubview(title)
        titleLabel = title

        // Close (X) button — top right
        let closeX = width - padding - closeButtonSize
        let closeY = titleY + (titleHeight - closeButtonSize) / 2
        let closeButton = CloseButton(frame: NSRect(x: closeX, y: closeY, width: closeButtonSize, height: closeButtonSize))
        closeButton.onPress = { [weak self] in
            self?.manager.disconnect()
        }
        container.addSubview(closeButton)

        // Digit boxes — centered
        let digitsY = titleY - afterTitle - digitBoxSize
        let digitsX = (width - allDigitsWidth) / 2
        let digitBoxBg = NSColor.controlBackgroundColor
        let digitBoxBorder = NSColor.separatorColor
        let digitBoxFocusBorder = NSColor.keyboardFocusIndicatorColor

        for i in 0..<4 {
            let boxX = digitsX + CGFloat(i) * (digitBoxSize + digitBoxSpacing)
            let box = DigitBoxView(frame: NSRect(x: boxX, y: digitsY, width: digitBoxSize, height: digitBoxSize))
            box.bgColor = digitBoxBg
            box.borderColor = digitBoxBorder
            box.focusBorderColor = digitBoxFocusBorder
            container.addSubview(box)
            digitBoxes.append(box)

            let labelHeight: CGFloat = 22
            let labelY = (digitBoxSize - labelHeight) / 2
            let label = NSTextField(labelWithString: "")
            label.frame = NSRect(x: 0, y: labelY, width: digitBoxSize, height: labelHeight)
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .semibold)
            label.textColor = DS.Colors.foreground
            label.alignment = .center
            box.addSubview(label)
            digitLabels.append(label)
        }

        let spinnerSize: CGFloat = 24
        let spinner = NSProgressIndicator(frame: NSRect(
            x: (width - spinnerSize) / 2,
            y: digitsY + (digitBoxSize - spinnerSize) / 2,
            width: spinnerSize,
            height: spinnerSize
        ))
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        container.addSubview(spinner)
        self.spinner = spinner

        updateDigitDisplay()
        return container
    }

    func enterDigit(_ digit: Int) {
        guard !isSubmitted, currentIndex < 4 else { return }
        digits[currentIndex] = digit
        updateDigitDisplay()
        if currentIndex == 4 {
            isSubmitted = true
            showSubmitted()
            let pin = digits.compactMap { $0 }.map(String.init).joined()
            manager.submitPIN(pin)
        }
    }

    /// Lock the PIN while the Apple TV verifies it, which can take a while.
    private func showSubmitted() {
        titleLabel?.stringValue = "Pairing with Apple TV…"
        digitBoxes.forEach { $0.alphaValue = 0.3 }
        spinner?.startAnimation(nil)
    }

    func backspace() {
        let idx = currentIndex - 1
        guard !isSubmitted, idx >= 0 else { return }
        digits[idx] = nil
        updateDigitDisplay()
    }

    private func updateDigitDisplay() {
        for (i, label) in digitLabels.enumerated() {
            label.stringValue = digits[i].map(String.init) ?? ""
        }
        for (i, box) in digitBoxes.enumerated() {
            if let digitBox = box as? DigitBoxView {
                digitBox.isFocused = i == currentIndex
                digitBox.needsDisplay = true
            }
        }
    }
}

// MARK: - Digit box

private final class DigitBoxView: NSView {

    var bgColor: NSColor = .gray
    var borderColor: NSColor = .darkGray
    var focusBorderColor: NSColor = .black
    var isFocused = false

    override func draw(_ dirtyRect: NSRect) {
        bgColor.setFill()
        let path = NSBezierPath(roundedRect: bounds, xRadius: DS.Radius.md, yRadius: DS.Radius.md)
        path.fill()

        let strokeColor = isFocused ? focusBorderColor : borderColor
        strokeColor.setStroke()
        let strokePath = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: DS.Radius.md, yRadius: DS.Radius.md)
        strokePath.lineWidth = 2
        strokePath.stroke()
    }
}

// MARK: - Pairing container (captures keyboard)

private final class PairingContainerView: NSView {

    var onDigit: ((Int) -> Void)?
    var onBackspace: (() -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, onDigit: @escaping (Int) -> Void, onBackspace: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.onDigit = onDigit
        self.onBackspace = onBackspace
        self.onCancel = onCancel
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                self?.window?.makeFirstResponder(self)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            enclosingMenuItem?.menu?.cancelTracking()
            onCancel?()
            return
        }
        guard let chars = event.characters else { return }
        for ch in chars {
            if let digit = ch.wholeNumberValue {
                onDigit?(digit)
            } else if ch == "\u{7F}" || ch == "\u{08}" {
                onBackspace?()
            }
        }
    }
}

// MARK: - Pairing close button

private final class CloseButton: NSButton {
    var onPress: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel pairing")
        imagePosition = .imageOnly
        isBordered = false
        contentTintColor = .secondaryLabelColor
        toolTip = "Cancel pairing"
        setAccessibilityLabel("Cancel pairing")
        target = self
        action = #selector(invoke)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func invoke() {
        enclosingMenuItem?.menu?.cancelTracking()
        onPress?()
    }
}
