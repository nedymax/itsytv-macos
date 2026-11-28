import SwiftUI
import ServiceManagement
import ItsytvCore

enum RemoteTab: String, CaseIterable {
    case remote = "Remote"
    case apps = "Apps"
}

struct RemoteControlView: View {
    @Environment(AppleTVManager.self) private var manager
    let onUnpair: () -> Void
    @State private var selectedTab: RemoteTab = .remote
    @State private var showingShortcutRecorder = false
    @State private var currentShortcut: ShortcutKeys?
    @State private var showingKeyboard = false
    @State private var keyboardText = ""
    @State private var appSearchText = ""
    @State private var appSearchFocusRequested = false
    @State private var showUnpairHint = false
    @State private var unpairHintTask: Task<Void, Never>?
    @AppStorage("showAppsSearch") private var showAppsSearch = false
    @AppStorage("showNowPlaying") private var showNowPlaying = true

    private var isConnected: Bool {
        manager.connectionStatus == .connected
    }

    private var isConnecting: Bool {
        if case .connecting = manager.connectionStatus { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 8) {
            // Header — always interactive. Options live in the context menu;
            // the panel closes on an outside click or ⌘W.
            HStack(spacing: 8) {
                Text(manager.connectedDeviceName ?? "Apple TV")
                    .font(.headline)
                    .lineLimit(1)
                    .help(manager.connectedDeviceName ?? "Apple TV")
                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Connecting")
                }
                Spacer(minLength: 0)
                Button(action: toggleKeyboard) {
                    Image(systemName: "keyboard")
                }
                .buttonStyle(HeaderButtonStyle())
                .disabled(!isConnected)
                .help(showingKeyboard ? "Hide text entry (⌘K)" : "Type on Apple TV (⌘K)")
                .accessibilityLabel(showingKeyboard ? "Hide Apple TV text entry" : "Type on Apple TV")

                // Power button (Control Center)
                PowerButton {
                    manager.pressButton(.pageDown)
                } onLongPress: {
                    manager.pressButton(.pageDown, action: .hold)
                }
                .disabled(!isConnected)
            }
            .padding(.horizontal, RemoteLayout.gutter)
            .padding(.top, RemoteLayout.gutter)
            .popover(isPresented: $showingShortcutRecorder, arrowEdge: .bottom) {
                if let deviceID = manager.connectedDeviceID {
                    ShortcutRecorderView(deviceID: deviceID) { keys in
                        currentShortcut = keys
                        showingShortcutRecorder = false
                    }
                }
            }

            // "Taking too long?" hint. By far the usual cause is an Apple TV
            // that is off or asleep, so say that first; unpairing stays
            // available for a pairing the TV has forgotten.
            if showUnpairHint && manager.connectionStatus == .connecting {
                VStack(spacing: 4) {
                    Text("Taking too long?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Unpair This Apple TV…", role: .destructive, action: onUnpair)
                        .controlSize(.small)
                }
                .transition(.opacity)
                .padding(.bottom, 4)
            }

            // Controls — dimmed while connecting
            VStack(spacing: 6) {
                // Tab picker
                NativeSegmentPicker(
                    selection: $selectedTab,
                    options: RemoteTab.allCases.map { ($0, $0.rawValue) },
                    toolTips: ["Show remote controls", "Show apps installed on this Apple TV"]
                )
                .frame(height: 32)
                .padding(.horizontal, RemoteLayout.gutter)

                // Keyboard text input (pushes content down when visible)
                if showingKeyboard && selectedTab == .remote {
                    ComposeAwareTextField(
                        text: $keyboardText,
                        placeholder: "Type on Apple TV",
                        accessibilityLabel: "Apple TV text entry",
                        requestsInitialFocus: true,
                        onCommittedTextChange: { committed in
                            manager.updateRemoteText(committed)
                        },
                        onSubmit: {
                            keyboardText = ""
                            showingKeyboard = false
                            manager.resetTextInputState()
                        }
                    )
                    .padding(.horizontal, RemoteLayout.gutter)
                }

                // Content — remote is always rendered to maintain size
                ZStack(alignment: .top) {
                    ZStack {
                        // Remote always rendered (hidden when on apps to keep size)
                        VStack(spacing: 0) {
                            RemoteTabContent(swipeEnabled: selectedTab == .remote && isConnected)
                            if showNowPlaying {
                                NowPlayingBar()
                            }
                        }
                        .opacity(selectedTab == .remote ? 1 : 0)
                        .allowsHitTesting(selectedTab == .remote)

                        // Apps overlaid on top when selected
                        if selectedTab == .apps {
                            AppGridView(searchText: $appSearchText, searchFocusRequested: $appSearchFocusRequested)
                                .transition(.identity)
                        }
                    }
                    .animation(nil, value: selectedTab)
                }
            }
            .opacity(isConnected ? 1 : 0.4)
            .allowsHitTesting(isConnected)
        }
        .contextMenu {
            PanelOptionsMenu(
                deviceID: manager.connectedDeviceID,
                currentShortcut: $currentShortcut,
                onAssignShortcut: { showingShortcutRecorder = true },
                onUnpair: onUnpair
            )
        }
        .onAppear {
            if let deviceID = manager.connectedDeviceID {
                currentShortcut = HotkeyStorage.load(deviceID: deviceID)
            }
        }
        .onChange(of: manager.connectedDeviceID) { _, newID in
            currentShortcut = newID.flatMap { HotkeyStorage.load(deviceID: $0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showShortcutRecorder)) { _ in
            if let deviceID = manager.connectedDeviceID {
                currentShortcut = HotkeyStorage.load(deviceID: deviceID)
                showingShortcutRecorder = true
            }
        }
        .onChange(of: manager.keyboardToggleCounter) { _, _ in
            toggleKeyboard()
        }
        .onChange(of: showAppsSearch) { _, show in
            if show {
                selectedTab = .apps
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .focusAppSearch)) { _ in
            guard isConnected else { return }
            showAppsSearch = true
            selectedTab = .apps
            appSearchFocusRequested = true
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != .apps { appSearchFocusRequested = false }
        }
        .onChange(of: manager.connectionStatus) { _, status in
            if status == .connected {
                withAnimation { showUnpairHint = false }
            } else if case .connecting = status {
                scheduleUnpairHint()
            }
        }
        .onAppear {
            // The panel is created while the status is already `.connecting`, so
            // `onChange` never sees that initial value — arm the hint here too so
            // a stuck connection reliably surfaces the unpair option.
            if !isConnected { scheduleUnpairHint() }
        }
    }

    /// Text entry belongs to the Remote tab, so opening it from Apps switches tabs.
    private func toggleKeyboard() {
        if !showingKeyboard && selectedTab != .remote {
            selectedTab = .remote
        }
        showingKeyboard.toggle()
        if !showingKeyboard {
            keyboardText = ""
            manager.resetTextInputState()
        }
    }

    /// Reset and (re)arm the 5-second "Taking too long?" unpair hint.
    /// Re-arming cancels the previous countdown, so the hint always means
    /// five seconds of the *current* attempt.
    private func scheduleUnpairHint() {
        unpairHintTask?.cancel()
        showUnpairHint = false
        unpairHintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !isConnected else { return }
            withAnimation { showUnpairHint = true }
        }
    }
}

struct NowPlayingBar: View {
    @Environment(AppleTVManager.self) private var manager

    var body: some View {
        let mrp = manager.mrpManager
        let np = mrp.nowPlaying
        let isConnected = manager.connectionStatus == .connected
        let hasContent = isConnected && np != nil
        let refreshKey = NowPlayingRefreshKey(
            isConnected: isConnected,
            title: np?.title,
            artist: np?.artist,
            album: np?.album,
            hasArtwork: np?.artworkData != nil
        )

        Group {
            if hasContent {
                VStack(spacing: 6) {
            // Artwork — full width, square
            if let data = np?.artworkData, let image = NSImage(data: data) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                    .clipped()
                    .cornerRadius(6)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.quaternary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
            }

            // Title + artist
            VStack(spacing: 2) {
                Text(np?.title ?? " ")
                    .font(.subheadline.bold())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(np.flatMap { [$0.artist, $0.album].compactMap { $0 }.joined(separator: " — ") } ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(hasContent ? 1 : 0)

            // Controls — use HID button presses (not MRP commands) for play/pause
            // because apps like YouTube ignore MRP SendCommandMessage.
            // Each glyph sits in a 28 pt hit region (the macOS default control size).
            HStack(spacing: 24) {
                Button {
                    mrp.sendCommand(.previousTrack)
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 18))
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasContent || !mrp.supportedCommands.contains(.previousTrack))
                .help("Go to previous track")
                .accessibilityLabel("Previous track")

                Button {
                    manager.pressButton(.playPause)
                } label: {
                    Image(systemName: np?.isPlaying == true ? "pause.fill" : "play.fill")
                        .font(.system(size: 22))
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasContent)
                .help(np?.isPlaying == true ? "Pause" : "Play")
                .accessibilityLabel(np?.isPlaying == true ? "Pause" : "Play")

                Button {
                    mrp.sendCommand(.nextTrack)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 18))
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasContent || !mrp.supportedCommands.contains(.nextTrack))
                .help("Go to next track")
                .accessibilityLabel("Next track")
            }
            .foregroundStyle(.secondary)

            // Progress bar
            NowPlayingProgress(
                nowPlaying: np,
                duration: np?.duration ?? 0,
                onSeek: { position in mrp.seekToPosition(position) }
            )
            .opacity(hasContent && (np?.duration ?? 0) > 0 ? 1 : 0.3)
                }
                .padding(.horizontal, RemoteLayout.gutter)
                .padding(.bottom, 16)
            }
        }
        .task(id: refreshKey) {
            await refreshNowPlaying(using: mrp, key: refreshKey)
        }
    }

    private func refreshNowPlaying(using mrp: MRPManager, key: NowPlayingRefreshKey) async {
        guard NowPlayingRefreshPolicy.shouldRefresh(key) else { return }
        for delay in NowPlayingRefreshPolicy.retryDelays {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, manager.connectionStatus == .connected else { return }
            let current = mrp.nowPlaying
            let currentKey = NowPlayingRefreshKey(
                isConnected: true,
                title: current?.title,
                artist: current?.artist,
                album: current?.album,
                hasArtwork: current?.artworkData != nil
            )
            guard NowPlayingRefreshPolicy.shouldRefresh(currentKey) else { return }
            mrp.refreshNowPlaying()
        }
    }
}

struct NowPlayingRefreshKey: Equatable {
    let isConnected: Bool
    let title: String?
    let artist: String?
    let album: String?
    let hasArtwork: Bool
}

enum NowPlayingRefreshPolicy {
    // The Companion connection often reports `.connected` before the separate
    // AirPlay MRP session is ready to answer playback-queue requests. Keep the
    // retries bounded, but cover that longer initialization window.
    static let retryDelays: [TimeInterval] = [0, 2, 5, 10, 20, 30]

    static func shouldRefresh(_ key: NowPlayingRefreshKey) -> Bool {
        guard key.isConnected else { return false }
        let hasMetadata = [key.title, key.artist, key.album]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .contains { !$0.isEmpty }
        return !hasMetadata || !key.hasArtwork
    }
}

struct NowPlayingProgress: View {
    let nowPlaying: NowPlayingState?
    let duration: TimeInterval
    var onSeek: ((Double) -> Void)?

    @AppStorage("showRemainingTime") private var showRemainingTime = false
    @State private var currentTime: TimeInterval = 0
    @State private var isSeeking = false
    @State private var seekTime: TimeInterval = 0
    /// After seeking, hold the seeked position until the server catches up.
    @State private var pendingSeekTarget: TimeInterval?
    @State private var pendingSeekDeadline: Date?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var displayTime: TimeInterval {
        if isSeeking { return seekTime }
        if let target = pendingSeekTarget { return target }
        return currentTime
    }

    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, displayTime / duration)
    }

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.quaternary)
                        .frame(height: 3)

                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(.secondary)
                        .frame(width: max(0, geo.size.width * progress), height: 3)
                }
                .frame(height: 12)
                .contentShape(Rectangle())
                .background(WindowDragBlocker())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            isSeeking = true
                            let fraction = max(0, min(1, value.location.x / geo.size.width))
                            seekTime = fraction * duration
                        }
                        .onEnded { value in
                            guard duration > 0 else { return }
                            let fraction = max(0, min(1, value.location.x / geo.size.width))
                            commitSeek(to: fraction * duration)
                        }
                )
            }
            .frame(height: 20)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatTime(displayTime)) of \(formatTime(duration))")
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                switch direction {
                case .increment: commitSeek(to: min(duration, displayTime + 10))
                case .decrement: commitSeek(to: max(0, displayTime - 10))
                @unknown default: break
                }
            }

            // 10 pt is the minimum legible text size on macOS.
            HStack {
                Text(formatTime(displayTime))
                    .accessibilityHidden(true)
                Spacer()
                Button {
                    showRemainingTime.toggle()
                } label: {
                    Text(showRemainingTime ? "-\(formatTime(duration - displayTime))" : formatTime(duration))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showRemainingTime ? "Show total duration" : "Show remaining time")
                .accessibilityLabel(showRemainingTime ? "Time remaining" : "Duration")
                .accessibilityValue(formatTime(showRemainingTime ? duration - displayTime : duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .onAppear { currentTime = nowPlaying?.currentPosition ?? 0 }
        .onReceive(timer) { _ in
            if !isSeeking {
                let serverTime = nowPlaying?.currentPosition ?? 0
                if let target = pendingSeekTarget {
                    // Clear hold once the server reports a position near the seek target
                    if abs(serverTime - target) < 3 {
                        pendingSeekTarget = nil
                        pendingSeekDeadline = nil
                        currentTime = serverTime
                    } else if let deadline = pendingSeekDeadline, Date() >= deadline {
                        pendingSeekTarget = nil
                        pendingSeekDeadline = nil
                        currentTime = serverTime
                    }
                } else {
                    currentTime = serverTime
                }
            }
        }
    }

    private func commitSeek(to position: TimeInterval) {
        onSeek?(position)
        currentTime = position
        pendingSeekTarget = position
        pendingSeekDeadline = Date().addingTimeInterval(5)
        isSeeking = false
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

/// Geometry of the remote panel. The clickpad, buttons and their spacing are
/// measured from the Siri Remote (2nd generation and later) and scaled so the
/// clickpad is 150 pt; at that scale its buttons are 60 pt.
enum RemoteLayout {
    /// Shared inset from the panel edge for the title, tabs, fields, tiles and Now Playing.
    static let gutter: CGFloat = 12
    static let clickpad: CGFloat = 150
    /// Select is 56% of the clickpad's diameter.
    static let selectRatio: CGFloat = 0.56
    /// Distance from the clickpad's rim to the centre of each direction dot.
    static let dotInset: CGFloat = 9
    static let button: CGFloat = 60
    static let buttonGap: CGFloat = 12
    /// The clickpad sits closer to Back/TV than the button rows sit to each other.
    static let clickpadToButtons: CGFloat = 6
    /// Keyboard and power in the header: 30 pt, the size of Messages' title-bar buttons.
    static let headerButton: CGFloat = 30
}

struct RemoteTabContent: View {
    @Environment(AppleTVManager.self) private var manager
    /// False while this content is only kept around for layout (Apps tab) or
    /// the remote is not connected.
    var swipeEnabled = true
    private let buttonSize = RemoteLayout.button
    private let buttonGap = RemoteLayout.buttonGap

    var body: some View {
        VStack(spacing: RemoteLayout.clickpadToButtons) {
            // D-pad
            DPadView(
                onPress: { button, action in manager.pressButton(button, action: action) },
                size: RemoteLayout.clickpad,
                swipeEnabled: swipeEnabled
            )
                // With the tab control's 4 pt frame inset and the 6 pt stack spacing,
                // this leaves 16 pt between the tabs and the clickpad.
                .padding(.top, 6)

            // Buttons matching Apple TV remote layout
            VStack(spacing: buttonGap) {
                // Row 1: Back + TV/Home
                HStack(spacing: buttonGap) {
                    RemoteCircleButton(symbolName: "chevron.backward", accessibilityLabel: "Back", button: .menu, help: "Go back (Esc); hold for Home Screen", size: buttonSize) { action in
                        if action == .hold {
                            manager.pressButton(.home)
                        } else {
                            manager.pressButton(.menu, action: action)
                        }
                    }
                    RemoteCircleButton(symbolName: "tv", accessibilityLabel: "TV Home", button: .home, help: "Go to TV app or Home Screen (⌫)", size: buttonSize) { action in
                        manager.pressButton(.home, action: action)
                    }
                }

                // Rows 2-3: Play/Pause + Mute left, Volume pill right
                HStack(alignment: .top, spacing: buttonGap) {
                    VStack(spacing: buttonGap) {
                        RemoteCircleButton(symbolName: "playpause", accessibilityLabel: "Play or pause", button: .playPause, help: "Play or pause (Space)", size: buttonSize) { action in
                            manager.pressButton(.playPause, action: action)
                        }
                        RemoteCircleButton(symbolName: "speaker.slash", accessibilityLabel: "Mute", button: .siri, help: "Mute or unmute (⇧⌘M)", size: buttonSize) { action in
                            guard action == .click else { return }
                            manager.toggleMute()
                        }
                        // TODO: Keyboard button – decide on placement
                        // RemoteCircleButton(symbolName: "keyboard", accessibilityLabel: "Keyboard", button: .siri, help: "Type on Apple TV (⌘K)", size: buttonSize) { action in
                        //     guard action == .click else { return }
                        //     showingKeyboard.toggle()
                        //     if !showingKeyboard {
                        //         keyboardText = ""
                        //         manager.resetTextInputState()
                        //     }
                        // }
                    }

                    VolumePill(
                        width: buttonSize,
                        height: buttonSize * 2 + buttonGap,
                        onUp: { manager.pressButton(.volumeUp) },
                        onDown: { manager.pressButton(.volumeDown) }
                    )
                }
            }

        }
        .padding(.bottom, 16)
    }
}


struct AppGridView: View {
    @Binding var searchText: String
    @Binding var searchFocusRequested: Bool
    @AppStorage("showAppsSearch") private var showAppsSearch = false
    @Environment(AppleTVManager.self) private var manager
    @Environment(AppIconLoader.self) private var iconLoader
    @State private var apps: [(bundleID: String, name: String)] = []
    @State private var draggingBundleID: String?

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    private var filteredApps: [(bundleID: String, name: String)] {
        guard !searchText.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        if manager.installedApps.isEmpty {
            if manager.osVersion?.hasPrefix("26.5") == true {
                VStack(spacing: 8) {
                    Text("Apps unavailable in tvOS 26.5")
                        .font(.title3)
                        .fontWeight(.semibold)
                        .multilineTextAlignment(.center)
                    Text("We are working on the fix for tvOS 26.5")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading apps…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                if showAppsSearch {
                    ComposeAwareTextField(
                        text: $searchText,
                        placeholder: "Search",
                        accessibilityLabel: "Search apps",
                        usesSearchField: true,
                        focusRequest: $searchFocusRequested,
                        onCommittedTextChange: { _ in },
                        onSubmit: { }
                    )
                    .padding(.horizontal, RemoteLayout.gutter)
                }

            ScrollView {
                // 12 pt between rows keeps each name grouped with its own tile.
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredApps, id: \.bundleID) { app in
                        appView(for: app)
                            .opacity(draggingBundleID == app.bundleID ? 0.5 : 1)
                            .onDrag {
                                draggingBundleID = app.bundleID
                                return NSItemProvider(object: app.bundleID as NSString)
                            }
                            .onDrop(
                                of: [.text],
                                delegate: AppReorderDropDelegate(
                                    targetBundleID: app.bundleID,
                                    apps: $apps,
                                    draggingBundleID: $draggingBundleID,
                                    onReorder: { manager.saveAppOrder($0.map(\.bundleID)) }
                                )
                            )
                            .background(WindowDragBlocker())
                    }
                }
                .padding(.horizontal, RemoteLayout.gutter)
                .padding(.bottom, 10)
            }
            .task(id: draggingBundleID) {
                // `onDrag` has no "ended" callback, and a drop outside the grid
                // never reaches a drop delegate. The drag is over once the
                // mouse button is up, so watch for that while one is running.
                guard draggingBundleID != nil else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    if Task.isCancelled { return }
                    if NSEvent.pressedMouseButtons & 1 == 0 {
                        finishDrag()
                        return
                    }
                }
            }
            .onAppear {
                apps = manager.orderedApps
                iconLoader.loadIcons(for: manager.installedApps)
            }
            .onChange(of: manager.installedApps.map(\.bundleID)) {
                apps = manager.orderedApps
                iconLoader.loadIcons(for: manager.installedApps)
            }
            .onChange(of: showAppsSearch) { _, show in
                if !show { searchText = "" }
            }
            } // VStack
        }
    }

    /// Clear the dragging highlight and keep the order the grid is showing.
    private func finishDrag() {
        guard draggingBundleID != nil else { return }
        draggingBundleID = nil
        manager.saveAppOrder(apps.map(\.bundleID))
    }

    @ViewBuilder
    private func appView(for app: (bundleID: String, name: String)) -> some View {
        if let symbolName = AppIconFetcher.builtInSymbols[app.bundleID] {
            AppleAppButton(name: app.name, symbolName: symbolName) {
                manager.launchApp(bundleID: app.bundleID)
            }
        } else {
            AppButton(name: app.name, icon: iconLoader.icons[app.bundleID]) {
                manager.launchApp(bundleID: app.bundleID)
            }
        }
    }
}

private struct AppReorderDropDelegate: DropDelegate {
    let targetBundleID: String
    @Binding var apps: [(bundleID: String, name: String)]
    @Binding var draggingBundleID: String?
    let onReorder: ([(bundleID: String, name: String)]) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging = draggingBundleID,
              dragging != targetBundleID,
              let fromIndex = apps.firstIndex(where: { $0.bundleID == dragging }),
              let toIndex = apps.firstIndex(where: { $0.bundleID == targetBundleID }) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            apps.move(fromOffsets: IndexSet(integer: fromIndex), toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        onReorder(apps)
        draggingBundleID = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {}
}

/// Press feedback for the artwork tiles in the Apps grid.
private struct AppTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct AppButton: View {
    let name: String
    let icon: NSImage?
    let action: () -> Void

    private let iconHeight: CGFloat = 43
    private let cornerRadius: CGFloat = 8

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                if let icon {
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: iconHeight)
                        .overlay {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(.quaternary)
                        .frame(maxWidth: .infinity)
                        .frame(height: iconHeight)
                        .overlay {
                            Image(systemName: "app.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                }
                Text(name)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(AppTileButtonStyle())
        .help("Open \(name)")
    }
}

struct AppleAppButton: View {
    let name: String
    let symbolName: String?
    let action: () -> Void

    private let iconHeight: CGFloat = 43
    private let cornerRadius: CGFloat = 8

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(.quaternary)
                    .frame(maxWidth: .infinity)
                    .frame(height: iconHeight)
                    .overlay {
                        Image(systemName: symbolName ?? "app.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                Text(name)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(AppTileButtonStyle())
        .help("Open \(name)")
    }
}

// MARK: - Native gesture handler (no 300ms SwiftUI tap disambiguation delay)

enum RemoteButtonTracking {
    static func shouldFireClick(holdFired: Bool, releasedInside: Bool) -> Bool {
        !holdFired && releasedInside
    }
}

private struct RemoteButtonGesture: NSViewRepresentable {
    let onInput: (InputAction) -> Void
    var onPressingChanged: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> RemoteButtonGestureNSView {
        let view = RemoteButtonGestureNSView()
        view.onInput = onInput
        view.onPressingChanged = onPressingChanged
        return view
    }

    func updateNSView(_ nsView: RemoteButtonGestureNSView, context: Context) {
        nsView.onInput = onInput
        nsView.onPressingChanged = onPressingChanged
    }
}

private class RemoteButtonGestureNSView: NSView {
    var onInput: ((InputAction) -> Void)?
    var onPressingChanged: ((Bool) -> Void)?
    private var holdTimer: Timer?
    private var holdFired = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        holdFired = false
        onPressingChanged?(true)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.holdFired = true
            self.onInput?(.hold)
        }
    }

    override func mouseUp(with event: NSEvent) {
        holdTimer?.invalidate()
        holdTimer = nil
        onPressingChanged?(false)
        let releasedInside = bounds.contains(convert(event.locationInWindow, from: nil))
        guard RemoteButtonTracking.shouldFireClick(holdFired: holdFired, releasedInside: releasedInside) else { return }
        onInput?(.click)
    }

    override func mouseDragged(with event: NSEvent) {
        if !bounds.contains(convert(event.locationInWindow, from: nil)) {
            holdTimer?.invalidate()
            holdTimer = nil
            onPressingChanged?(false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            holdTimer?.invalidate()
            holdTimer = nil
            onPressingChanged?(false)
        }
    }
}

/// Which clickpad control a point falls on: Select inside the centre circle,
/// otherwise the 90° wedge it lies in. `point` is top-left based; points outside
/// the clickpad return nil.
enum DPadHitRegion {
    static func button(at point: CGPoint, in size: CGSize, selectRatio: CGFloat) -> CompanionButton? {
        let dx = point.x - size.width / 2
        let dy = point.y - size.height / 2
        let distance = hypot(dx, dy)
        let radius = min(size.width, size.height) / 2
        guard distance <= radius else { return nil }
        if distance <= radius * selectRatio { return .select }
        if abs(dx) > abs(dy) { return dx > 0 ? .right : .left }
        return dy > 0 ? .down : .up
    }

    static func help(for button: CompanionButton) -> String? {
        switch button {
        case .select: "Select (Return)"
        case .up: "Move up (↑)"
        case .down: "Move down (↓)"
        case .left: "Move left (←)"
        case .right: "Move right (→)"
        default: nil
        }
    }
}

private struct DPadGesture: NSViewRepresentable {
    let selectRatio: CGFloat
    let onInput: (CompanionButton, InputAction) -> Void
    let onPressingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> DPadGestureNSView {
        let view = DPadGestureNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DPadGestureNSView, context: Context) {
        nsView.selectRatio = selectRatio
        nsView.onInput = onInput
        nsView.onPressingChanged = onPressingChanged
    }
}

/// Click and hold anywhere on the clickpad, like the hardware: the press goes to
/// the region under the pointer, and releasing outside that region cancels it.
private final class DPadGestureNSView: NSView, NSViewToolTipOwner {
    var selectRatio: CGFloat = RemoteLayout.selectRatio
    var onInput: ((CompanionButton, InputAction) -> Void)?
    var onPressingChanged: ((Bool) -> Void)?
    private var target: CompanionButton?
    private var holdTimer: Timer?
    private var holdFired = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func region(at point: NSPoint) -> CompanionButton? {
        DPadHitRegion.button(at: point, in: bounds.size, selectRatio: selectRatio)
    }

    private func region(for event: NSEvent) -> CompanionButton? {
        region(at: convert(event.locationInWindow, from: nil))
    }

    // The square's corners outside the circle stay transparent to clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, region(at: convert(point, from: superview)) != nil else { return nil }
        return super.hitTest(point)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        removeAllToolTips()
        addToolTip(bounds, owner: self, userData: nil)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        region(at: point).flatMap(DPadHitRegion.help(for:)) ?? ""
    }

    override func mouseDown(with event: NSEvent) {
        guard let button = region(for: event) else { return }
        target = button
        holdFired = false
        onPressingChanged?(true)
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self, let target = self.target else { return }
            self.holdFired = true
            self.onInput?(target, .hold)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard target != nil, region(for: event) != target else { return }
        cancelPress()
    }

    override func mouseUp(with event: NSEvent) {
        defer { cancelPress() }
        guard let target else { return }
        let releasedInside = region(for: event) == target
        guard RemoteButtonTracking.shouldFireClick(holdFired: holdFired, releasedInside: releasedInside) else { return }
        onInput?(target, .click)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelPress() }
    }

    private func cancelPress() {
        holdTimer?.invalidate()
        holdTimer = nil
        if target != nil { onPressingChanged?(false) }
        target = nil
    }
}

/// Transparent layer over the D-pad that turns a precise trackpad / Magic Mouse
/// swipe into the core's real-time touch stream — the macOS analogue of the
/// iOS pan-over-dpad gesture. It listens via a local `.scrollWheel` monitor
/// rather than the responder chain, so it never intercepts the button clicks
/// layered beneath it; a swipe is only claimed while the cursor is over the pad.
private struct DPadSwipeCapture: NSViewRepresentable {
    let isEnabled: Bool
    let onBegan: () -> Void
    let onChanged: (CGPoint) -> Void
    let onEnded: (CGPoint, CGPoint) -> Void

    func makeNSView(context: Context) -> DPadSwipeCaptureView {
        let view = DPadSwipeCaptureView()
        view.isEnabled = isEnabled
        view.onBegan = onBegan
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }

    func updateNSView(_ nsView: DPadSwipeCaptureView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onBegan = onBegan
        nsView.onChanged = onChanged
        nsView.onEnded = onEnded
    }

    static func dismantleNSView(_ nsView: DPadSwipeCaptureView, coordinator: ()) {
        nsView.teardown()
    }
}

private final class DPadSwipeCaptureView: NSView {
    /// The monitor below sees every scroll in the app, and the pad stays in
    /// the view tree (invisible) while the Apps tab is showing. Without this
    /// gate, scrolling the app grid over where the pad sits would be swallowed
    /// and sent to the Apple TV as swipes.
    var isEnabled = true {
        didSet { if !isEnabled { end() } }
    }
    var onBegan: (() -> Void)?
    var onChanged: ((CGPoint) -> Void)?
    var onEnded: ((CGPoint, CGPoint) -> Void)?

    // Apple TV touch surface is direct-manipulation: a swipe up should move the
    // highlight up. macOS reports a swipe-up as a positive `scrollingDeltaY`,
    // but the core treats positive translation.y as downward, so vertical is
    // inverted. Flip either constant if a swipe navigates the wrong way.
    private let invertVertical = false
    private let invertHorizontal = false

    // Scales raw scroll deltas before they drive the touch stream. Lower = less
    // sensitive; tune to taste. Applied to both translation and release velocity
    // so the inertia after a flick stays proportional.
    private let sensitivity: CGFloat = 0.25

    private var monitor: Any?
    private var active = false
    private var translation: CGPoint = .zero
    private var velocity: CGPoint = .zero
    private var lastMoveTime: TimeInterval = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { installMonitor() } else { teardown() }
    }

    deinit { teardown() }

    func teardown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func cursorIsOverDPad(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        return convert(bounds, to: nil).contains(event.locationInWindow)
    }

    /// Returns `nil` to swallow the event (so it never scrolls anything beneath
    /// the pad), or the event to let it propagate normally.
    private func handle(_ event: NSEvent) -> NSEvent? {
        // Only precise gestures (trackpad / Magic Mouse) act as swipes; a
        // classic notched wheel keeps its normal behaviour.
        guard event.hasPreciseScrollingDeltas else { return event }
        guard isEnabled, !isHiddenOrHasHiddenAncestor else { return event }
        guard active || cursorIsOverDPad(event) else { return event }

        // `scrollingDelta*` is pre-inverted to match the system "Natural scrolling"
        // setting; `isDirectionInvertedFromDevice` is true exactly when that has
        // been applied. Normalize so the swipe always tracks the finger
        // (content-following, like the Apple TV touch surface) regardless of it.
        let naturalize: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let dx = event.scrollingDeltaX * naturalize * (invertHorizontal ? -1 : 1) * sensitivity
        let dy = event.scrollingDeltaY * naturalize * (invertVertical ? -1 : 1) * sensitivity

        switch event.phase {
        case .began:
            begin()
            apply(dx: dx, dy: dy, timestamp: event.timestamp)
        case .changed:
            if !active { begin() }
            apply(dx: dx, dy: dy, timestamp: event.timestamp)
        case .ended, .cancelled:
            end()
        default:
            // Momentum (phase == []) arrives after the fingers lift; the core
            // runs its own inertia from the release velocity, so drop it.
            return cursorIsOverDPad(event) ? nil : event
        }
        return nil
    }

    private func begin() {
        active = true
        translation = .zero
        velocity = .zero
        lastMoveTime = 0
        onBegan?()
    }

    private func apply(dx: CGFloat, dy: CGFloat, timestamp: TimeInterval) {
        guard active else { return }
        translation.x += dx
        translation.y += dy
        if lastMoveTime > 0 {
            let dt = max(timestamp - lastMoveTime, 1.0 / 1000)
            velocity = CGPoint(x: dx / dt, y: dy / dt)
        }
        lastMoveTime = timestamp
        onChanged?(translation)
    }

    private func end() {
        guard active else { return }
        active = false
        onEnded?(translation, velocity)
    }
}

struct DPadView: View {
    @Environment(AppleTVManager.self) private var manager
    @Environment(RemoteKeyboardHighlightState.self) private var keyboardHighlight
    let onPress: (CompanionButton, InputAction) -> Void
    let size: CGFloat
    var swipeEnabled = true
    @State private var blinkOpacity: Double = 0
    @State private var isPressed = false

    private static let dpadButtons: Set<CompanionButton> = [.up, .down, .left, .right, .select]

    private func press(_ button: CompanionButton, _ action: InputAction) {
        blink()
        onPress(button, action)
    }

    private func blink() {
        blinkOpacity = 0.12
        withAnimation(.easeOut(duration: 0.15)) { blinkOpacity = 0 }
    }

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: size, height: size)
                .remoteControlSurface(color: DS.Colors.remoteButton, in: Circle())

            // Center select button — larger, subtly distinct from outer ring
            Color.clear
                .frame(width: size * RemoteLayout.selectRatio, height: size * RemoteLayout.selectRatio)
                .remoteControlSurface(
                    color: DS.Colors.remoteButtonCenter,
                    in: Circle()
                )
                .accessibilityElement()
                .accessibilityLabel("Select")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { press(.select, .click) }
                .accessibilityAction(named: "Press and hold") { press(.select, .hold) }

            // Direction dots — drawn only; the whole ring is clickable below.
            let dotOffset = size / 2 - RemoteLayout.dotInset
            DPadDot(accessibilityLabel: "Up") { press(.up, $0) }
                .offset(y: -dotOffset)
            DPadDot(accessibilityLabel: "Down") { press(.down, $0) }
                .offset(y: dotOffset)
            DPadDot(accessibilityLabel: "Left") { press(.left, $0) }
                .offset(x: -dotOffset)
            DPadDot(accessibilityLabel: "Right") { press(.right, $0) }
                .offset(x: dotOffset)

            // Select in the centre, the ring split into four wedges.
            DPadGesture(
                selectRatio: RemoteLayout.selectRatio,
                onInput: { button, action in press(button, action) },
                onPressingChanged: { isPressed = $0 }
            )
            .frame(width: size, height: size)

            Circle()
                .fill(.white.opacity(
                    isPressed || keyboardHighlight.heldButtons.contains(where: Self.dpadButtons.contains)
                        ? 0.12
                        : blinkOpacity
                ))
                .frame(width: size, height: size)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.12), value: isPressed)
                .animation(.easeOut(duration: 0.12), value: keyboardHighlight.heldButtons)
        }
        // Swipe over the pad (trackpad / Magic Mouse) streams as a touch,
        // matching iOS. Hit testing stays off so button clicks pass through.
        .overlay(
            DPadSwipeCapture(
                isEnabled: swipeEnabled,
                onBegan: { manager.touchBegan(referenceSize: CGSize(width: size * 1.5, height: size * 1.5)) },
                onChanged: { manager.touchMoved(translation: $0) },
                onEnded: { manager.touchEnded(translation: $0, velocity: $1) }
            )
            .allowsHitTesting(false)
        )
        .onChange(of: manager.keyboardBlinkCounter) { _, _ in
            if Self.dpadButtons.contains(manager.keyboardBlinkButton) { blink() }
        }
    }
}

struct DPadDot: View {
    let accessibilityLabel: String
    let action: (InputAction) -> Void

    var body: some View {
        Circle()
            .fill(Color(nsColor: DS.Colors.remoteButtonForeground))
            .frame(width: 5, height: 5)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action(.click) }
            .accessibilityAction(named: "Press and hold") { action(.hold) }
    }
}

struct RemoteCircleButton: View {
    @Environment(AppleTVManager.self) private var manager
    @Environment(RemoteKeyboardHighlightState.self) private var keyboardHighlight
    let symbolName: String
    let accessibilityLabel: String
    let button: CompanionButton
    let help: String
    let size: CGFloat
    let action: (InputAction) -> Void
    @State private var blinkOpacity: Double = 0
    @State private var isPressed = false

    private func press(_ input: InputAction) {
        blink()
        action(input)
    }

    private func blink() {
        blinkOpacity = 0.12
        withAnimation(.easeOut(duration: 0.15)) { blinkOpacity = 0 }
    }

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.28, weight: .medium))
            .foregroundStyle(Color(nsColor: DS.Colors.remoteButtonForeground))
            .frame(width: size * 0.33, height: size * 0.33)
            .frame(width: size, height: size)
            .remoteControlSurface(color: DS.Colors.remoteButton, in: Circle())
            .overlay(Circle().fill(.white.opacity(
                isPressed || keyboardHighlight.heldButtons.contains(button) ? 0.12 : blinkOpacity
            )).allowsHitTesting(false))
            .overlay(
                RemoteButtonGesture(
                    onInput: { input in press(input) },
                    onPressingChanged: { isPressed = $0 }
                )
            )
            .animation(.easeOut(duration: 0.12), value: isPressed)
            .animation(.easeOut(duration: 0.12), value: keyboardHighlight.heldButtons)
            .help(help)
            .accessibilityElement()
            .accessibilityLabel(Text(accessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { press(.click) }
            .accessibilityAction(named: "Press and hold") { press(.hold) }
            .onChange(of: manager.keyboardBlinkCounter) { _, _ in
                if manager.keyboardBlinkButton == button { blink() }
            }
    }
}

struct VolumePill: View {
    @Environment(AppleTVManager.self) private var manager
    @Environment(RemoteKeyboardHighlightState.self) private var keyboardHighlight
    let width: CGFloat
    let height: CGFloat
    let onUp: () -> Void
    let onDown: () -> Void
    @State private var blinkOpacity: Double = 0

    private func blink() {
        blinkOpacity = 0.12
        withAnimation(.easeOut(duration: 0.15)) { blinkOpacity = 0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: { blink(); onUp() }) {
                Image(systemName: "plus")
                    .font(.system(size: width * 0.3, weight: .medium))
                    .foregroundStyle(Color(nsColor: DS.Colors.remoteButtonForeground))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RemoteVolumeButtonStyle())
            .help("Turn volume up (+)")
            .accessibilityLabel("Volume up")

            Button(action: { blink(); onDown() }) {
                Image(systemName: "minus")
                    .font(.system(size: width * 0.3, weight: .medium))
                    .foregroundStyle(Color(nsColor: DS.Colors.remoteButtonForeground))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(RemoteVolumeButtonStyle())
            .help("Turn volume down (−)")
            .accessibilityLabel("Volume down")
        }
        .frame(width: width, height: height)
        .remoteControlSurface(color: DS.Colors.remoteButton, in: Capsule())
        .overlay(Capsule().fill(.white.opacity(
            keyboardHighlight.heldButtons.contains(.volumeUp)
                || keyboardHighlight.heldButtons.contains(.volumeDown)
                ? 0.12
                : blinkOpacity
        )).allowsHitTesting(false))
        .animation(.easeOut(duration: 0.12), value: keyboardHighlight.heldButtons)
        .clipShape(Capsule())
        .onChange(of: manager.keyboardBlinkCounter) { _, _ in
            if manager.keyboardBlinkButton == .volumeUp || manager.keyboardBlinkButton == .volumeDown {
                blink()
            }
        }
    }
}

private struct RemoteVolumeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.white.opacity(configuration.isPressed ? 0.12 : 0))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The keyboard and power circles in the header.
private struct HeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(width: RemoteLayout.headerButton, height: RemoteLayout.headerButton)
            .contentShape(Circle())
            .panelCircleSurface()
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct PowerButton: View {
    let onTap: () -> Void
    let onLongPress: () -> Void
    @State private var didLongPress = false

    init(onTap: @escaping () -> Void, onLongPress: @escaping () -> Void) {
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    var body: some View {
        Button {
            if didLongPress {
                didLongPress = false
            } else {
                onTap()
            }
        } label: {
            Image(systemName: "power")
        }
            .buttonStyle(HeaderButtonStyle())
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                didLongPress = true
                onLongPress()
            })
            .help("Open Control Center; hold for power controls")
            .accessibilityLabel("Power")
            .accessibilityAction(named: "Open power controls") {
                onLongPress()
            }
    }
}

/// macOS is waiting for the user to allow Itsytv in Local Network privacy.
struct LocalNetworkDeniedView: View {
    @Environment(AppleTVManager.self) private var manager

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title)
                .foregroundStyle(.orange)
                .accessibilityLabel("Local network access required")
            Text("Local network access is off")
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Text("Turn on Itsytv in System Settings → Privacy & Security → Local Network.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Privacy & Security") {
                SystemSettingsPane.privacySecurity.open()
            }
            .buttonStyle(.borderedProminent)
            Button("Cancel") {
                manager.disconnect()
            }
            .font(.caption)
            .buttonStyle(.plain)
        }
        .padding(24)
    }
}

struct ErrorView: View {
    @Environment(AppleTVManager.self) private var manager
    let message: String
    let onUnpair: () -> Void
    /// Closes the panel after dismissing a connection error.
    var onDismiss: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title)
                .foregroundStyle(.orange)
                .accessibilityLabel("Connection error")
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Button("Dismiss") {
                manager.disconnect()
                onDismiss?()
            }
            .buttonStyle(.borderedProminent)

            // A pair-verify failure means the Apple TV no longer recognizes our
            // credentials (e.g. it was reset). Offer the unpair the message asks
            // for — Dismiss alone would leave the dead pairing in place.
            Button("Unpair This Apple TV…", role: .destructive, action: onUnpair)
                .controlSize(.small)
        }
        .padding(24)
    }
}

struct SettingsView: View {
    @Environment(AppleTVManager.self) private var manager
    @State private var pairedDeviceIDs: [String] = []
    @State private var launchAtLogin = false
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("Paired devices") {
                if pairedDeviceIDs.isEmpty {
                    Text("No paired devices")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pairedDeviceIDs, id: \.self) { id in
                        HStack {
                            Image(systemName: "appletv.fill")
                                .foregroundStyle(.tint)
                            Text(friendlyName(for: id))
                            Spacer()
                            Button("Remove") {
                                Pairing.forget(id)
                                pairedDeviceIDs.removeAll { $0 == id }
                            }
                            .foregroundStyle(.red)
                        }
                    }
                }
            }
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: setLaunchAtLogin
                ))
                if let loginItemError {
                    Label(loginItemError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 400, minHeight: 300)
        .onAppear {
            pairedDeviceIDs = KeychainStorage.allPairedDeviceIDs()
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func friendlyName(for deviceID: String) -> String {
        manager.discoveredDevices.first(where: { $0.id == deviceID })?.name ?? "Apple TV"
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loginItemError = nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loginItemError = error.localizedDescription
        }
    }
}

/// Prevents `isMovableByWindowBackground` from intercepting drags on this view.
/// Place as a `.background()` on any interactive area that needs to handle its own drag gestures.
struct WindowDragBlocker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NonDraggableView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class NonDraggableView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
}
