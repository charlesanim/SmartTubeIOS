#if canImport(UIKit)
import UIKit

// MARK: - BackgroundTime

/// Asks iOS not to suspend the app for a while, usually about 30 seconds, after it leaves the screen.
@MainActor
final class BackgroundTime {
    private let name: String
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) { self.name = name }

    func begin() {
        guard id == .invalid else { return }
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // iOS stops an app that keeps its task past this call, which comes on the main thread.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
