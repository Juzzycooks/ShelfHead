import SwiftUI
import Intents
import AppIntents
import UniformTypeIdentifiers

/// Batch 505 (scan 2026-12-11 S4): the anchor for the daily goal row below. Declared here
/// rather than in `SettingsSearchIndex.swift` so this batch's file ownership stays clean;
/// same `playback.` prefix as the page's other rows.
extension SettingsRow {
    static let dailyGoal = "playback.dailyGoal"
}

/// The Playback page's sections: Listening Profile, Playback, Up Next, While Playing.
/// Split out of `SettingsView`'s single giant `playbackAppearancePage` List (UI-12,
/// REVIEW_2026-08-12.md, "Split SettingsView.swift into Views/Settings/") — the
/// Listening Profile picker stays paired with the raw playback toggles/pickers it's a
/// preset shortcut for, rather than becoming its own page.
///
/// Critique 2026-10-06 (distill): this used to be one 14-control "Playback" group that
/// also held Spotlight, Classic Lock Screen and iCloud sync. Those three moved to
/// `SystemPrivacySettingsSection` (below); what's left is grouped by the decision it
/// governs, and "Stream on cellular" moved in from Settings > Downloads. Every binding,
/// key and side effect is unchanged.
///
/// Batch 505 (scan 2026-12-11 S3/S4): the two skip mechanisms moved into a "Skipping"
/// section with one footer, "Stream on cellular" into a "Cellular Data" section, and a
/// "Listening Goal" section offers the Stats tab's daily goal. Keys and defaults unchanged.
struct PlaybackSettingsSection: View {
    @State private var listeningProfileManager = ListeningProfileManager.shared

    @AppStorage(SettingsKeys.defaultPlaybackSpeed) private var defaultPlaybackSpeed: Double = 1.0
    @AppStorage(SettingsKeys.skipForwardInterval) private var skipForwardInterval: Double = 30
    @AppStorage(SettingsKeys.skipBackwardInterval) private var skipBackwardInterval: Double = 15
    @AppStorage(SettingsKeys.smartRewind) private var smartRewind = true
    @AppStorage(SettingsKeys.keepScreenAwake) private var keepScreenAwake = false
    @AppStorage(SettingsKeys.hapticsEnabled) private var hapticsEnabled = true
    @AppStorage(SettingsKeys.chapterHaptics) private var chapterHaptics = true
    @AppStorage(SettingsKeys.autoplayNext) private var autoplayNext = true
    @AppStorage(SettingsKeys.autoContinueSeries) private var autoContinueSeries = false
    // Batch 499 (REVIEW 2026-11-11 F18): off by default.
    @AppStorage(SettingsKeys.autoResumeOnCarPlay) private var autoResumeOnCarPlay = false
    @AppStorage(SettingsKeys.autoSkipIntroOutro) private var autoSkipIntroOutro = false
    @AppStorage(SettingsKeys.chapterSkipStart) private var chapterSkipStart = 0
    @AppStorage(SettingsKeys.chapterSkipEnd) private var chapterSkipEnd = 0
    /// Critique 2026-10-06 (distill): moved from Settings > Downloads — it governs
    /// streaming playback, not downloads. Same key and default as before.
    @AppStorage(SettingsKeys.allowCellularStreaming) private var allowCellularStreaming = true
    /// Batch 505 (scan 2026-12-11 S4): the Stats tab's daily goal, same key and default.
    @AppStorage(SettingsKeys.dailyListeningGoalMinutes) private var dailyGoalMinutes = 30

    private let skipOptions: [Double] = [10, 15, 30, 45, 60]

    var body: some View {
        Group {
            Section {
                ForEach(ListeningProfile.offered(active: listeningProfileManager.activeProfile)) { profile in
                    Button {
                        Haptics.selection()
                        // Batch 506: the same confirmation toast with Undo as the player's menu.
                        guard profile != listeningProfileManager.activeProfile else { return }
                        listeningProfileManager.activateConfirmingChanges(profile)
                    } label: {
                        HStack {
                            settingRow(profile.icon, .verbatim(profile.label))
                            Spacer()
                            if listeningProfileManager.activeProfile == profile {
                                Image(systemName: "checkmark").foregroundStyle(Color.shelfAmberText)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(listeningProfileManager.activeProfile == profile ? .isSelected : [])
                    .settingsRowAnchor(ifPresent: profile == ListeningProfile.allCases.first ? SettingsRow.listeningProfile : nil)
                }
            } header: {
                RetroSectionHeader(title: "Listening Profile")
            } footer: {
                // Critique 2026-10-06 (distill): one line; the restore note only while a
                // profile is on, where it applies.
                Typo.supporting(Text(listeningProfileManager.activeProfile == .off
                    ? listeningProfileManager.activeProfile.subtitle
                    : String(localized: "\(listeningProfileManager.activeProfile.subtitle). Pick \u{201C}Off\u{201D} to restore your own settings.", comment: "Listening profile footer. %@ is the active profile’s one-line description.")))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)

            Section {
                // P-7/P-8 (REVIEW_2026-09-14_DESIGN.md): `SettingsControlRow` couples
                // icon+title into one `settingRow` label and moves the Picker below it at
                // accessibility sizes; the Picker keeps a real (hidden) label of its own
                // for VoiceOver.
                SettingsControlRow(icon: "gauge.with.needle", title: "Default Speed") {
                    Picker("Default Speed", selection: $defaultPlaybackSpeed) {
                        ForEach(PlaybackSpeed.allCases, id: \.rawValue) { speed in
                            Text(speed.label).tag(speed.rawValue)
                        }
                    }
                    .labelsHidden()
                }
                .settingsRowAnchor(SettingsRow.defaultSpeed)

                SettingsControlRow(icon: "gobackward", title: "Skip Back") {
                    Picker("Skip Back", selection: $skipBackwardInterval) {
                        ForEach(skipOptions, id: \.self) { secs in
                            Text("\(Int(secs)) seconds").tag(secs)
                        }
                    }
                    .labelsHidden()
                }
                .settingsRowAnchor(SettingsRow.skipIntervals)

                SettingsControlRow(icon: "goforward", title: "Skip Forward") {
                    Picker("Skip Forward", selection: $skipForwardInterval) {
                        ForEach(skipOptions, id: \.self) { secs in
                            Text("\(Int(secs)) seconds").tag(secs)
                        }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $smartRewind) {
                        settingRow("gobackward", "Smart rewind on resume")
                    }
                    SettingsCaption(text: "Replays a few seconds when you come back.",
                                    topic: "Smart rewind",
                                    detail: "The longer playback was paused, the further back it starts, so you pick up the thread.")
                }
                .settingsRowAnchor(SettingsRow.smartRewind)
            } header: {
                RetroSectionHeader(title: "Playback")
            }
            .listRowBackground(Color.shelfCard)

            // Batch 505 (scan 2026-12-11 S3): the two skip mechanisms share one section and one
            // footer that says how they interact. `AudioPlayerService`'s chapter tick runs the
            // book's resolved trims (`SettingsStore.resolvedChapterSkip`: its own override, else
            // these pickers) first, and title matching only when that resolves to Off.
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $autoSkipIntroOutro) {
                        settingRow("forward.end.fill", "Auto-skip intro & outro")
                    }
                    SettingsCaption(text: "Skips chapters titled like credits.",
                                    topic: "Auto-skip intro & outro",
                                    detail: "Skips chapters that look like publisher intros and outros, such as \u{201C}Opening Credits\u{201D}, \u{201C}Also by this author\u{201D} or copyright pages. Title matching isn\u{2019}t perfect, so check it on a few of your books before leaving it on.")
                }
                .settingsRowAnchor(SettingsRow.autoSkipIntroOutro)

                VStack(alignment: .leading, spacing: 4) {
                    SettingsControlRow(icon: "arrow.right.to.line", title: "Skip at Chapter Start") {
                        Picker("Skip at Chapter Start", selection: $chapterSkipStart) {
                            ForEach(ChapterSkip.options, id: \.self) { secs in
                                Text(ChapterSkip.label(secs)).tag(secs)
                            }
                        }
                        .labelsHidden()
                    }
                    SettingsControlRow(icon: "arrow.right.to.line.compact", title: "Skip at Chapter End") {
                        Picker("Skip at Chapter End", selection: $chapterSkipEnd) {
                            ForEach(ChapterSkip.options, id: \.self) { secs in
                                Text(ChapterSkip.label(secs)).tag(secs)
                            }
                        }
                        .labelsHidden()
                    }
                    SettingsCaption(text: "Trims every chapter. Books can override this from the player\u{2019}s \u{22EF} menu.",
                                    topic: "Chapter trims",
                                    detail: "Jumps forward this many seconds when a chapter starts, and moves on to the next chapter this many seconds before one ends. Choosing a chapter, scrubbing or using next and previous chapter never triggers it.")
                }
                .settingsRowAnchor(SettingsRow.chapterSkip)
            } header: {
                RetroSectionHeader(title: "Skipping")
            } footer: {
                Typo.supporting(Text("A book with chapter trims, set here or from the player\u{2019}s \u{22EF} menu, uses them instead of title matching. Title matching applies only to books whose trims are Off."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)

            Section {
                Toggle(isOn: $autoplayNext) {
                    settingRow("text.line.first.and.arrowtriangle.forward", "Autoplay next in queue")
                }
                .settingsRowAnchor(SettingsRow.autoplayNext)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $autoContinueSeries) {
                        settingRow("books.vertical", "Auto-continue series")
                    }
                    SettingsCaption(text: "Adds the next book in the series.",
                                    topic: "Auto-continue series",
                                    detail: "When Up Next is empty as a book finishes, ShelfHead adds the next unfinished book in that series. It never skips past that one book.")
                }
                .settingsRowAnchor(SettingsRow.autoContinueSeries)
            } header: {
                RetroSectionHeader(title: "Up Next")
            }
            .listRowBackground(Color.shelfCard)

            // Batch 499 (REVIEW 2026-11-11 F18): opt-in, off by default.
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $autoResumeOnCarPlay) {
                        settingRow("car", "Resume when CarPlay connects")
                    }
                    SettingsCaption(text: "Off by default. Picks up your current book.",
                                    topic: "Resume when CarPlay connects",
                                    detail: "When your phone connects to CarPlay, ShelfHead resumes the book you were last listening to. It never starts a finished book, never interrupts something already playing, and leaves a mixtape or Listen Together session alone.")
                }
                .settingsRowAnchor(SettingsRow.carPlayAutoResume)
            } header: {
                RetroSectionHeader(title: "CarPlay")
            }
            .listRowBackground(Color.shelfCard)

            Section {
                Toggle(isOn: $keepScreenAwake) {
                    settingRow("sun.max.fill", "Keep screen awake while playing")
                }
                .settingsRowAnchor(SettingsRow.keepScreenAwake)

                Toggle(isOn: $hapticsEnabled) {
                    settingRow("hand.tap.fill", "Haptic feedback")
                }
                .settingsRowAnchor(SettingsRow.haptics)

                // Batch 505 (scan 2026-12-11 S3): the tick goes through `Haptics.impact`, which
                // returns early while Haptic feedback is off, so the switch does nothing then.
                // Disabled and explained, the same pattern as Downloads' charging-only switch.
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $chapterHaptics) {
                        settingRow("book.pages", "Haptic tick on chapter change")
                    }
                    .disabled(!hapticsEnabled)
                    if !hapticsEnabled {
                        SettingsCaption(text: "Needs Haptic feedback.")
                    }
                }
            } header: {
                RetroSectionHeader(title: "While Playing")
            }
            .listRowBackground(Color.shelfCard)

            // Batch 505 (scan 2026-12-11 S3): moved out of the Playback group into its own data
            // section, with a pointer to the downloads switch it is easily confused with. Same key.
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $allowCellularStreaming) {
                        settingRow("antenna.radiowaves.left.and.right", "Stream on cellular")
                    }
                    SettingsCaption(text: "Downloads have their own switch: Download on Wi-Fi only, in Settings \u{203A} Downloads.")
                }
                .settingsRowAnchor(SettingsRow.cellularStreaming)
            } header: {
                RetroSectionHeader(title: "Cellular Data")
            }
            .listRowBackground(Color.shelfCard)

            // Batch 505 (scan 2026-12-11 S4): the daily goal was only changeable from the Stats
            // hero's menu. Same stored setting and the same choices (`DailyListeningGoal`).
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    SettingsControlRow(icon: "target", title: "Daily goal") {
                        Picker("Daily goal", selection: $dailyGoalMinutes) {
                            ForEach(DailyListeningGoal.choices(current: dailyGoalMinutes), id: \.self) { minutes in
                                Text(verbatim: DailyListeningGoal.valueLabel(minutes)).tag(minutes)
                            }
                        }
                        .labelsHidden()
                    }
                    SettingsCaption(text: "The ring on the Stats tab.")
                }
                .settingsRowAnchor(SettingsRow.dailyGoal)
            } header: {
                RetroSectionHeader(title: "Listening Goal")
            }
            .listRowBackground(Color.shelfCard)
        }
        // Moved here from the container page's `.onChange` calls — this is the only
        // section that owns the skip-interval `@AppStorage` keys, so refreshing
        // `AudioPlayerService`'s cached intervals belongs with them, not on a container
        // view that no longer needs to know these keys exist.
        .onChange(of: skipForwardInterval) { _, _ in
            AudioPlayerService.shared.refreshSkipIntervals()
        }
        .onChange(of: skipBackwardInterval) { _, _ in
            AudioPlayerService.shared.refreshSkipIntervals()
        }
    }
}

/// Critique 2026-10-06 (distill): the "System & Privacy" page — what ShelfHead shares
/// with the rest of the system. Spotlight, Classic Lock Screen and iCloud position sync
/// moved here out of the Playback group; the daily listening reminder moved in from
/// Settings > Downloads. App Lock and the stream-token setting stay on Account &
/// Security (that page is owned elsewhere), linked from here rather than moved.
/// Bindings, keys and side effects are unchanged from their old homes.
struct SystemPrivacySettingsSection: View {
    var bottomInset: CGFloat = 0

    @AppStorage(SettingsKeys.spotlightIndexing) private var spotlightIndexing = true
    @AppStorage(SettingsKeys.liveActivities) private var liveActivities = true
    /// Batch 327. The default comes from `NowPlayingSessionRules.defaultPrefersClassic`
    /// rather than a literal so this and `SettingsStore.registerDefaults()` can't
    /// disagree about the shipping default — that constant is the one place it lives.
    @AppStorage(SettingsKeys.classicNowPlaying) private var classicNowPlaying = NowPlayingSessionRules.defaultPrefersClassic
    @AppStorage(SettingsKeys.cloudPositionSync) private var cloudPositionSync = false
    @AppStorage(SettingsKeys.dailyReminder) private var dailyReminder = false
    @AppStorage(SettingsKeys.dailyReminderHour) private var reminderHour = 19
    @AppStorage(SettingsKeys.dailyReminderMinute) private var reminderMinute = 0
    // Batch 495 (REVIEW 2026-11-11 Y1): every notification switch lives in this section now.
    @AppStorage(SettingsKeys.notifyDownloadComplete) private var notifyDownloadComplete = false
    @AppStorage(SettingsKeys.releaseReminderNotifications) private var releaseReminders = true
    @AppStorage(SettingsKeys.householdRecommendationNotifications) private var householdNotifications = true

    /// L3 (REVIEW_2026-08-20_UI_SECURITY.md): a denied notification permission used to
    /// snap the reminder toggle back off with no explanation. Moved here with the toggle.
    @State private var showNotificationsDeniedAlert = false
    /// Batch 495: turning iCloud position sync off asks whether to delete what is already there.
    @State private var showCloudDeleteDialog = false

    /// Bridges the stored hour/minute to a DatePicker Date, rescheduling on change.
    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: reminderHour, minute: reminderMinute, second: 0, of: Date()) ?? Date()
            },
            set: { newDate in
                let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                reminderHour = c.hour ?? 19
                reminderMinute = c.minute ?? 0
                if dailyReminder {
                    NotificationManager.scheduleDailyReminder(hour: reminderHour, minute: reminderMinute)
                }
            }
        )
    }

    /// Batch 495 (Y1): the L3 pattern shared by the notification switches — ask for permission
    /// when one is turned on; if it's refused, turn the switch back off and explain why.
    private func requestPermissionOrRevert(_ revert: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            if !(await NotificationManager.requestAuthorization()) {
                revert()
                showNotificationsDeniedAlert = true
            }
        }
    }

    var body: some View {
        Group {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $spotlightIndexing) {
                        settingRow("magnifyingglass", "Show books in Spotlight")
                    }
                    .onChange(of: spotlightIndexing) { _, on in
                        // Turning off removes indexed books immediately; turning on lets
                        // the next library load re-index (indexing is gated by this flag).
                        if !on { SpotlightIndexer.removeAll() }
                    }
                    SettingsCaption(text: "Titles and authors only.",
                                    topic: "Spotlight",
                                    detail: "Lets you find a book from iPhone search without opening ShelfHead first. Only titles and authors are indexed, never listening history or account details.")
                }
                .settingsRowAnchor(SettingsRow.spotlight)

                SiriStatusRow()
                    .settingsRowAnchor(SettingsRow.siri)

                // Batch 406: HIG "Live Activities" — let people turn them off in the app.
                // Off ends a running sleep-timer or downloads activity straight away.
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $liveActivities) {
                        settingRow("platter.filled.top.iphone", "Live Activities")
                    }
                    .onChange(of: liveActivities) { _, _ in
                        LiveActivityController.shared.refresh()
                    }
                    SettingsCaption(text: "Sleep timer and downloads on the Lock Screen.",
                                    topic: "Live Activities",
                                    detail: "Shows the sleep timer counting down and download progress on the Lock Screen and in the Dynamic Island.")
                }
                .settingsRowAnchor(SettingsRow.liveActivities)

                // Batch 327: iOS 27 only, because below it there is no choice to make —
                // the classic `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter` path is
                // the only one that exists, and a toggle that can't change anything is
                // worse than no toggle. Deliberately not wired to anything live: the two
                // backends are mutually exclusive for the whole launch (see
                // `NowPlayingSessionBridge.backend`), so this only takes effect on the
                // next cold start, which the caption says outright.
                if #available(iOS 27, *) {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $classicNowPlaying) {
                            settingRow("lock.rectangle", "Classic Lock Screen controls")
                        }
                        SettingsCaption(text: "Takes effect next time ShelfHead opens.",
                                        topic: "Classic Lock Screen controls",
                                        detail: "Uses the pre\u{2011}iOS 27 Now Playing system for the Lock Screen, Control Centre and CarPlay.")
                    }
                    .settingsRowAnchor(SettingsRow.classicNowPlaying)
                }

                VStack(alignment: .leading, spacing: 4) {
                    // Critique 2026-10-06 (harden): no availability gate — the obvious
                    // check, `FileManager.ubiquityIdentityToken`, reports the iCloud Drive
                    // Documents identity (Apple docs), which key-value storage doesn't need,
                    // so it would disable this for users who only turned iCloud Drive off.
                    Toggle(isOn: $cloudPositionSync) {
                        settingRow("icloud", "Sync positions with iCloud")
                    }
                    .onChange(of: cloudPositionSync) { _, on in
                        // Batch 495: off stops new writes; what is already in iCloud stays
                        // unless the listener chooses to delete it here.
                        if !on { showCloudDeleteDialog = true }
                    }
                    .tint(Color.shelfAmberText) // keeps the switch amber under systemChromeTint() below
                    .confirmationDialog(String(localized: "Delete Positions from iCloud?",
                                               comment: "Confirmation title after turning off iCloud position sync"),
                                        isPresented: $showCloudDeleteDialog, titleVisibility: .visible) {
                        Button(String(localized: "Delete Positions from iCloud",
                                      comment: "Destructive button: remove saved book positions from iCloud"),
                               role: .destructive) {
                            CloudPositionStore.shared.deleteAllFromCloud()
                        }
                        Button(String(localized: "Keep in iCloud",
                                      comment: "Button: leave saved book positions in iCloud"),
                               role: .cancel) {}
                    } message: {
                        Text(String(localized: "Deleting removes your saved positions from iCloud on your other devices too.",
                                    comment: "Message under the Delete Positions from iCloud confirmation"))
                    }
                    .systemChromeTint()
                    SettingsCaption(text: "A backup for when your server is down.",
                                    topic: "iCloud position sync",
                                    detail: "Keeps your last position for each book in iCloud, so you can pick up where you left off when your server can\u{2019}t be reached.")
                }
                .settingsRowAnchor(SettingsRow.iCloudPositions)
            } header: {
                RetroSectionHeader(title: "System")
            }
            .listRowBackground(Color.shelfCard)

            Section {
                Toggle(isOn: $dailyReminder) {
                    settingRow("bell.badge.fill", "Daily listening reminder")
                }
                .onChange(of: dailyReminder) { _, on in
                    if on {
                        Task {
                            if await NotificationManager.requestAuthorization() {
                                NotificationManager.scheduleDailyReminder(hour: reminderHour, minute: reminderMinute)
                            } else {
                                // L3: was a silent revert — explained now via the alert
                                // below instead of the toggle just snapping back off.
                                dailyReminder = false
                                showNotificationsDeniedAlert = true
                            }
                        }
                    } else {
                        NotificationManager.cancelDailyReminder()
                    }
                }
                .settingsRowAnchor(SettingsRow.dailyReminder)

                if dailyReminder {
                    DatePicker(selection: reminderTimeBinding, displayedComponents: .hourAndMinute) {
                        settingRow("clock", "Reminder time")
                    }
                }

                // Batch 495 (REVIEW 2026-11-11 Y1): moved here from Settings › Downloads so this
                // is the one list of notification switches. Same key, same permission handling.
                Toggle(isOn: $notifyDownloadComplete) {
                    settingRow("bell.badge", "Notify when downloads finish")
                }
                .onChange(of: notifyDownloadComplete) { _, on in
                    if on { requestPermissionOrRevert { notifyDownloadComplete = false } }
                }
                .settingsRowAnchor(SettingsRow.notifyDownloadComplete)

                // Batch 495 (Y1): Release Radar reminders are scheduled one book at a time from
                // Release Radar; this switch silences them all. Off cancels the pending ones.
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $releaseReminders) {
                        settingRow("calendar.badge.clock", "Release-day reminders")
                    }
                    .onChange(of: releaseReminders) { _, on in
                        if on {
                            requestPermissionOrRevert { releaseReminders = false }
                        } else {
                            Task { await NotificationManager.cancelAllReleaseReminders() }
                        }
                    }
                    SettingsCaption(text: "For books you asked Release Radar to remind you about.")
                }
                .settingsRowAnchor(SettingsRow.releaseReminders)

                // Batch 495 (Y1): the Household recommendation notification had no switch.
                if HouseholdStore.shared.isSocialAvailable {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $householdNotifications) {
                            settingRow("person.2", "Household recommendations")
                        }
                        .onChange(of: householdNotifications) { _, on in
                            if on { requestPermissionOrRevert { householdNotifications = false } }
                        }
                        SettingsCaption(text: "When someone in your household recommends a book to you.")
                    }
                    .settingsRowAnchor(SettingsRow.householdNotifications)
                }
            } header: {
                RetroSectionHeader(title: "Notifications")
            }
            .listRowBackground(Color.shelfCard)
            .shelfAnimation(.default, value: dailyReminder)
            .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
            .alert("Notifications Are Off", isPresented: $showNotificationsDeniedAlert) {
                Button("Open Settings") {
                    // HIG audit 2026-09-17 L4: land directly on the app's Notifications page.
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Notifications are off for ShelfHead. Turn them on in Settings to use this.")
            }
            .systemChromeTint()

            Section {
                // Critique 2026-10-06 (distill): App Lock and the stream-token setting live
                // on Account & Security; a link here so someone looking under privacy
                // finds them, without two copies of the same toggles.
                NavigationLink {
                    AccountSecuritySettingsView(bottomInset: bottomInset)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        settingRow("lock.shield", "App Lock & sign-in security")
                        Typo.supporting(Text("In Account & Security"))
                            .foregroundStyle(Color.shelfMuted)
                            .padding(.leading, 32)
                    }
                    .accessibilityElement(children: .combine)
                }
                .settingsRowAnchor(SettingsRow.securityLink)
            } header: {
                RetroSectionHeader(title: "Privacy")
            }
            .listRowBackground(Color.shelfCard)
        }
    }
}

/// Batch 492 (REVIEW 2026-11-11 N2): Export/Import Settings, moved here from Account & Security. The
/// behaviour is unchanged: preferences only, never credentials (see `SettingsExport`).
struct SettingsBackupSection: View {
    @State private var exportPayload: SharePayload?
    @State private var showImportPicker = false
    @State private var importError: String?
    @State private var importResultMessage: String?

    var body: some View {
        Section {
            Button {
                let file = SettingsExport.snapshot(
                    appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                exportPayload = SettingsExport.writeExportFile(file).map { SharePayload(url: $0) }
            } label: {
                settingRow("slider.horizontal.3", "Export Settings")
            }
            .settingsRowAnchor(SettingsRow.exportSettings)

            Button {
                showImportPicker = true
            } label: {
                settingRow("square.and.arrow.down.on.square", "Import Settings")
            }
        } header: {
            RetroSectionHeader(title: "Export & Import Settings")
        } footer: {
            Typo.supporting(Text("Carries your app preferences (playback, downloads, appearance, favourites) to another device, without any credentials."))
                .foregroundStyle(Color.shelfMuted)
        }
        .listRowBackground(Color.shelfCard)
        .sheet(item: $exportPayload) { payload in
            ActivityView(items: [payload.url])
        }
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.json]) { result in
            handleImport(result)
        }
        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
        .alert("Import Failed", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .systemChromeTint()
        .tint(Color.shelfAmberText) // CO-7
        .alert("Import Settings", isPresented: Binding(
            get: { importResultMessage != nil }, set: { if !$0 { importResultMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importResultMessage ?? "")
        }
        .systemChromeTint()
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let file = SettingsExport.parseImportFile(at: url) else {
                importError = String(localized: "That file isn\u{2019}t a ShelfHead settings export.")
                return
            }
            let applied = SettingsExport.apply(file)
            // Review 7 Low (reminder): the toggle's onChange only fires from the UI, so an
            // imported "on" was never scheduled. Ask permission and schedule; off if denied.
            if UserDefaults.standard.bool(forKey: SettingsKeys.dailyReminder) {
                Task {
                    let d = UserDefaults.standard
                    if await NotificationManager.requestAuthorization() {
                        let hour = d.object(forKey: SettingsKeys.dailyReminderHour) as? Int ?? 19
                        let minute = d.object(forKey: SettingsKeys.dailyReminderMinute) as? Int ?? 0
                        NotificationManager.scheduleDailyReminder(hour: hour, minute: minute)
                    } else {
                        d.set(false, forKey: SettingsKeys.dailyReminder)
                    }
                }
            }
            // ThemeStore's `appearanceRaw`/`accentHex` only re-derive their cached
            // colors on their own `didSet` — `apply` writes UserDefaults directly, so
            // re-assign them here from the imported values to pick up immediately.
            if let appearance = file.settings[SettingsKeys.appearance], case .string(let raw) = appearance {
                ThemeStore.shared.appearanceRaw = raw
            }
            if let accent = file.settings[SettingsKeys.accentColor], case .string(let hex) = accent {
                ThemeStore.shared.accentHex = hex
            }
            FavoritesStore.shared.reload()
            importResultMessage = applied == 0
                ? String(localized: "That file doesn\u{2019}t contain any settings this version of ShelfHead can import.")
                : (applied == 1
                    ? String(localized: "Imported 1 setting. Appearance and favourites update immediately; some playback settings apply the next time you play.")
                    : String(localized: "Imported \(applied) settings. Appearance and favourites update immediately; some playback settings apply the next time you play.", comment: "%lld is the number of settings imported."))
        case .failure(let error):
            // Polish pass (ST-5): friendly sentence; raw error goes to the log.
            ShelfLog.error(.servers, "Couldn't read the settings import file: \(error.localizedDescription)")
            importError = String(localized: "Couldn\u{2019}t open that file. Choose a ShelfHead export and try again.")
        }
    }
}

/// Batch 406 (user request, after the CarPlay Siri fix): Siri only routes "play <book>" to
/// ShelfHead once the user has allowed it (Apple, "Requesting Authorization to Use Siri"),
/// and a "Don't Allow" was otherwise a dead end — the in-app ask never comes back. This
/// row shows the current answer and offers the one action that can change it: ask (not
/// yet asked) or open ShelfHead's page in the Settings app (turned off). Restricted means
/// Screen Time or device management, which the user can't fix from here, so no button.
struct SiriAccess {
    enum Action: Equatable { case request, openSettings, none }

    let status: LocalizedStringResource
    let action: Action
    let caption: LocalizedStringResource

    init(_ authorization: INSiriAuthorizationStatus) {
        switch authorization {
        case .authorized:
            status = "On"
            action = .none
            caption = "Ask Siri to play a book, including from CarPlay."
        case .denied:
            status = "Off"
            action = .openSettings
            caption = "Turn on Siri for ShelfHead in the Settings app to ask Siri to play a book."
        case .restricted:
            status = "Restricted"
            action = .none
            caption = "Siri is restricted on this iPhone by Screen Time or device management."
        case .notDetermined:
            status = "Not set up"
            action = .request
            caption = "Ask Siri to play a book, including from CarPlay."
        @unknown default:
            status = "Unknown"
            action = .openSettings
            caption = "Check Siri for ShelfHead in the Settings app."
        }
    }
}

private struct SiriStatusRow: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization = INPreferences.siriAuthorizationStatus()

    var body: some View {
        let access = SiriAccess(authorization)
        VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
            SettingsControlRow(icon: "mic", title: "Siri") {
                switch access.action {
                case .request:
                    Button("Turn On") {
                        INPreferences.requestSiriAuthorization { status in
                            Task { @MainActor in authorization = status }
                        }
                    }
                case .openSettings:
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                case .none:
                    Text(access.status)
                        .foregroundStyle(Color.shelfMuted)
                }
            }
            SettingsCaption(text: access.caption)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(access.status))
        // Coming back from the Settings app is the moment the answer can have changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { authorization = INPreferences.siriAuthorizationStatus() }
        }
        // Batch 499 (REVIEW 2026-11-11 F19): opens this app's page in the Shortcuts app.
        // `ShortcutsLink` (AppIntents, iOS 16+), outside the combined element above so it stays
        // its own control for VoiceOver.
        ShortcutsLink()
        }
    }
}
