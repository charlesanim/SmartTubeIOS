import Foundation

// MARK: - PendingChange

/// A like or subscribe choice being sent to YouTube. A tap made while a request is under way
/// only changes `wanted`; it is sent once that request ends. So requests can't overtake each
/// other, and a late failure can't undo a newer tap.
@MainActor
final class PendingChange<Value: Equatable & Sendable> {
    private var wanted: Value
    private var taps = 0
    /// What the server has, as far as known.
    private(set) var confirmed: Value
    /// `confirmed` is only assumed, because the metadata hasn't arrived.
    private var isAssumed: Bool
    /// At least one request succeeded.
    private(set) var wasSent = false

    init(from confirmed: Value, isAssumed: Bool, to wanted: Value) {
        self.confirmed = confirmed
        self.isAssumed = isAssumed
        self.wanted = wanted
    }

    /// Call for a tap made while `send` runs.
    func choose(_ value: Value) {
        wanted = value
        taps += 1
    }

    /// Call with the value from metadata that arrives while `send` runs.
    func metadataArrived(_ value: Value) {
        guard isAssumed else { return }
        confirmed = value
        isAssumed = false
    }

    /// Sends the latest choice until the server has it. Returns the error if the last request
    /// failed and no tap followed it; the caller then shows `confirmed` again.
    /// Stops when `isSameAccount` turns false, as requests go out for the active account.
    func send(
        isSameAccount: @MainActor () -> Bool, _ request: @MainActor (Value) async throws -> Void
    ) async -> Error? {
        // Nil after a failure: the newer choice is then sent whatever `confirmed` says.
        var settled: Value? = confirmed
        while wanted != settled, isSameAccount() {
            let value = wanted
            let tap = taps
            do {
                try await request(value)
                confirmed = value
                isAssumed = false
                wasSent = true
                settled = value
            } catch {
                if taps == tap { return error }
                settled = nil
            }
        }
        return nil
    }
}
