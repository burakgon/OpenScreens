import Foundation
import OpenScreensCore

/// Editable proxy state for the computer editor, storing the port as raw text.
struct ProxyDraft: Equatable {
    var settings: ProxySettings
    /// An empty string uses the selected proxy kind's default port.
    var portText: String

    init(_ settings: ProxySettings) {
        self.settings = settings
        portText = settings.port.map(String.init) ?? ""
    }

    private var trimmedPortText: String {
        portText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedPort: Int? {
        guard let port = Int(trimmedPortText), (1...65535).contains(port) else { return nil }
        return port
    }

    /// Whether the port text is empty (default port) or a valid port number (1-65535).
    var isPortValid: Bool { trimmedPortText.isEmpty || parsedPort != nil }

    /// Whether the proxy configuration fields should be shown for the selected kind.
    var hasFields: Bool { settings.isEnabled && settings.kind != .unsupported }

    /// The validated proxy settings to save, or `nil` if the current input is invalid.
    var result: ProxySettings? {
        // Preserve unsupported kinds from newer versions unchanged so the rest
        // of the computer can still be edited.
        guard settings.kind != .unsupported else { return settings }
        var result = settings
        result.host = settings.trimmedHost
        result.username = settings.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPortValid {
            result.port = parsedPort
        } else if settings.isEnabled {
            return nil
        }
        return !result.isEnabled || result.isValid ? result : nil
    }
}
