#if os(iOS)
import BackgroundTasks
import SmartTubeIOSCore
import SwiftUI
import UIKit
import UserNotifications
import os

private let alertsLog = Logger(subsystem: appSubsystem, category: "NewVideoAlerts")

// MARK: - NewVideoAlerts
//
// Notifications for new videos from subscribed channels. The app has no push server, so iOS wakes
// it now and then (BGAppRefreshTask), it checks the subscriptions feed and posts local
// notifications. iOS decides how often that happens; `checkInterval` is only the earliest.

@MainActor
public final class NewVideoAlerts {
    public static let shared = NewVideoAlerts()

    /// Listed in Info.plist under BGTaskSchedulerPermittedIdentifiers.
    nonisolated public static let refreshTaskID =
        (Bundle.main.bundleIdentifier ?? "com.void.smarttube.app") + ".newVideoCheck"

    private static let checkInterval: TimeInterval = 15 * 60
    nonisolated private static let urlKey = "url"

    /// Opens the URL of a tapped notification. A tap that launched the app waits for it.
    public var onOpen: (@MainActor (URL) -> Void)? {
        didSet {
            guard let onOpen, let url = pendingURL else { return }
            pendingURL = nil
            onOpen(url)
        }
    }
    private var pendingURL: URL?

    private let tapHandler = NotificationTapHandler()
    private let checker = NewVideoAlertChecker()
    private var currentCheck: Task<Void, Never>?
    /// Goes up when alerts are turned on or off or the account changes. Older checks stop alerting.
    private var generation = 0

    private init() {}

    /// Call before the app finishes launching, or the tap that launched it is lost.
    public func install() {
        UNUserNotificationCenter.current().delegate = tapHandler
    }

    // MARK: Permission

    /// Asks for permission the first time. Later calls return the user's choice.
    func requestPermission() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            alertsLog.error("requestAuthorization failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    // MARK: Checks

    /// Call when the setting changes. Turning alerts on records today's feed as the baseline.
    public func settingChanged(api: InnerTubeAPI, auth: AuthService, settings: SettingsStore) async {
        await stopCurrentCheck()
        await NewVideoAlertStore.shared.reset()
        guard settings.settings.newVideoAlertsEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
            return
        }
        await check(api: api, auth: auth, settings: settings)
    }

    /// Call when another account or channel becomes active. Its current feed becomes the baseline.
    func accountChanged(api: InnerTubeAPI, auth: AuthService, settings: SettingsStore) async {
        await stopCurrentCheck()
        await check(api: api, auth: auth, settings: settings)
    }

    private func stopCurrentCheck() async {
        generation += 1
        currentCheck?.cancel()
        await currentCheck?.value
    }

    /// Asks iOS for the next background check, replacing the previous request.
    public func scheduleNextCheck(settings: SettingsStore) {
        guard settings.settings.newVideoAlertsEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.checkInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Expected in the Simulator and when Background App Refresh is off.
            alertsLog.error("could not schedule a check: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Checks the feed once and notifies about new videos.
    public func check(api: InnerTubeAPI, auth: AuthService, settings: SettingsStore) async {
        // First, so that a failed check doesn't end the chain.
        scheduleNextCheck(settings: settings)
        guard settings.settings.newVideoAlertsEnabled else { return }
        let previous = currentCheck
        let generation = generation
        let task = Task {
            await previous?.value
            await runCheck(generation: generation, api: api, auth: auth, settings: settings)
        }
        currentCheck = task
        // iOS cancels the background refresh when its time is up.
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runCheck(
        generation: Int, api: InnerTubeAPI, auth: AuthService, settings: SettingsStore
    ) async {
        do {
            let source = try await prepareSource(api: api, auth: auth)
            let watchedIDs = Set(LocalWatchHistoryStore.shared.entries.map(\.video.id))
            let videos = try await checker.check(
                source: source, api: api, filter: NewVideoAlertFilter(settings.settings, watchedIDs: watchedIDs))
            alertsLog.notice("check finished: \(videos.count, privacy: .public) new")
            await post(NewVideoAlertContent.alerts(for: videos), generation: generation)
        } catch {
            alertsLog.error("check failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The videos on screen in the Subscriptions section don't need an alert any more.
    func markSeen(_ ids: [String]) {
        // A background launch can load the feed too, without anyone looking at it.
        guard !ids.isEmpty, UIApplication.shared.applicationState == .active else { return }
        Task { await NewVideoAlertStore.shared.markSeen(ids) }
    }

    /// In a background launch the views that normally hand the token to `api` may not exist.
    private func prepareSource(api: InnerTubeAPI, auth: AuthService) async throws -> NewVideoAlertChecker.Source {
        guard let id = Self.accountID(of: auth) else { return .local }
        await api.setAuthToken(try await auth.validAccessToken())
        return .account(id: id)
    }

    /// The active account and channel, or nil when signed out.
    static func accountID(of auth: AuthService) -> String? {
        auth.isSignedIn ? "\(auth.gaiaId ?? "")/\(auth.activePageId ?? "")" : nil
    }

    // MARK: Notifications

    private func post(_ alerts: [NewVideoAlertContent], generation: Int) async {
        guard !alerts.isEmpty else { return }
        let thumbnails = await Self.downloadThumbnails(for: alerts)
        for alert in alerts {
            guard generation == self.generation else { return }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.threadIdentifier = alert.threadID
            content.userInfo = [Self.urlKey: alert.route.url.absoluteString]
            if let file = thumbnails[alert.id],
                let attachment = try? UNNotificationAttachment(identifier: alert.id, url: file)
            {
                content.attachments = [attachment]
            }
            do {
                try await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
            } catch {
                alertsLog.error("could not post an alert: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Best effort: an alert whose image is missing or slow goes out without it.
    nonisolated private static func downloadThumbnails(for alerts: [NewVideoAlertContent]) async -> [String: URL] {
        await withTaskGroup(of: (String, URL)?.self) { group in
            for alert in alerts {
                guard let url = alert.thumbnailURL else { continue }
                group.addTask {
                    let request = URLRequest(url: url, timeoutInterval: 5)
                    guard let (data, response) = try? await URLSession.shared.data(for: request),
                        (response as? HTTPURLResponse)?.statusCode == 200
                    else { return nil }
                    // The system moves the file away when the notification is posted.
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(alert.id).jpg")
                    guard (try? data.write(to: file)) != nil else { return nil }
                    return (alert.id, file)
                }
            }
            var files: [String: URL] = [:]
            for await case let (id, file)? in group { files[id] = file }
            return files
        }
    }

    fileprivate func open(_ url: URL) {
        if let onOpen { onOpen(url) } else { pendingURL = url }
    }

    nonisolated fileprivate static func url(of notification: UNNotification) -> URL? {
        (notification.request.content.userInfo[urlKey] as? String).flatMap(URL.init(string:))
    }
}

// MARK: - View hookup

extension View {
    /// Connects the app's root view to new-video alerts. `onOpen` gets the URL of a tapped alert.
    public func newVideoAlerts(
        api: InnerTubeAPI, auth: AuthService, settings: SettingsStore, onOpen: @escaping @MainActor (URL) -> Void
    ) -> some View {
        modifier(NewVideoAlertsModifier(api: api, auth: auth, settings: settings, onOpen: onOpen))
    }
}

/// `onAppear` with a `Task` instead of `task`: a Release build of the app target sees through the
/// `some View` above and fails to link against the symbol that `task` needs.
private struct NewVideoAlertsModifier: ViewModifier {
    let api: InnerTubeAPI
    let auth: AuthService
    let settings: SettingsStore
    let onOpen: @MainActor (URL) -> Void

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Afterwards, so the views that act on the URL are already listening.
                Task {
                    NewVideoAlerts.shared.onOpen = onOpen
                    // Force-quitting the app drops the pending request.
                    NewVideoAlerts.shared.scheduleNextCheck(settings: settings)
                }
            }
            .onChange(of: settings.settings.newVideoAlertsEnabled) { _, _ in
                Task { await NewVideoAlerts.shared.settingChanged(api: api, auth: auth, settings: settings) }
            }
            .onChange(of: NewVideoAlerts.accountID(of: auth)) { _, _ in
                Task { await NewVideoAlerts.shared.accountChanged(api: api, auth: auth, settings: settings) }
            }
    }
}

// MARK: - NotificationTapHandler

// The completion-handler methods, not the async ones: those can answer off the main thread, which
// UIKit doesn't allow.
private final class NotificationTapHandler: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let url = NewVideoAlerts.url(of: response.notification)
        {
            Task { @MainActor in NewVideoAlerts.shared.open(url) }
        }
        completionHandler()
    }
}
#endif
