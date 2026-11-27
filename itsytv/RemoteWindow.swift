/// Tracks which Apple TV an open remote window shows.
///
/// The window stays open while a user switches devices, so the identity must
/// follow every connection. It also determines whether a device pick or hotkey
/// should bring the window forward or connect to a different device.
struct RemoteWindow {
    private(set) var deviceID: String?

    var isOpen: Bool { deviceID != nil }

    enum Pick: Equatable {
        case bringForward
        case connect
    }

    enum Hotkey: Equatable {
        case close
        case open
    }

    mutating func opened(for deviceID: String) {
        self.deviceID = deviceID
    }

    mutating func connecting(to deviceID: String) {
        if isOpen { self.deviceID = deviceID }
    }

    mutating func closed() {
        deviceID = nil
    }

    func pick(_ deviceID: String, connectionOpen: Bool) -> Pick {
        self.deviceID == deviceID && connectionOpen ? .bringForward : .connect
    }

    func hotkey(_ deviceID: String, remoteOnCurrentDesktop: Bool) -> Hotkey {
        self.deviceID == deviceID && remoteOnCurrentDesktop ? .close : .open
    }
}
