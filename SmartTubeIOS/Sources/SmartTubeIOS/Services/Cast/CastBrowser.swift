#if os(iOS)
import Foundation
import Network
import SmartTubeIOSCore
import os

private let browserLog = Logger(subsystem: appSubsystem, category: "CastBrowser")

// MARK: - CastDevice

/// A Google Cast device with a screen, found on this Wi-Fi.
struct CastDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let endpoint: NWEndpoint

    init?(_ result: NWBrowser.Result) {
        guard case .bonjour(let record) = result.metadata else { return nil }
        // "ca" is a set of flags. The lowest one tells TVs from speakers.
        if let flags = record["ca"].flatMap({ Int($0) }), flags & 1 == 0 { return nil }
        guard let name = record["fn"], !name.isEmpty else { return nil }
        id = record["id"] ?? name
        self.name = name
        endpoint = result.endpoint
    }
}

// MARK: - CastBrowser

/// Looks for Cast devices while the TV sheet is open. The first search makes iOS ask for
/// permission to use the local network.
@MainActor
@Observable
final class CastBrowser {
    private(set) var devices: [CastDevice] = []
    private(set) var isDenied = false
    private var browser: NWBrowser?
    /// Goes up with every start and stop, since results of an earlier search can arrive late.
    private var search = 0

    func start() {
        guard browser == nil else { return }
        search += 1
        let current = search
        // Must match NSBonjourServices in Info.plist.
        let new = NWBrowser(for: .bonjourWithTXTRecord(type: "_googlecast._tcp", domain: nil), using: .tcp)
        new.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(CastDevice.init)
            Task { @MainActor in self?.show(found, from: current) }
        }
        new.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                Task { @MainActor in self?.setDenied(false, from: current) }
            }
            guard case .waiting(let error) = state else { return }
            browserLog.error("search is waiting: \(String(describing: error), privacy: .public)")
            guard case .dns(let code) = error, code == Self.policyDenied else { return }
            Task { @MainActor in self?.setDenied(true, from: current) }
        }
        new.start(queue: .main)
        browser = new
    }

    func stop() {
        browser?.cancel()
        browser = nil
        search += 1
        // Devices may be gone by the next search.
        devices = []
        isDenied = false
    }

    private func setDenied(_ isDenied: Bool, from search: Int) {
        if search == self.search { self.isDenied = isDenied }
    }

    private func show(_ found: [CastDevice], from search: Int) {
        guard search == self.search else { return }
        isDenied = false
        // A device is found once per network interface.
        let byID = Dictionary(grouping: found, by: \.id).compactMapValues(\.first)
        devices = byID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// kDNSServiceErr_PolicyDenied: the user doesn't allow access to the local network.
    nonisolated private static let policyDenied: Int32 = -65570
}

// MARK: - Connecting

extension RemotePlaybackController {

    /// Plays without ads on `device`, through this phone. Returns whether it connected.
    func connect(to device: CastDevice) async -> Bool {
        guard let castSource else { return false }
        return await connect(
            to: device.name,
            youTubeApp: { await self.connectToYouTubeApp(on: device) },
            makeSession: {
                CastSession(
                    channel: NetworkCastChannel(endpoint: device.endpoint), source: castSource, server: CastHTTPServer()
                )
            })
    }

    /// Plays in the YouTube app of `device`, which shows ads but doesn't need this phone.
    func connectToYouTubeApp(on device: CastDevice) async -> Bool {
        let phone = loungeDevice
        return await connect(to: device.name) {
            let id = try await CastScreenIDReader.screenID(over: NetworkCastChannel(endpoint: device.endpoint))
            return LoungeSession(tv: PairedTV(screenId: id, name: device.name), device: phone)
        }
    }
}
#endif
