import AppKit

/// System Settings panes the app can open when macOS blocks local network access.
enum SystemSettingsPane {
    case privacySecurity

    func open() {
        let identifier = switch self {
        case .privacySecurity: "com.apple.settings.PrivacySecurity.extension"
        }
        guard let url = URL(string: "x-apple.systempreferences:\(identifier)") else { return }
        NSWorkspace.shared.open(url)
    }
}
