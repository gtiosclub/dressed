import Foundation

/// Fixtures are opt-in and confined to an explicitly mocked session.
/// A Debug build alone must never populate a real account.
nonisolated enum DemoDataPolicy {
    static func allows(_ flag: String, arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        #if DEBUG
        let mocked = arguments.contains("-mockSignedIn") || arguments.contains("-mockSession")
        return mocked && arguments.contains(flag)
            && !(flag == "-seedDemoCloset" && arguments.contains("-skipDemoCloset"))
        #else
        return false
        #endif
    }
}
