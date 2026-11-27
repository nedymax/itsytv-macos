import ItsytvCore

enum Pairing {
    /// Forget an Apple TV: its credentials and the hotkey that opens it.
    /// A hotkey left behind would start a fresh pairing — and put a PIN on
    /// the TV — the next time it was pressed.
    static func forget(_ deviceID: String) {
        guard !deviceID.isEmpty else { return }
        KeychainStorage.delete(for: deviceID)
        HotkeyStorage.save(deviceID: deviceID, keys: nil)
    }
}

extension AppleTVManager {
    func unpairConnectedDevice() {
        if let deviceID = connectedDeviceID {
            Pairing.forget(deviceID)
        }
        disconnect()
    }
}
