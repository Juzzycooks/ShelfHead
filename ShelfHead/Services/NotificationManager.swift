import Foundation
import Observation
import UserNotifications

/// Thin wrapper over local notifications. Two opt-in uses:
///   • a repeating daily "time to listen" reminder at a user-chosen time, and
///   • a one-shot "download complete" notification.
/// Local notifications need no special entitlement (unlike remote push).
enum NotificationManager {

    /// Prompt for permission (no-op if already decided). Returns whether we're authorized.
    @discardableResult
    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        // Batch 495 (REVIEW 2026-11-11 Y1): no `.badge`; the app never sets one.
        if let granted = try? await center.requestAuthorization(options: [.alert, .sound]) {
            return granted
        }
        return false
    }

    static func isAuthorized() async -> Bool {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    // MARK: - Daily reminder

    /// Batch 505 (scan 2026-12-11 W11): the reminder is no longer one daily repeating request
    /// but seven weekly repeating ones (one per weekday, same time), so a single day can be left
    /// out when the listener has already listened, while every other day keeps repeating with no
    /// help from the app. See `DailyReminderPlanner` for the whole design.
    ///
    /// Called from Settings when the switch goes on or the time changes (always rewrites). Not
    /// main-actor isolated itself, so its existing call sites (a `Binding` setter among them)
    /// are unchanged; the plan reads the playback state on the main actor.
    static func scheduleDailyReminder(hour: Int, minute: Int) {
        Task { @MainActor in
            startObservingPlaybackForDailyReminder()
            // Every caller has already stored the switch as on; this drops a hop that lands
            // after the switch was turned off again (`cancelDailyReminder()` runs synchronously).
            guard UserDefaults.standard.bool(forKey: SettingsKeys.dailyReminder) else { return }
            applyDailyReminderPlan(hour: hour, minute: minute, force: true)
        }
    }

    static func cancelDailyReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: DailyReminderPlanner.allIdentifiers)
        UserDefaults.standard.removeObject(forKey: DailyReminderPlanner.appliedSignatureKey)
    }

    /// Batch 505 (W11): re-plans the pending reminder if it is on. Called when the app comes to
    /// the foreground, at launch, and the first time audio plays each day (so a book started from
    /// CarPlay, a widget or Siri with the phone UI closed also skips today's reminder). Does
    /// nothing at all when the reminder is off: it stays exactly as opt-in as before. Cheap when
    /// nothing changed (the applied plan's signature is remembered).
    @MainActor
    static func refreshDailyReminderIfEnabled() {
        startObservingPlaybackForDailyReminder()
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: SettingsKeys.dailyReminder) else { return }
        let hour = defaults.object(forKey: SettingsKeys.dailyReminderHour) as? Int ?? 19
        let minute = defaults.object(forKey: SettingsKeys.dailyReminderMinute) as? Int ?? 0
        applyDailyReminderPlan(hour: hour, minute: minute, force: false)
    }

    @MainActor
    private static func applyDailyReminderPlan(hour: Int, minute: Int, force: Bool, now: Date = Date()) {
        let calendar = Calendar.current
        let snapshot = SharedPlayback.read()
        let goal = SharedListeningGoal.read()
        let listened = DailyReminderPlanner.listenedToday(
            serverTodaySeconds: goal?.todaySeconds, serverSavedAt: goal?.savedAt,
            lastPlaybackAt: UserDefaults.standard.object(forKey: DailyReminderPlanner.lastPlaybackKey) as? Date,
            snapshotIsPlaying: snapshot?.isPlaying ?? false, snapshotUpdatedAt: snapshot?.updatedAt,
            now: now, calendar: calendar)
        let bookTitle = DailyReminderPlanner.reminderBookTitle(
            title: snapshot?.title, currentTime: snapshot?.currentTime ?? 0, duration: snapshot?.duration ?? 0)
        let plan = DailyReminderPlanner.plan(now: now, hour: hour, minute: minute,
                                             listenedToday: listened, calendar: calendar)
        let signature = plan.signature(hour: hour, minute: minute, bookTitle: bookTitle)
        let defaults = UserDefaults.standard
        if !force, defaults.string(forKey: DailyReminderPlanner.appliedSignatureKey) == signature { return }

        let center = UNUserNotificationCenter.current()
        // Only identifiers this plan doesn't use are removed: the rest are replaced by adding a
        // request with the same identifier ("the new request replaces the pending request",
        // UNNotificationRequest.init(identifier:content:trigger:)). Removing and re-adding the
        // same identifier could race, since removal "executes asynchronously … on a secondary
        // thread" (removePendingNotificationRequests(withIdentifiers:)).
        let used = Set(plan.requests.map(\.identifier))
        center.removePendingNotificationRequests(
            withIdentifiers: DailyReminderPlanner.allIdentifiers.filter { !used.contains($0) })
        for request in plan.requests {
            // Batch 504: built by `NotificationContentFactory` (pinned by tests).
            let content = NotificationContentFactory.dailyReminder(bookTitle: bookTitle)
            let trigger = UNCalendarNotificationTrigger(dateMatching: request.dateComponents, repeats: request.repeats)
            center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: trigger))
        }
        defaults.set(signature, forKey: DailyReminderPlanner.appliedSignatureKey)
    }

    // MARK: Playback hook (Batch 505, W11)

    @MainActor private static var isObservingPlayback = false

    /// Watches `AudioPlayerService.isPlaying` (an `@Observable` property; the same
    /// `withObservationTracking` re-arming idiom `CarPlayCoordinator` uses) and stamps the day
    /// audio first plays, which is the app's own proof of listening today even before the
    /// server's stats catch up or when the phone UI never opens. Started once per process.
    @MainActor
    private static func startObservingPlaybackForDailyReminder() {
        guard !isObservingPlayback else { return }
        isObservingPlayback = true
        observePlayback()
    }

    @MainActor
    private static func observePlayback() {
        let playing = withObservationTracking {
            AudioPlayerService.shared.isPlaying
        } onChange: {
            Task { @MainActor in
                observePlayback()   // re-arm, and read the new value
            }
        }
        guard playing else { return }
        let defaults = UserDefaults.standard
        let now = Date()
        let previous = defaults.object(forKey: DailyReminderPlanner.lastPlaybackKey) as? Date
        defaults.set(now, forKey: DailyReminderPlanner.lastPlaybackKey)
        // Only the first play of the day can change the plan.
        if previous.map({ !Calendar.current.isDate($0, inSameDayAs: now) }) ?? true {
            refreshDailyReminderIfEnabled()
        }
    }

    // MARK: - Download complete

    /// Fire a "download complete" notification if the user enabled it and we're authorized.
    /// Batch 495 (REVIEW 2026-11-11 Y1): `itemId` rides in `userInfo`, so a tap opens the book and
    /// the Play action plays it.
    static func notifyDownloadComplete(title: String, itemId: String) {
        guard SettingsStore.notifyDownloadCompleteEnabled else { return }
        Task {
            guard await isAuthorized() else { return }
            // Batch 504: quiet (passive, no sound) and threaded, so a series auto-download of five
            // books is one silent stack in Notification Centre, not five chimes.
            let content = NotificationContentFactory.downloadComplete(title: title, itemId: itemId)
            let request = UNNotificationRequest(
                identifier: "shelfhead.download.\(UUID().uuidString)",
                content: content,
                trigger: nil   // deliver now
            )
            // In an async context the `add(_:)` async-throwing overload is chosen.
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    // MARK: - Release radar (Batch 442)

    static func releaseReminderId(asin: String) -> String { "shelfhead.releaseRadar.\(asin)" }

    /// Batch 447: why a release reminder was or wasn't set, so the Release Radar sheet can say so
    /// (before, a denied permission just left the button on "Remind me" with no explanation).
    enum ReleaseReminderResult: Equatable {
        case scheduled
        case notificationsOff
        case releaseDayPassed
        case failed
    }

    /// Schedule a one-shot local notification at 09:00 on `releaseDate` (a start-of-day `Date`).
    @discardableResult
    static func scheduleReleaseReminder(asin: String, title: String, seriesName: String, sequenceLabel: String,
                                        releaseDate: Date, calendar: Calendar = .current) async -> ReleaseReminderResult {
        guard await requestAuthorization() else { return .notificationsOff }
        // Batch 495 (REVIEW 2026-11-11 Y1): asking for a reminder is asking for the notification,
        // so the Settings switch (System & Privacy › Notifications) comes back on if it was off.
        if !SettingsStore.releaseReminderNotificationsEnabled {
            UserDefaults.standard.set(true, forKey: SettingsKeys.releaseReminderNotifications)
        }
        var comps = calendar.dateComponents([.year, .month, .day], from: releaseDate)
        comps.hour = 9
        comps.minute = 0
        guard let fire = calendar.date(from: comps), fire > Date() else { return .releaseDayPassed }
        // Batch 504: built by `NotificationContentFactory` (pinned by tests).
        let content = NotificationContentFactory.releaseReminder(title: title, seriesName: seriesName,
                                                                 sequenceLabel: sequenceLabel)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(identifier: releaseReminderId(asin: asin), content: content, trigger: trigger)
        return (try? await UNUserNotificationCenter.current().add(request)) != nil ? .scheduled : .failed
    }

    static func cancelReleaseReminder(asin: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [releaseReminderId(asin: asin)])
    }

    static func hasReleaseReminder(asin: String) async -> Bool {
        await UNUserNotificationCenter.current().pendingNotificationRequests()
            .contains { $0.identifier == releaseReminderId(asin: asin) }
    }

    /// Batch 495 (REVIEW 2026-11-11 Y1): the Release-day reminders switch turned off removes every
    /// pending one.
    static func cancelAllReleaseReminders() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(releaseReminderId(asin: "")) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    // MARK: - Categories (Batch 495, REVIEW 2026-11-11 Y1)

    /// Registered at launch (`NotificationResponder.install()`). Both actions bring the app to
    /// the foreground: starting a non-mixable `.playback` session from the background isn't
    /// allowed, and the foreground path also keeps App Lock in front of playback.
    static var categories: Set<UNNotificationCategory> {
        let resume = UNNotificationAction(identifier: NotificationRoute.resumeAction,
                                          title: String(localized: "Resume", comment: "Daily reminder notification action: resume the last book"),
                                          options: [.foreground])
        let play = UNNotificationAction(identifier: NotificationRoute.playAction,
                                        title: String(localized: "Play", comment: "Download-complete notification action: play the downloaded book"),
                                        options: [.foreground])
        return [
            UNNotificationCategory(identifier: NotificationRoute.Category.dailyReminder.rawValue,
                                   actions: [resume], intentIdentifiers: []),
            UNNotificationCategory(identifier: NotificationRoute.Category.downloadComplete.rawValue,
                                   actions: [play], intentIdentifiers: []),
            UNNotificationCategory(identifier: NotificationRoute.Category.releaseReminder.rawValue,
                                   actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: NotificationRoute.Category.householdRecommendation.rawValue,
                                   actions: [], intentIdentifiers: []),
        ]
    }
}

// MARK: - Daily reminder plan (Batch 505, scan 2026-12-11 W11)

/// Batch 505 (W11): when the daily listening reminder fires, as pure decisions pinned by
/// `Batch505DailyReminderPlannerTests`.
///
/// Design. A local notification can't be cancelled at fire time (the app isn't running then),
/// and one daily repeating calendar trigger can't skip a single day. So the reminder is seven
/// repeating calendar triggers, one per weekday at the chosen time (`UNCalendarNotificationTrigger`
/// with `repeats: true`, iOS 10+, matches only the components you set). Left alone they fire every
/// day forever, exactly like the old single trigger, whether or not the app is ever opened.
///
/// When the listener has already listened today and today's reminder time is still ahead, today's
/// weekday trigger is left out and replaced by one-shot triggers on that weekday for the next
/// `skipWeeksCovered` weeks. The next reminder is then tomorrow's. The next time the plan is
/// worked out on a later day (any foreground, launch, or first play of a day) the weekday's
/// repeating trigger comes back and the one-shots go. If the app never runs again after a
/// skip, that weekday still fires for four more weeks and every other weekday for ever.
///
/// "Listened today" is any of: the server's listening stats for today (the figure the Stats
/// goal ring and the goal widget show, cached in `SharedListeningGoal` with the day it was
/// measured) above zero; audio having started playing in this app today (stamped by
/// `NotificationManager`'s playback hook); or the shared playback snapshot saying it is playing
/// and was written today.
nonisolated enum DailyReminderPlanner {
    /// The identifier used before Batch 505 (one daily repeating request). Still removed.
    static let legacyIdentifier = "shelfhead.dailyReminder"
    /// How many weeks of one-shots cover a skipped weekday.
    static let skipWeeksCovered = 4
    static let appliedSignatureKey = "shelfhead_dailyReminderAppliedPlan"
    static let lastPlaybackKey = "shelfhead_dailyReminderLastPlaybackAt"

    /// `weekday` as `Calendar` numbers it (1 = Sunday … 7 = Saturday).
    static func weekdayIdentifier(_ weekday: Int) -> String { "shelfhead.dailyReminder.weekday.\(weekday)" }
    static func skipIdentifier(_ week: Int) -> String { "shelfhead.dailyReminder.skip.\(week)" }

    static var allIdentifiers: [String] {
        [legacyIdentifier] + (1...7).map(weekdayIdentifier) + (1...skipWeeksCovered).map(skipIdentifier)
    }

    struct Request: Equatable {
        var identifier: String
        var dateComponents: DateComponents
        var repeats: Bool
    }

    struct Plan: Equatable {
        /// Today's reminder is left out.
        var skipsToday: Bool
        /// When the next reminder fires.
        var nextFire: Date
        var requests: [Request]

        /// What was applied, so an unchanged plan isn't rewritten on every foreground.
        func signature(hour: Int, minute: Int, bookTitle: String?) -> String {
            let parts = requests.map { request -> String in
                let c = request.dateComponents
                let fields: [Int?] = [c.year, c.month, c.day, c.weekday]
                return request.identifier + "," + fields.map { $0.map(String.init) ?? "-" }.joined(separator: ",")
            }
            return "\(hour):\(minute)|\(bookTitle ?? "")|" + parts.joined(separator: ";")
        }
    }

    /// Today's reminder time.
    static func reminderTime(on day: Date, hour: Int, minute: Int, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
            ?? calendar.startOfDay(for: day)
    }

    /// The next time the reminder should fire: today at the reminder time if that's still ahead
    /// and there's been no listening today, otherwise tomorrow at the reminder time.
    static func nextFireDate(now: Date, hour: Int, minute: Int, listenedToday: Bool,
                             calendar: Calendar = .current) -> Date {
        let today = reminderTime(on: now, hour: hour, minute: minute, calendar: calendar)
        if now < today, !listenedToday { return today }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        return reminderTime(on: tomorrow, hour: hour, minute: minute, calendar: calendar)
    }

    static func plan(now: Date, hour: Int, minute: Int, listenedToday: Bool,
                     calendar: Calendar = .current) -> Plan {
        let todayAt = reminderTime(on: now, hour: hour, minute: minute, calendar: calendar)
        // Once today's time has passed there's nothing to skip: today's trigger next fires in a week.
        let skipsToday = listenedToday && now < todayAt
        let todayWeekday = calendar.component(.weekday, from: now)

        var requests: [Request] = []
        for weekday in 1...7 where !(skipsToday && weekday == todayWeekday) {
            var c = DateComponents()
            c.weekday = weekday
            c.hour = hour
            c.minute = minute
            requests.append(Request(identifier: weekdayIdentifier(weekday), dateComponents: c, repeats: true))
        }
        if skipsToday {
            for week in 1...skipWeeksCovered {
                guard let date = calendar.date(byAdding: .day, value: 7 * week, to: todayAt) else { continue }
                var c = calendar.dateComponents([.year, .month, .day], from: date)
                c.hour = hour
                c.minute = minute
                requests.append(Request(identifier: skipIdentifier(week), dateComponents: c, repeats: false))
            }
        }
        return Plan(skipsToday: skipsToday,
                    nextFire: nextFireDate(now: now, hour: hour, minute: minute,
                                           listenedToday: listenedToday, calendar: calendar),
                    requests: requests)
    }

    /// Whether any listening is known for today (see the type's comment for the three sources).
    static func listenedToday(serverTodaySeconds: Double?, serverSavedAt: Date?, lastPlaybackAt: Date?,
                              snapshotIsPlaying: Bool, snapshotUpdatedAt: Date?,
                              now: Date, calendar: Calendar = .current) -> Bool {
        if let seconds = serverTodaySeconds, seconds > 0, let saved = serverSavedAt,
           calendar.isDate(saved, inSameDayAs: now) { return true }
        if let played = lastPlaybackAt, calendar.isDate(played, inSameDayAs: now) { return true }
        if snapshotIsPlaying, let updated = snapshotUpdatedAt, calendar.isDate(updated, inSameDayAs: now) { return true }
        return false
    }

    /// The book to name in the reminder: the loaded (or last) book, unless it's finished or
    /// there isn't one. "(Unabridged)" is stripped as everywhere else the title is shown.
    static func reminderBookTitle(title: String?, currentTime: Double, duration: Double) -> String? {
        guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if duration > 0, currentTime / duration >= 0.995 { return nil }
        let normalized = SharedPlayback.normalizedTitle(raw)
        return normalized.isEmpty ? nil : normalized
    }
}

// MARK: - Content (Batch 504)

/// Batch 504: what each local notification says and how loudly. Pure (builds a value, schedules
/// nothing); pinned by `Batch504NotificationContentTests`.
///
/// Each kind has its own `threadIdentifier`, so Notification Centre groups them by kind
/// (UNMutableNotificationContent.threadIdentifier, iOS 10+: "assign the same thread identifier
/// string to all notifications that you want to group together visually").
///
/// Only download-complete goes quiet: `.passive` ("adds the notification to the notification list
/// without lighting up the screen or playing a sound", UNNotificationInterruptionLevel.passive,
/// iOS 15+) and no sound. Passive needs no entitlement; the HIG (Managing notifications) ties an
/// entitlement to Critical only, and Time Sensitive is a capability we don't use. The daily
/// reminder, release reminders and Household recommendations are things the listener asked to be
/// told about, so they keep the default sound and the default (active) interruption level.
nonisolated enum NotificationContentFactory {
    enum ThreadID: String, CaseIterable, Sendable {
        case downloads = "shelfhead.thread.downloads"
        case dailyReminder = "shelfhead.thread.dailyReminder"
        case releaseReminders = "shelfhead.thread.releaseReminders"
        case household = "shelfhead.thread.household"
    }

    /// Batch 505 (scan 2026-12-11 W11): names the current (or last) book when it is known.
    static func dailyReminder(bookTitle: String? = nil) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Time to listen", comment: "Daily reminder notification title")
        if let book = bookTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !book.isEmpty {
            content.body = String(localized: "Pick up \(book) where you left off.",
                                  comment: "Daily reminder notification body. %@ is the title of the book being listened to.")
        } else {
            content.body = String(localized: "Pick up where you left off in ShelfHead.", comment: "Daily reminder notification body")
        }
        content.sound = .default
        // Batch 495 (REVIEW 2026-11-11 Y1): tap opens Now Playing; the Resume action plays.
        content.categoryIdentifier = NotificationRoute.Category.dailyReminder.rawValue
        content.threadIdentifier = ThreadID.dailyReminder.rawValue
        return content
    }

    static func downloadComplete(title: String, itemId: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Download complete", comment: "Download-complete notification title")
        content.body = String(localized: "\(title) is ready for offline listening.", comment: "Download-complete notification body. %@ is the audiobook title.")
        // Batch 504: no sound, passive, one stack.
        content.sound = nil
        content.interruptionLevel = .passive
        content.threadIdentifier = ThreadID.downloads.rawValue
        content.categoryIdentifier = NotificationRoute.Category.downloadComplete.rawValue
        content.userInfo = NotificationRoute.Payload(itemId: itemId).userInfo
        return content
    }

    static func releaseReminder(title: String, seriesName: String, sequenceLabel: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        // Batch 505 (scan 2026-12-11 W10): the book leads, in the title, which is the line a
        // banner and the Lock Screen show first; it used to say only "Out today".
        content.title = String(localized: "\(title) is out today", comment: "Release-day notification title. %@ is the book title.")
        content.body = String(localized: "\(seriesName), \(sequenceLabel). Tap to open the series.",
                              comment: "Release-day notification body. Series name, then a label like 'Book 5'. A tap opens the series in the library.")
        content.sound = .default
        // Batch 495 (REVIEW 2026-11-11 Y1): a tap searches Library for the series (the radar
        // entry itself has no link of its own).
        content.categoryIdentifier = NotificationRoute.Category.releaseReminder.rawValue
        content.userInfo = NotificationRoute.Payload(seriesName: seriesName).userInfo
        content.threadIdentifier = ThreadID.releaseReminders.rawValue
        return content
    }

    /// `sender` is already resolved (a member's name, or the localised "Someone").
    static func householdRecommendation(sender: String, bookTitle: String, itemId: String?,
                                        serverFingerprint: String?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "New recommendation", comment: "Household notification title")
        content.body = String(localized: "\(sender) recommends \(bookTitle).",
                              comment: "Household notification body. First %@ is a member's name, second is a book title.")
        content.sound = .default
        // Batch 495 (Y1): a tap opens the book (same server) or the Household page.
        content.categoryIdentifier = NotificationRoute.Category.householdRecommendation.rawValue
        content.userInfo = NotificationRoute.Payload(itemId: itemId,
                                                     serverFingerprint: serverFingerprint).userInfo
        content.threadIdentifier = ThreadID.household.rawValue
        return content
    }
}

// MARK: - Settings (Batch 495, REVIEW 2026-11-11 Y1)

extension SettingsKeys {
    /// Release-day reminders from Release Radar. Default on (today's behaviour: a reminder you set fires).
    static let releaseReminderNotifications = "settings_releaseReminderNotifications"
}

extension SettingsStore {
    static var releaseReminderNotificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.releaseReminderNotifications) as? Bool ?? true
    }
}

// MARK: - Routing (Batch 495, REVIEW 2026-11-11 Y1)

/// What a tapped notification (or one of its actions) opens, as a `shelfhead://` link. The link is
/// handed to `IncomingLinkInbox`, so it takes the one deep-link path (`MainTabView.handleDeepLink`)
/// and waits behind sign-in, the profile picker and App Lock like any other link. Pure; pinned by
/// `Batch495NotificationsRouteTests`.
nonisolated enum NotificationRoute {
    enum Category: String, CaseIterable, Sendable {
        case dailyReminder = "shelfhead.category.dailyReminder"
        case downloadComplete = "shelfhead.category.downloadComplete"
        case releaseReminder = "shelfhead.category.releaseReminder"
        case householdRecommendation = "shelfhead.category.householdRecommendation"
    }

    static let resumeAction = "shelfhead.action.resume"
    static let playAction = "shelfhead.action.play"

    /// The few strings a notification carries in `userInfo`.
    struct Payload: Equatable, Sendable {
        static let itemIdKey = "itemId"
        static let seriesNameKey = "seriesName"
        static let serverFingerprintKey = "serverFingerprint"

        var itemId: String?
        var seriesName: String?
        var serverFingerprint: String?

        init(itemId: String? = nil, seriesName: String? = nil, serverFingerprint: String? = nil) {
            self.itemId = itemId
            self.seriesName = seriesName
            self.serverFingerprint = serverFingerprint
        }

        init(userInfo: [AnyHashable: Any]) {
            func string(_ key: String) -> String? {
                guard let value = userInfo[key] as? String, !value.isEmpty else { return nil }
                return value
            }
            self.init(itemId: string(Self.itemIdKey), seriesName: string(Self.seriesNameKey),
                      serverFingerprint: string(Self.serverFingerprintKey))
        }

        var userInfo: [String: String] {
            var info: [String: String] = [:]
            if let itemId { info[Self.itemIdKey] = itemId }
            if let seriesName { info[Self.seriesNameKey] = seriesName }
            if let serverFingerprint { info[Self.serverFingerprintKey] = serverFingerprint }
            return info
        }
    }

    /// The link for a response, or nil to just open the app where it was (a dismissal, an unknown
    /// category or action, or a release reminder with nothing to search for).
    /// `currentServerFingerprint` is the signed-in server's, so a recommendation for a book on
    /// another server opens the Household page instead of a book that can't be found here.
    static func url(categoryIdentifier: String, actionIdentifier: String, payload: Payload,
                    currentServerFingerprint: String) -> URL? {
        guard let category = Category(rawValue: categoryIdentifier) else { return nil }
        let isDefault = actionIdentifier == UNNotificationDefaultActionIdentifier
        switch category {
        case .dailyReminder:
            if actionIdentifier == resumeAction { return URL(string: "shelfhead://resume") }
            return isDefault ? URL(string: "shelfhead://nowplaying") : nil
        case .downloadComplete:
            let play = actionIdentifier == playAction
            guard play || isDefault else { return nil }
            guard let id = payload.itemId else { return URL(string: "shelfhead://downloads") }
            return link(host: "book", id: id, query: play ? [URLQueryItem(name: "play", value: "1")] : nil)
        case .releaseReminder:
            guard isDefault, let series = payload.seriesName else { return nil }
            // Batch 497 (Y1): the series page when the library has it (`MainTabView` resolves the
            // name; no match, no library or no server falls back to `shelfhead://search?q=`).
            return link(host: "series", id: nil, query: [URLQueryItem(name: "name", value: series)])
        case .householdRecommendation:
            guard isDefault else { return nil }
            if let id = payload.itemId, let fingerprint = payload.serverFingerprint,
               !currentServerFingerprint.isEmpty, fingerprint == currentServerFingerprint {
                return link(host: "book", id: id, query: nil)
            }
            return URL(string: "shelfhead://household")
        }
    }

    /// Whether a notification that arrives with ShelfHead open shows as a banner. The daily
    /// reminder doesn't (you're already in the app); it still goes to Notification Centre.
    /// Batch 507: nor does download-complete. Since Batch 504 it is passive and silent, and
    /// with the app open the Downloads screen already shows the finished book, so a banner
    /// sliding over the app would repeat it.
    static func showsBannerInForeground(categoryIdentifier: String) -> Bool {
        switch Category(rawValue: categoryIdentifier) {
        case .dailyReminder, .downloadComplete: return false
        case .releaseReminder, .householdRecommendation, .none: return true
        }
    }

    /// Batch 507: how `NotificationResponder.willPresent` presents a notification that arrives
    /// with ShelfHead in the foreground. Without a banner it goes to Notification Centre only
    /// (`.list`: "Show the notification in Notification Center"), with no sound
    /// (developer.apple.com/documentation/usernotifications/unnotificationpresentationoptions,
    /// `.list`/`.banner`/`.sound`, iOS 14+). Pure, for tests.
    static func foregroundPresentation(categoryIdentifier: String) -> UNNotificationPresentationOptions {
        showsBannerInForeground(categoryIdentifier: categoryIdentifier) ? [.banner, .list, .sound] : [.list]
    }

    private static func link(host: String, id: String?, query: [URLQueryItem]?) -> URL? {
        var components = URLComponents()
        components.scheme = "shelfhead"
        components.host = host
        if let id { components.path = "/" + id }
        components.queryItems = query
        return components.url
    }
}

/// Batch 495 (REVIEW 2026-11-11 Y1): the `UNUserNotificationCenter` delegate. Installed from
/// `AppDelegate.application(_:willFinishLaunchingWithOptions:)`, because Apple's docs require the
/// delegate to be set before launch finishes or a cold-start tap is missed
/// (UNUserNotificationCenterDelegate, "You must assign your delegate object … before your app
/// finishes launching"). Not main-actor isolated: the system may call it on any queue, so it reads
/// the response there and hops to the main actor with plain strings only.
final class NotificationResponder: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = NotificationResponder()

    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self   // `delegate` is weak; `shared` keeps this alive.
        center.setNotificationCategories(NotificationManager.categories)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let action = response.actionIdentifier
        let payload = NotificationRoute.Payload(userInfo: content.userInfo)
        await MainActor.run {
            let fingerprint = ServerFingerprint.fingerprint(forServerURL: AuthStore.shared.serverURL)
            guard let url = NotificationRoute.url(categoryIdentifier: category, actionIdentifier: action,
                                                  payload: payload, currentServerFingerprint: fingerprint) else { return }
            IncomingLinkInbox.shared.hold(url)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        NotificationRoute.foregroundPresentation(categoryIdentifier: notification.request.content.categoryIdentifier)
    }
}
