//
//  NotificationManager.swift
//  Menu Bar Usage for Claude
//
//  Delivers the app's macOS notifications: usage alerts (decided by
//  UsageAlerts), the authentication-lost alert and the test banner.
//

import AppKit
import Foundation
import Observation
import UserNotifications

@Observable
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, UsageNotifying {

    /// The current macOS notification authorization status for this app.
    /// Refreshed each time the Notifications settings tab appears and
    /// once at app launch when polling starts.
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    // MARK: - Delegate setup

    /// Registers this instance as the notification center's delegate so
    /// that `willPresent` is called even when the app is in the foreground.
    /// Also registers the interactive notification category for the
    /// auth-lost alert so the "Reauthenticate" action button appears.
    /// Must be called once, early in the app lifecycle (e.g. from
    /// `startPolling()`).
    func registerAsDelegate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // An auth-lost alert left over from a previous run is out of date.
        center.removeDeliveredNotifications(withIdentifiers: [Self.authLostIdentifier])

        let reauthAction = UNNotificationAction(
            identifier: Self.reauthActionIdentifier,
            title: "Reauthenticate",
            options: []
        )
        let authLostCategory = UNNotificationCategory(
            identifier: Self.authLostCategoryIdentifier,
            actions: [reauthAction],
            intentIdentifiers: []
        )

        let manageUsageAction = UNNotificationAction(
            identifier: Self.manageUsageActionIdentifier,
            title: "Manage Usage",
            options: [.foreground]
        )
        let thresholdCategory = UNNotificationCategory(
            identifier: Self.thresholdCategoryIdentifier,
            actions: [manageUsageAction],
            intentIdentifiers: []
        )

        // setNotificationCategories replaces all categories, so both
        // must be registered in a single call.
        center.setNotificationCategories([authLostCategory, thresholdCategory])
    }

    /// Always present banners and play sounds, even when the app is in the
    /// foreground. Without this, macOS silences notifications whenever the
    /// popover, Settings, or onboarding window is the key window — which
    /// is exactly when the user is most likely to trigger a threshold-
    /// crossing fetch via `refreshNow()`.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    /// Handles notification interactions by mapping them to an
    /// ``Interaction`` and performing it on the main actor. The mapping is
    /// a pure static function so it can be unit-tested without a
    /// `UNNotificationResponse`, which has no public initialiser.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let category = response.notification.request.content.categoryIdentifier
        let action = response.actionIdentifier
        guard let interaction = Self.interaction(category: category, action: action) else { return }
        await MainActor.run { self.perform(interaction) }
    }

    // MARK: - Interaction routing

    /// What a notification interaction asks the app to do.
    nonisolated enum Interaction: Equatable, Sendable {
        /// The auth-lost notification was clicked, or its "Reauthenticate"
        /// button pressed.
        case reauthenticate
        /// The "Manage Usage" button on a threshold notification was pressed.
        case openUsageSettings
    }

    /// Invoked for ``Interaction/reauthenticate``. The app wires it to the store's
    /// `manualRetry()`, which re-reads the Keychain after any refresh.
    var reauthenticateHandler: (() -> Void)?

    /// Maps a delivered notification's category and the action the user
    /// chose to the ``Interaction`` it represents, or `nil` when nothing
    /// should happen (dismissal, or clicking a banner with no click
    /// behaviour).
    nonisolated static func interaction(category: String, action: String) -> Interaction? {
        switch (category, action) {
        case (authLostCategoryIdentifier, UNNotificationDefaultActionIdentifier),
             (authLostCategoryIdentifier, reauthActionIdentifier):
            return .reauthenticate
        case (thresholdCategoryIdentifier, manageUsageActionIdentifier):
            return .openUsageSettings
        default:
            return nil
        }
    }

    /// Performs an interaction. Split from the delegate callback so tests
    /// can drive it directly.
    func perform(_ interaction: Interaction) {
        switch interaction {
        case .reauthenticate:
            reauthenticateHandler?()
        case .openUsageSettings:
            if let url = URL(string: "https://claude.ai/settings/usage") {
                BrowserHelper.open(url)
            }
        }
    }

    // MARK: - Threshold tracking

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var alerts: UsageAlerts
    @ObservationIgnored private var resetAlerts: ResetAlerts

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        alerts = UsageAlerts.load(from: defaults)
        resetAlerts = ResetAlerts.load(from: defaults)
        super.init()
    }

    // MARK: - Authorization

    /// Re-reads the authorization status from `UNUserNotificationCenter`.
    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    /// Requests notification authorization for the first time. Only has
    /// an effect when `authorizationStatus == .notDetermined` — once the
    /// user has responded to the system prompt, subsequent calls are
    /// no-ops and the status settles to `.authorized` or `.denied`.
    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])
        await refreshAuthorizationStatus()
    }

    /// Asks macOS for permission the first time an alert is switched on, so the
    /// system prompt appears without a separate button press.
    func requestAuthorizationIfNeeded() {
        guard authorizationStatus == .notDetermined else { return }
        Task { await requestAuthorization() }
    }

    /// Opens System Settings → Notifications so the user can re-enable
    /// notifications after previously denying them.
    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Evaluation

    private var canDeliver: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    /// Called after each successful usage fetch. Delivers the alerts due for
    /// every quota and saves the trackers when they change.
    func evaluateThresholds(snapshot: UsageSnapshot) {
        let before = alerts
        let due = alerts.evaluate(
            snapshot: snapshot,
            preferences: UsageAlerts.Preferences(defaults: defaults),
            canDeliver: canDeliver
        )
        if alerts != before {
            alerts.save(to: defaults)
        }
        let now = Date()
        for alert in due {
            let message = alert.message(now: now)
            deliverNotification(
                title: message.title,
                body: message.body,
                identifier: message.identifier,
                categoryIdentifier: alert.event == .windowReset ? nil : Self.thresholdCategoryIdentifier
            )
        }
    }

    /// Called after each successful fetch once the resets have been checked.
    /// Delivers the limit reset alerts that are due and saves their state.
    func evaluateResets(snapshot: UsageSnapshot, resets: LimitResets) {
        let now = Date()
        let before = resetAlerts
        let due = resetAlerts.evaluate(
            resets: resets,
            snapshot: snapshot,
            preferences: ResetAlerts.Preferences(defaults: defaults),
            canDeliver: canDeliver,
            now: now
        )
        if resetAlerts != before {
            resetAlerts.save(to: defaults)
        }
        for alert in due {
            let message = alert.message(scopedTitle: snapshot.scopedWeekly?.title, now: now)
            deliverNotification(
                title: message.title,
                body: message.body,
                identifier: message.identifier,
                categoryIdentifier: Self.thresholdCategoryIdentifier
            )
        }
    }

    /// The limit resets are no longer checked, so the next check starts a new baseline.
    func resetChecksStopped() {
        let before = resetAlerts
        resetAlerts.forgetSeenGrants()
        if resetAlerts != before {
            resetAlerts.save(to: defaults)
        }
    }

    // MARK: - Test

    /// Sends a test notification so the user can verify delivery works.
    /// Refreshes authorization status first so the result is accurate.
    func sendTestNotification() async {
        await refreshAuthorizationStatus()
        deliverNotification(
            title: "Test Notification",
            body: "Notifications from Menu Bar Usage for Claude are working.",
            identifier: "usage-test",
            categoryIdentifier: Self.thresholdCategoryIdentifier
        )
    }

    // MARK: - Private helpers

    private func deliverNotification(
        title: String,
        body: String,
        identifier: String,
        categoryIdentifier: String? = nil
    ) {
        guard canDeliver else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let categoryIdentifier {
            content.categoryIdentifier = categoryIdentifier
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Authentication-lost notification

    private static let authLostCategoryIdentifier = "auth-lost"
    private static let reauthActionIdentifier = "reauth-action"
    private static let thresholdCategoryIdentifier = "usage-threshold"
    private static let manageUsageActionIdentifier = "manage-usage-action"

    private static let authLostIdentifier = "auth-lost-notification"

    /// Set after the auth-lost alert fires; cleared when authentication works again.
    private var hasFiredAuthLostNotification = false

    /// Delivers the auth-lost alert, at most once until `authenticationRestored()`.
    func authenticationLost() {
        guard !hasFiredAuthLostNotification else { return }
        guard canDeliver else { return }
        hasFiredAuthLostNotification = true
        let content = UNMutableNotificationContent()
        content.title = "Authentication Lost"
        content.body = "Menu Bar Usage for Claude can no longer access your Claude credentials. Tap to reauthenticate."
        content.sound = .default
        content.categoryIdentifier = Self.authLostCategoryIdentifier
        let request = UNNotificationRequest(identifier: Self.authLostIdentifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Re-arms the auth-lost alert and takes a delivered one out of Notification
    /// Center, since it no longer describes anything.
    func authenticationRestored() {
        guard hasFiredAuthLostNotification else { return }
        hasFiredAuthLostNotification = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.authLostIdentifier])
    }
}

/// The notifications `UsageStore` raises.
protocol UsageNotifying: AnyObject {
    func authenticationLost()
    func authenticationRestored()
    func evaluateThresholds(snapshot: UsageSnapshot)
    func evaluateResets(snapshot: UsageSnapshot, resets: LimitResets)
    func resetChecksStopped()
}
