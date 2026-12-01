import Foundation

/// Console-only diagnostics. Set `isEnabled` to false to silence them; nothing here is shown on screen.
enum DebugLog {
    nonisolated static let isEnabled = true

    nonisolated static func log(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        NSLog("%@", message())
    }
}
