import Foundation

/// Which Settings page a search entry deep-links into. `SettingsView`'s search box
/// matches against `SettingsSearchIndex.entries` and routes the tapped result straight
/// to the page it lives on, without the user needing to know (or remember, across this
/// screen's 6+ past reorganizations) which page a given toggle ended up on.
///
/// Critique 2026-10-06 (distill): "Playback & Appearance" (~30 controls on one page) is
/// split into Playback, Sleep Timer, Sound, Appearance and System & Privacy, each its own
/// page from the Settings root. Recent Changes moved out of Diagnostics to the root.
enum SettingsPage: Hashable, CaseIterable {
    // T7 (REVIEW_2026-09-04_UI.md): `downloadsNotifications` and `downloadsStorage` used
    // to be two distinct pages; Batch 266 merged them into one `DownloadsSettingsView`.
    case account, playback, sleepTimer, sound, appearance, systemPrivacy, downloads, diagnostics
    /// The undo log (`PlaybackHistoryView`). Lands on the page; it has no anchored rows.
    case recentChanges
    /// Stage 6 (REDESIGN_PROPOSAL_2026-08-26.md §7d, §10): the destination for
    /// features that don't live on a Settings page at all (captions, X-Ray, widgets,
    /// Control Centre live in the Player or around iOS) — `FeaturesTipsView`
    /// explains each of them in plain language, so a search for one of these
    /// deep-links there instead of to a toggle that doesn't exist. Batch 511: only the
    /// features nothing else explains are listed now.
    case featuresTips
    /// Batch 422: on-device book transcripts (`TranscriptsSettingsView`).
    case transcripts
    /// Batch 443: Hardcover sync and Goodreads/StoryGraph CSV (`ReadingSitesView`).
    case readingSites
    /// Batch 453: a CloudKit-shared household for recommendations and book clubs (`HouseholdSettingsView`).
    case household
    /// Batch 492 (REVIEW 2026-11-11 N2): Server backups, Library Doctor and Upload, moved out of
    /// Account & Security (`ServerToolsSettingsSection`).
    case serverTools
    /// Batch 492 (N2): child accounts and the profile picker, moved out of Household (`KidsSettingsView`).
    case kids
    /// Batch 492 (N1/N2): the opt-in Audible release check, moved out of System & Privacy.
    case releaseRadar
    /// Batch 496 (REVIEW 2026-11-11 W13): what the Watch does and whether this account is
    /// set up on it (`AppleWatchSettingsSection`). On the root only with a Watch paired.
    case appleWatch
    /// Batch 511: Reading Sites and Release Radar on one page, two titled sections. Both look
    /// books up in a third-party catalogue (Hardcover/Goodreads/StoryGraph, Audible).
    /// `.readingSites` and `.releaseRadar` stay as entry points into it (Home's Release Radar
    /// row, More Features): each opens this page at its own section.
    case services
    /// Batch 511: the optional features not set up yet (Household, Kids & Profiles, Reading
    /// Sites, Release Radar), each with a line saying what it does. Each takes its own root
    /// row once set up (`SettingsSetupState`).
    case moreFeatures
    /// Batch 511: Recent Changes, Diagnostics and the two feedback rows, moved off the root
    /// list into About › Support.
    case support

    /// Critique 2026-10-06 (clarify): the destination page's own navigation title, shown as
    /// each search result's subtitle so a result says where it leads before it's tapped.
    var title: String {
        switch self {
        case .account: return String(localized: "Account & Security")
        case .playback: return String(localized: "Playback")
        case .sleepTimer: return String(localized: "Sleep Timer")
        case .sound: return String(localized: "Sound")
        case .appearance: return String(localized: "Appearance")
        case .systemPrivacy: return String(localized: "System & Privacy")
        case .downloads: return String(localized: "Downloads")
        case .diagnostics: return String(localized: "Diagnostics")
        case .recentChanges: return String(localized: "Recent Changes")
        case .featuresTips: return String(localized: "Features & Tips")
        case .transcripts: return String(localized: "Transcripts", comment: "Settings page title: on-device speech-to-text transcripts of audiobooks")
        case .readingSites: return String(localized: "Reading Sites", comment: "Settings page title: Hardcover sync and Goodreads/StoryGraph import and export")
        case .household: return String(localized: "Household", comment: "Settings page title: family or friends sharing recommendations and book clubs over iCloud")
        case .serverTools: return String(localized: "Server Tools", comment: "Settings page title: server backups, Library Doctor and Upload")
        case .kids: return String(localized: "Kids & Profiles", comment: "Settings page title: child accounts and the profile picker")
        case .releaseRadar: return String(localized: "Release Radar", comment: "Settings page title: opt-in check for upcoming books in your series")
        case .appleWatch: return String(localized: "Apple Watch", comment: "Settings page title: the ShelfHead Watch app, what it can do and whether it is signed in")
        case .services: return String(localized: "Services", comment: "Settings page title: Reading Sites (Hardcover, Goodreads, StoryGraph) and Release Radar (Audible's public catalogue)")
        case .moreFeatures: return String(localized: "More Features", comment: "Settings page title: optional features that aren't set up yet (Household, Kids, Reading Sites, Release Radar)")
        case .support: return String(localized: "Support", comment: "Settings page title: Recent Changes, Diagnostics and sending feedback")
        }
    }

    /// Batch 511: a section of the Services page rather than a page of its own. Kept as cases
    /// so existing callers (Home's Customise list pushes `.releaseRadar`) still land there.
    var isServicesEntryPoint: Bool {
        self == .readingSites || self == .releaseRadar
    }

    /// Whether ShelfHead's own Settings code can scroll this page to a row. Recent
    /// Changes is owned elsewhere: a result there lands on the page.
    var supportsRowAnchors: Bool {
        switch self {
        case .recentChanges: return false
        default: return true
        }
    }
}

/// Critique 2026-10-06 (clarify): stable row ids shared by the search index and the
/// pages' `.settingsRowAnchor(_:)` calls, so a search result scrolls to the row it names
/// rather than landing at the top of the page. One constant per anchored row, so the two
/// sides can't drift apart through a typo.
enum SettingsRow {
    // Account & Security
    static let servers = "account.servers"
    static let customHeaders = "account.customHeaders"
    static let staySignedIn = "account.staySignedIn"
    static let streamToken = "account.streamToken"
    static let importExport = "account.importExport"
    static let signOut = "account.signOut"
    static let removeAllServers = "account.removeAllServers"
    static let appLock = "account.appLock"
    static let activeSessions = "account.activeSessions"

    // Playback
    static let listeningProfile = "playback.listeningProfile"
    static let defaultSpeed = "playback.defaultSpeed"
    static let skipIntervals = "playback.skipIntervals"
    static let smartRewind = "playback.smartRewind"
    static let autoSkipIntroOutro = "playback.autoSkipIntroOutro"
    static let chapterSkip = "playback.chapterSkip"
    static let cellularStreaming = "playback.cellularStreaming"
    static let autoplayNext = "playback.autoplayNext"
    static let autoContinueSeries = "playback.autoContinueSeries"
    // Batch 499 (REVIEW 2026-11-11 F18)
    static let carPlayAutoResume = "playback.carPlayAutoResume"
    static let keepScreenAwake = "playback.keepScreenAwake"
    static let haptics = "playback.haptics"

    // Sleep Timer
    static let sleepFadeOut = "sleep.fadeOut"
    static let smartSleepTimer = "sleep.smart"
    static let scheduledSleepTimer = "sleep.scheduled"
    static let controlCenterTimer = "sleep.controlCenter"
    static let shakeGesture = "sleep.shake"

    // Sound
    static let volumeBoost = "sound.volumeBoost"
    // Phase 2 (Batches 436–442)
    static let ambientSound = "sound.ambient"
    // Batch 511: both are sections of the Services page now (were `releaseRadar.root` and
    // `readingSites.hardcover`, each on a page of its own).
    static let releaseRadar = "services.releaseRadar"
    static let libraryDoctor = "serverTools.libraryDoctor"
    static let dialogue = "sound.dialogue"
    static let upload = "serverTools.upload"
    static let spatialAudio = "sound.spatial"
    static let readingSites = "services.readingSites"

    // Transcripts
    static let transcriptsEnabled = "transcripts.enabled"
    static let transcribeWhileCharging = "transcripts.charging"
    static let transcriptLanguage = "transcripts.language"
    static let transcriptStorage = "transcripts.storage"
    // Batch 433
    static let recapSpokenLinks = "transcripts.recapLinks"
    static let recapAutoPlay = "transcripts.recapAutoPlay"
    // Batch 490 (REVIEW 2026-11-11 N3)
    static let transcriptTranslation = "transcripts.translation"

    // Appearance
    static let theme = "appearance.theme"
    static let deckSkin = "appearance.deckSkin"
    static let household = "household.root"
    static let householdSharing = "household.sharing"
    static let kids = "kids.root"
    static let accentColour = "appearance.accent"

    // System & Privacy
    static let spotlight = "system.spotlight"
    static let siri = "system.siri"
    static let liveActivities = "system.liveActivities"
    static let classicNowPlaying = "system.classicNowPlaying"
    static let iCloudPositions = "system.iCloudPositions"
    static let dailyReminder = "system.dailyReminder"
    // Batch 495 (REVIEW 2026-11-11 Y1): System & Privacy › Notifications holds every notification switch.
    static let notifyDownloadComplete = "system.notifyDownloadComplete"
    static let releaseReminders = "system.releaseReminders"
    static let householdNotifications = "system.householdNotifications"
    static let securityLink = "system.securityLink"
    // Batch 492 (N2): Export/Import Settings moved here from Account & Security.
    static let exportSettings = "system.exportSettings"

    // Downloads (Settings > Downloads)
    static let downloadedBooksLink = "downloads.downloadedBooks"
    static let autoDownload = "downloads.autoDownload"
    static let wifiOnly = "downloads.wifiOnly"
    static let autoDeleteFinished = "downloads.autoDelete"
    static let imageCache = "downloads.imageCache"
    // Batch 490 (REVIEW 2026-11-11 N3)
    static let chargingOnly = "downloads.chargingOnly"
    // Batch 495 (REVIEW 2026-11-11 D6): the series turned on for auto-download.
    static let seriesAutoDownload = "downloads.seriesAutoDownload"
    static let storage = "downloads.storage"
    // Batch 499 (REVIEW 2026-11-11 F21)
    static let storageCap = "downloads.storageCap"

    // Diagnostics
    static let syncStatus = "diagnostics.sync"
    static let serverDiagnostics = "diagnostics.server"
    static let serverBackups = "serverTools.backups"
    static let downloadHealth = "diagnostics.downloadHealth"

    // Features & Tips
    // Batch 511: shortened to the features nothing else explains. Dropped (a tip, a visible
    // setting or a labelled row already covers them): B-Side, Cassette view, Fine scrubbing,
    // Driving Mode, shake to extend, Quote clips and Mixtapes, Cassette Wall, Listening
    // Passport, Daily listening goal, Deck skins, Live Activities, Household, Year in Review.
    static let featureWidget = "features.widget"
    static let featureWatch = "features.watch"
    // Batch 490 (REVIEW 2026-11-11 N3): the features Features & Tips gained.
    static let featureTranscriptSearch = "features.transcriptSearch"
    static let featureCaptions = "features.captions"
    static let featureRecaps = "features.recaps"
    static let featureXRay = "features.xRay"
    static let featureAskTheBook = "features.askTheBook"
    static let featureReadAlong = "features.readAlong"
    static let featureControls = "features.controls"
    static let featureSiri = "features.siri"
    // Batch 493 (REVIEW 2026-11-11 N3): auto-chapters, the last Phase 1 feature without a row.
    static let featureAutoChapters = "features.autoChapters"

    // More Features (Batch 511): the first row of its list.
    static let moreFeatures = "moreFeatures.list"

    // Support (Batch 511): the feedback rows, moved here from About.
    static let feedbackReport = "support.feedbackReport"
    static let sendFeedback = "support.sendFeedback"

    // Apple Watch (Batch 496, REVIEW 2026-11-11 W13)
    static let watchStatus = "appleWatch.status"
    static let watchCapabilities = "appleWatch.capabilities"
}

/// One row per setting a user might search for, across all pages. Deliberately flat
/// and hand-maintained rather than generated — the value of search here is mapping the
/// words a person actually thinks in ("EQ", "sleep", "wifi") onto wherever the setting
/// actually landed, not reflecting over `@AppStorage` property names (several settings
/// are known by more than one name).
struct SettingsSearchEntry: Equatable, Identifiable {
    /// Critique 2026-10-06 (clarify): when a row is only on screen in some states, the
    /// index leaves it out in the others rather than offering a result that leads nowhere.
    enum Condition: Equatable {
        case always
        /// "Remove All Servers from This Device" only shows with more than one saved
        /// server (`AccountSecuritySettingsView`).
        case multipleSavedServers
        /// Batch 490 (REVIEW 2026-11-11 N3): rows `AccountSecuritySettingsView` only shows
        /// when the signed-in user may upload (Upload) or update the library (Library Doctor).
        case canUpload
        case canUpdateLibrary
        /// Batch 492 (N2): Server backups is admin-only (`ServerToolsSettingsSection`).
        case isAdmin
        /// The Sharing section of `HouseholdSettingsView` only shows inside a household.
        case inHousehold
        /// `TranscriptsSettingsView` hides everything but its first row below iOS 26.
        case transcriptsSupported
        /// Batch 496 (W13): Settings › Apple Watch is only on the root with a Watch paired.
        case watchPaired
        /// Batch 511: More Features only has rows while something is still to set up.
        case moreFeaturesListed
    }

    /// Batch 490 (REVIEW 2026-11-11 N3): the live state the conditions read. Every flag
    /// defaults to "shown", so a caller that only knows the server count (and the older
    /// tests) sees the same index as before.
    struct LiveState: Equatable {
        var savedServerCount: Int = 1
        var canUpload: Bool = true
        var canUpdateLibrary: Bool = true
        var isAdmin: Bool = true
        var isInHousehold: Bool = true
        var transcriptsSupported: Bool = true
        var hasPairedWatch: Bool = true
        /// Batch 511: at least one optional feature isn't set up, so More Features lists it.
        var hasMoreFeatures: Bool = true
    }

    let title: String
    let keywords: [String]
    /// Localized synonyms (parsed from one comma-separated, translatable string), matched
    /// in addition to `keywords` so a user typing in their own language finds the row.
    let localizedKeywords: [String]
    let page: SettingsPage
    /// The anchored row on `page` (a `SettingsRow` constant), or nil to land on the page.
    var row: String? = nil
    var condition: Condition = .always

    init(title: String, keywords: [String], localizedKeywords: String = "", page: SettingsPage,
         row: String? = nil, condition: Condition = .always) {
        self.title = title
        self.keywords = keywords
        self.localizedKeywords = Self.parseKeywordList(localizedKeywords)
        self.page = page
        self.row = row
        self.condition = condition
    }

    /// Splits a translated keyword string on ",", full-width "，" and "、", trimming
    /// whitespace, lowercasing and dropping empties.
    static func parseKeywordList(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Stable list identity: the row id where there is one, else the title (titles are
    /// unique — pinned by `SettingsSearchIndexTests.testNoDuplicateTitles`).
    var id: String { row.map { "\($0)#\(title)" } ?? "title#\(title)" }

    /// Whether this entry's row is on screen for the given live state.
    func isVisible(savedServerCount: Int) -> Bool {
        isVisible(in: LiveState(savedServerCount: savedServerCount))
    }

    /// Batch 490 (REVIEW 2026-11-11 N3): every condition, not only the server count.
    func isVisible(in state: LiveState) -> Bool {
        switch condition {
        case .always: return true
        case .multipleSavedServers: return state.savedServerCount > 1
        case .canUpload: return state.canUpload
        case .canUpdateLibrary: return state.canUpdateLibrary
        case .isAdmin: return state.isAdmin
        case .inHousehold: return state.isInHousehold
        case .transcriptsSupported: return state.transcriptsSupported
        case .watchPaired: return state.hasPairedWatch
        case .moreFeaturesListed: return state.hasMoreFeatures
        }
    }
}

/// UI-12 (REVIEW_2026-08-12.md, "Split SettingsView.swift into Views/Settings/"):
/// extracted out of `SettingsView`, where this was private nested state, so this pure
/// title/keyword-matching logic can be unit tested directly (see
/// `SettingsSearchIndexTests.swift`) independent of the view hierarchy it used to live
/// inside of.
enum SettingsSearchIndex {
    /// Every entry for the running system, before live-state filtering. Critique
    /// 2026-10-06 (clarify): "Classic Lock Screen controls" is only listed on iOS 27,
    /// where its row exists (`SystemPrivacySettingsSection` gates it with
    /// `#available(iOS 27, *)`).
    static var entries: [SettingsSearchEntry] {
        entries(includesClassicLockScreen: isClassicLockScreenAvailable)
    }

    private static var isClassicLockScreenAvailable: Bool {
        if #available(iOS 27, *) { return true }
        return false
    }

    /// Pure, for tests: the index with or without the iOS 27-only row.
    static func entries(includesClassicLockScreen: Bool) -> [SettingsSearchEntry] {
        includesClassicLockScreen ? allEntries : allEntries.filter { $0.title != classicLockScreenTitle }
    }

    /// Critique 2026-10-06 (clarify): the index filtered by live state, so a row that
    /// isn't on screen (Remove All Servers with one saved server) isn't offered.
    static func entries(includesClassicLockScreen: Bool, savedServerCount: Int) -> [SettingsSearchEntry] {
        entries(includesClassicLockScreen: includesClassicLockScreen,
                state: SettingsSearchEntry.LiveState(savedServerCount: savedServerCount))
    }

    /// Batch 490 (REVIEW 2026-11-11 N3): filtered by the whole live state.
    static func entries(includesClassicLockScreen: Bool, state: SettingsSearchEntry.LiveState) -> [SettingsSearchEntry] {
        entries(includesClassicLockScreen: includesClassicLockScreen)
            .filter { $0.isVisible(in: state) }
    }

    static let classicLockScreenTitle = String(localized: "Classic Lock Screen controls")

    private static let allEntries: [SettingsSearchEntry] = [
        SettingsSearchEntry(title: String(localized: "Servers & accounts"), keywords: ["server", "account", "add server", "switch account"], localizedKeywords: String(localized: "server, account, add server, switch account", comment: "Settings search keywords for 'Servers & accounts', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.servers),
        SettingsSearchEntry(title: String(localized: "Custom HTTP Headers"), keywords: ["header", "proxy", "reverse proxy", "cloudflare", "authelia", "advanced"], localizedKeywords: String(localized: "header, proxy, cloudflare, authelia", comment: "Settings search keywords for 'Custom HTTP headers', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.customHeaders),
        // Batch 505 (scan 2026-12-11 S1): the row is "Remember password on this device" now;
        // "stay signed in" stays a keyword for anyone who learned the old name.
        SettingsSearchEntry(title: String(localized: "Remember password"), keywords: ["password", "remember password", "stay signed in", "sign in", "keychain"], localizedKeywords: String(localized: "password, remember password, stay signed in, sign in, keychain", comment: "Settings search keywords for 'Remember password', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.staySignedIn),
        SettingsSearchEntry(title: String(localized: "Token in stream URL"), keywords: ["token", "stream url", "compatibility", "advanced"], localizedKeywords: String(localized: "token, stream url, compatibility", comment: "Settings search keywords for 'Token in stream URL', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.streamToken),
        // Batch 505 (scan 2026-12-11 S2): titled like the section it lands on.
        SettingsSearchEntry(title: String(localized: "Export & Import Connections"), keywords: ["export", "import", "backup", "connections", "servers"], localizedKeywords: String(localized: "export, import, backup, connections, servers", comment: "Settings search keywords for 'Export & Import Connections', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.importExport),
        SettingsSearchEntry(title: String(localized: "Export / Import Settings"), keywords: ["export", "import", "backup", "settings export", "preferences"], localizedKeywords: String(localized: "export, import, backup, settings export, preferences", comment: "Settings search keywords for 'Export / Import Settings', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.exportSettings),
        SettingsSearchEntry(title: String(localized: "Sign Out"), keywords: ["logout", "log out", "sign out"], localizedKeywords: String(localized: "logout, log out, sign out", comment: "Settings search keywords for 'Sign Out', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.signOut),
        // Critique 2026-10-06 (harden): the full wipe Sign Out used to be, now its own row.
        // Critique 2026-10-06 (clarify): only indexed when the row is shown (> 1 server).
        SettingsSearchEntry(title: String(localized: "Remove All Servers from This Device"), keywords: ["remove all servers", "remove servers", "forget servers", "wipe", "reset"], localizedKeywords: String(localized: "remove all servers, remove servers, forget servers, wipe, reset", comment: "Settings search keywords for 'Remove All Servers from This Device', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.removeAllServers, condition: .multipleSavedServers),
        // T3 (REVIEW_2026-09-04_UI.md)
        SettingsSearchEntry(title: String(localized: "Face ID / App Lock"), keywords: ["face id", "touch id", "biometric", "app lock", "passcode", "lock"], localizedKeywords: String(localized: "face id, touch id, biometric, app lock, passcode, lock", comment: "Settings search keywords for 'Face ID / App Lock', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.appLock),
        SettingsSearchEntry(title: String(localized: "Active sessions"), keywords: ["sessions", "devices", "sign out everywhere", "logout all"], localizedKeywords: String(localized: "sessions, devices, sign out everywhere, logout all", comment: "Settings search keywords for 'Active sessions', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .account, row: SettingsRow.activeSessions),

        // Playback
        // T2 (REVIEW_2026-09-04_UI.md): the Listening Profile picker had no search
        // entry at all, so a search for "driving" only ever surfaced the unrelated
        // Driving Mode entry below (its "Driving" preset was renamed to "Commute").
        SettingsSearchEntry(title: String(localized: "Listening Profile"), keywords: ["listening profile", "profile", "preset", "commute", "sleep profile", "work profile", "driving"], localizedKeywords: String(localized: "listening profile, profile, preset, commute, sleep profile, work profile, driving", comment: "Settings search keywords for 'Listening Profile', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.listeningProfile),
        SettingsSearchEntry(title: String(localized: "Default speed"), keywords: ["speed", "playback rate"], localizedKeywords: String(localized: "speed, playback rate", comment: "Settings search keywords for 'Default speed', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.defaultSpeed),
        SettingsSearchEntry(title: String(localized: "Skip forward / back"), keywords: ["skip", "seek"], localizedKeywords: String(localized: "skip, seek", comment: "Settings search keywords for 'Skip forward / back', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.skipIntervals),
        SettingsSearchEntry(title: String(localized: "Smart rewind"), keywords: ["rewind"], localizedKeywords: String(localized: "rewind", comment: "Settings search keywords for 'Smart rewind', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.smartRewind),
        SettingsSearchEntry(title: String(localized: "Auto-skip intro & outro"), keywords: ["intro", "outro", "skip credits"], localizedKeywords: String(localized: "intro, outro, skip credits", comment: "Settings search keywords for 'Auto-skip intro & outro', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.autoSkipIntroOutro),
        SettingsSearchEntry(title: String(localized: "Skip at chapter start & end"), keywords: ["trim", "chapter intro", "jingle", "skip seconds", "chapter skip"], localizedKeywords: String(localized: "trim, chapter intro, jingle, skip seconds, chapter skip", comment: "Settings search keywords for 'Skip at chapter start & end', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.chapterSkip),
        SettingsSearchEntry(title: String(localized: "Stream on cellular"), keywords: ["cellular", "streaming", "mobile data"], localizedKeywords: String(localized: "cellular, streaming, mobile data", comment: "Settings search keywords for 'Stream on cellular', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.cellularStreaming),
        SettingsSearchEntry(title: String(localized: "Autoplay next"), keywords: ["autoplay", "queue"], localizedKeywords: String(localized: "autoplay, queue", comment: "Settings search keywords for 'Autoplay next', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.autoplayNext),
        SettingsSearchEntry(title: String(localized: "Auto-continue series"), keywords: ["series", "auto-continue", "up next", "autoplay"], localizedKeywords: String(localized: "series, auto-continue, up next, autoplay", comment: "Settings search keywords for 'Auto-continue series', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.autoContinueSeries),
        SettingsSearchEntry(title: String(localized: "Resume when CarPlay connects"), keywords: ["carplay", "car", "resume", "auto"], localizedKeywords: String(localized: "carplay, car, resume, auto", comment: "Settings search keywords for 'Resume when CarPlay connects', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.carPlayAutoResume),
        SettingsSearchEntry(title: String(localized: "Keep screen awake"), keywords: ["screen", "awake", "wake lock"], localizedKeywords: String(localized: "screen, awake, wake lock", comment: "Settings search keywords for 'Keep screen awake', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.keepScreenAwake),
        SettingsSearchEntry(title: String(localized: "Haptics"), keywords: ["haptic", "vibration", "chapter tick"], localizedKeywords: String(localized: "haptic, vibration, chapter tick", comment: "Settings search keywords for 'Haptics', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.haptics),

        // Transcripts (Batch 422)
        SettingsSearchEntry(title: String(localized: "Book transcripts"), keywords: ["transcript", "transcripts", "captions", "speech", "speech to text", "subtitles"], localizedKeywords: String(localized: "transcript, transcripts, captions, speech, speech to text, subtitles", comment: "Settings search keywords for 'Book transcripts', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.transcriptsEnabled),
        SettingsSearchEntry(title: String(localized: "Transcribe while charging"), keywords: ["transcribe", "charging", "overnight", "power"], localizedKeywords: String(localized: "transcribe, charging, overnight, power", comment: "Settings search keywords for 'Transcribe while charging', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.transcribeWhileCharging, condition: .transcriptsSupported),
        SettingsSearchEntry(title: String(localized: "Spoken Links in Recaps"), keywords: ["recap", "previously on", "spoken", "links", "narrator", "voice"], localizedKeywords: String(localized: "recap, previously on, spoken, links, narrator, voice", comment: "Settings search keywords for 'Spoken Links in Recaps', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.recapSpokenLinks, condition: .transcriptsSupported),
        SettingsSearchEntry(title: String(localized: "Play Recap When Resuming"), keywords: ["recap", "previously on", "resume", "autoplay", "auto play", "narrator"], localizedKeywords: String(localized: "recap, previously on, resume, autoplay, auto play, narrator", comment: "Settings search keywords for 'Play Recap When Resuming', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.recapAutoPlay, condition: .transcriptsSupported),
        SettingsSearchEntry(title: String(localized: "Transcript language"), keywords: ["transcript language", "language", "locale", "speech language"], localizedKeywords: String(localized: "transcript language, language, locale, speech language", comment: "Settings search keywords for 'Transcript language', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.transcriptLanguage, condition: .transcriptsSupported),
        SettingsSearchEntry(title: String(localized: "Delete all transcripts"), keywords: ["delete transcripts", "transcript storage", "clear transcripts"], localizedKeywords: String(localized: "delete transcripts, transcript storage, clear transcripts", comment: "Settings search keywords for 'Delete all transcripts', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.transcriptStorage, condition: .transcriptsSupported),
        // Batch 490 (REVIEW 2026-11-11 N3): the row is iOS 18+, and the page hides it below iOS 26.
        SettingsSearchEntry(title: String(localized: "Translate captions"), keywords: ["translate", "translation", "captions", "subtitles", "foreign language"], localizedKeywords: String(localized: "translate, translation, captions, subtitles, foreign language", comment: "Settings search keywords for 'Translate captions', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .transcripts, row: SettingsRow.transcriptTranslation, condition: .transcriptsSupported),

        // Sleep Timer
        SettingsSearchEntry(title: String(localized: "Sleep timer"), keywords: ["sleep", "timer", "fade"], localizedKeywords: String(localized: "sleep, timer, fade", comment: "Settings search keywords for 'Sleep timer', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sleepTimer, row: SettingsRow.sleepFadeOut),
        SettingsSearchEntry(title: String(localized: "Smart sleep timer"), keywords: ["chapter break", "snap"], localizedKeywords: String(localized: "chapter break, snap", comment: "Settings search keywords for 'Smart sleep timer', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sleepTimer, row: SettingsRow.smartSleepTimer),
        SettingsSearchEntry(title: String(localized: "Scheduled sleep timer"), keywords: ["scheduled", "bedtime", "window"], localizedKeywords: String(localized: "scheduled, bedtime, window", comment: "Settings search keywords for 'Scheduled sleep timer', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sleepTimer, row: SettingsRow.scheduledSleepTimer),
        SettingsSearchEntry(title: String(localized: "Control Centre sleep timer"), keywords: ["control center timer", "control centre"], localizedKeywords: String(localized: "control center timer, control centre", comment: "Settings search keywords for 'Control Center sleep timer', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sleepTimer, row: SettingsRow.controlCenterTimer),
        SettingsSearchEntry(title: String(localized: "Shake gesture"), keywords: ["shake"], localizedKeywords: String(localized: "shake", comment: "Settings search keywords for 'Shake gesture', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sleepTimer, row: SettingsRow.shakeGesture),

        // Sound
        SettingsSearchEntry(title: String(localized: "Volume boost / bass / treble"), keywords: ["volume", "boost", "eq", "equalizer", "bass", "treble", "sound"], localizedKeywords: String(localized: "volume, boost, eq, equalizer, bass, treble, sound", comment: "Settings search keywords for 'Volume boost / bass / treble', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sound, row: SettingsRow.volumeBoost),
        SettingsSearchEntry(title: String(localized: "Ambient Sound"), keywords: ["ambient", "rain", "fireplace", "train", "brown noise", "white noise", "background", "sleep sounds"], localizedKeywords: String(localized: "ambient, rain, fireplace, train, brown noise, white noise, background, sleep sounds", comment: "Settings search keywords for 'Ambient Sound', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sound, row: SettingsRow.ambientSound),
        SettingsSearchEntry(title: String(localized: "Spatial Audio"), keywords: ["spatial", "headphones", "airpods", "beats", "surround", "head tracking", "3d"], localizedKeywords: String(localized: "spatial, headphones, AirPods, Beats, surround, head tracking, 3D", comment: "Settings search keywords for 'Spatial Audio', comma-separated. Keep AirPods and Beats untranslated; translate the other terms and add common synonyms."), page: .sound, row: SettingsRow.spatialAudio),
        SettingsSearchEntry(title: String(localized: "Clearer voices"), keywords: ["dialogue", "voice", "clarity", "speech", "enhance", "voices"], localizedKeywords: String(localized: "dialogue, voice, clarity, speech, enhance", comment: "Settings search keywords for 'Clearer voices', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sound, row: SettingsRow.dialogue),
        SettingsSearchEntry(title: String(localized: "Even volume across books"), keywords: ["loudness", "leveller", "leveler", "normalise", "normalize", "volume", "quiet", "loud", "lufs"], localizedKeywords: String(localized: "loudness, leveller, normalise, volume, quiet, loud", comment: "Settings search keywords for 'Even volume across books', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .sound, row: SettingsRow.dialogue),
        SettingsSearchEntry(title: String(localized: "Reading Sites"), keywords: ["hardcover", "goodreads", "storygraph", "reading", "sync", "csv", "want to read", "rate", "export", "import"], localizedKeywords: String(localized: "hardcover, goodreads, storygraph, reading, sync, csv, want to read, rate, export, import", comment: "Settings search keywords for 'Reading Sites', comma-separated. Keep the site names Hardcover, Goodreads and StoryGraph untranslated; translate the other terms."), page: .services, row: SettingsRow.readingSites),

        // Appearance
        SettingsSearchEntry(title: String(localized: "Theme & accent colour"), keywords: ["theme", "dark mode", "light mode", "accent", "colour", "color"], localizedKeywords: String(localized: "theme, dark mode, light mode, accent, colour, color", comment: "Settings search keywords for 'Theme & accent colour', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .appearance, row: SettingsRow.theme),
        // Batch 511: Household, Kids and the two Services entries stay unconditional. Their pages
        // have no root row until they're set up (More Features lists them), and search still
        // opens them directly.
        SettingsSearchEntry(title: String(localized: "Household"), keywords: ["household", "family", "share", "invite", "recommend", "book club", "icloud"], localizedKeywords: String(localized: "household, family, share, invite, recommend, book club, icloud", comment: "Settings search keywords for 'Household', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .household, row: SettingsRow.household),
        SettingsSearchEntry(title: String(localized: "Kids"), keywords: ["child", "kids", "children", "profile", "parental", "bedtime", "picker", "family"], localizedKeywords: String(localized: "child, kids, children, profile, parental, bedtime, picker, family", comment: "Settings search keywords for 'Kids', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .kids, row: SettingsRow.kids),
        SettingsSearchEntry(title: String(localized: "Share what I’m listening to"), keywords: ["household", "now listening", "share", "presence"], localizedKeywords: String(localized: "household, now listening, share, presence", comment: "Settings search keywords for 'Share what I'm listening to', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .household, row: SettingsRow.householdSharing, condition: .inHousehold),
        SettingsSearchEntry(title: String(localized: "Deck skin"), keywords: ["deck", "skin", "walkman", "boombox", "reel", "8-track", "cassette", "button sounds", "click"], localizedKeywords: String(localized: "deck, skin, walkman, boombox, reel, 8-track, cassette, button sounds, click", comment: "Settings search keywords for 'Deck skin', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .appearance, row: SettingsRow.deckSkin),

        // System & Privacy
        SettingsSearchEntry(title: String(localized: "Index in system search"), keywords: ["spotlight", "search index"], localizedKeywords: String(localized: "spotlight, search index", comment: "Settings search keywords for 'Index in system search', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.spotlight),
        SettingsSearchEntry(title: String(localized: "Siri"), keywords: ["siri", "voice", "carplay", "hey siri", "ask siri"], localizedKeywords: String(localized: "siri, voice, carplay, hey siri, ask siri", comment: "Settings search keywords for 'Siri', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.siri),
        SettingsSearchEntry(title: String(localized: "Live Activities"), keywords: ["live activities", "lock screen", "dynamic island", "sleep timer", "download progress"], localizedKeywords: String(localized: "live activities, lock screen, dynamic island, sleep timer, download progress", comment: "Settings search keywords for 'Live Activities', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.liveActivities),
        // Batch 327: the iOS 27 now-playing fallback toggle. The words people will
        // actually reach for here are the *surfaces* ("lock screen", "control center",
        // "dynamic island", "carplay"), not the framework name. Critique 2026-10-06
        // (clarify): left out below iOS 27, where the row doesn't exist (`entries`).
        SettingsSearchEntry(title: classicLockScreenTitle, keywords: ["lock screen", "now playing", "control center", "dynamic island", "carplay", "classic"], localizedKeywords: String(localized: "lock screen, now playing, control center, dynamic island, carplay, classic", comment: "Settings search keywords for 'Classic Lock Screen controls', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.classicNowPlaying),
        SettingsSearchEntry(title: String(localized: "Sync positions with iCloud"), keywords: ["icloud", "cloud", "position sync", "sync positions"], localizedKeywords: String(localized: "icloud, cloud, position sync, sync positions", comment: "Settings search keywords for 'Sync positions with iCloud', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.iCloudPositions),
        SettingsSearchEntry(title: String(localized: "Daily reminder"), keywords: ["reminder", "notification", "daily"], localizedKeywords: String(localized: "reminder, notification, daily", comment: "Settings search keywords for 'Daily reminder', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.dailyReminder),
        // Batch 495 (REVIEW 2026-11-11 Y1): moved from Downloads with its switch; two new switches beside it.
        SettingsSearchEntry(title: String(localized: "Download complete notification"), keywords: ["notification", "download complete"], localizedKeywords: String(localized: "notification, download complete", comment: "Settings search keywords for 'Download complete notification', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.notifyDownloadComplete),
        SettingsSearchEntry(title: String(localized: "Release-day reminders"), keywords: ["notification", "release day", "release radar"], localizedKeywords: String(localized: "notification, release day, release radar", comment: "Settings search keywords for 'Release-day reminders', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.releaseReminders),
        SettingsSearchEntry(title: String(localized: "Household recommendations"), keywords: ["notification", "household", "recommendation"], localizedKeywords: String(localized: "notification, household, recommendation", comment: "Settings search keywords for 'Household recommendations', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .systemPrivacy, row: SettingsRow.householdNotifications, condition: .inHousehold),

        // Downloads
        SettingsSearchEntry(title: String(localized: "Auto-download"), keywords: ["auto-download", "auto download", "continue listening"], localizedKeywords: String(localized: "auto-download, auto download, continue listening", comment: "Settings search keywords for 'Auto-download', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.autoDownload),
        SettingsSearchEntry(title: String(localized: "Wi-Fi only downloads"), keywords: ["wifi", "cellular", "download on wifi"], localizedKeywords: String(localized: "wifi, cellular, download on wifi", comment: "Settings search keywords for 'Wi-Fi only downloads', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.wifiOnly),
        SettingsSearchEntry(title: String(localized: "Auto-delete finished"), keywords: ["delete", "finished", "storage"], localizedKeywords: String(localized: "delete, finished, storage", comment: "Settings search keywords for 'Auto-delete finished', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.autoDeleteFinished),
        SettingsSearchEntry(title: String(localized: "Keep downloads under"), keywords: ["storage", "limit", "cap", "space", "gb"], localizedKeywords: String(localized: "storage, limit, cap, space, gb", comment: "Settings search keywords for 'Keep downloads under', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.storageCap),
        // Batch 490 (REVIEW 2026-11-11 D3): renamed with the row, which now clears covers on disk too.
        SettingsSearchEntry(title: String(localized: "Clear cover cache"), keywords: ["cache", "storage", "clear", "covers", "artwork", "images"], localizedKeywords: String(localized: "cache, storage, clear, covers, artwork, images", comment: "Settings search keywords for 'Clear cover cache', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.imageCache),
        // Batch 490 (REVIEW 2026-11-11 N3)
        SettingsSearchEntry(title: String(localized: "Auto-download only while charging"), keywords: ["charging", "charger", "power", "plugged in", "battery"], localizedKeywords: String(localized: "charging, charger, power, plugged in, battery", comment: "Settings search keywords for 'Auto-download only while charging', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.chargingOnly),
        // Batch 495 (REVIEW 2026-11-11 D6)
        SettingsSearchEntry(title: String(localized: "Auto-download series"), keywords: ["series", "auto-download series", "new in series"], localizedKeywords: String(localized: "series, auto-download series, new in series", comment: "Settings search keywords for 'Auto-download series', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.seriesAutoDownload),
        // Stage 3 (REDESIGN_PROPOSAL_2026-08-26.md §2.1): the management half of the
        // old Downloads tab. Critique 2026-10-06 (distill): transfers and the book list
        // live on the Downloads page now; these land on Settings > Downloads' link to it.
        SettingsSearchEntry(title: String(localized: "Active & failed downloads"), keywords: ["downloading", "failed", "retry", "in progress", "downloaded", "offline"], localizedKeywords: String(localized: "downloading, failed, retry, in progress, downloaded, offline", comment: "Settings search keywords for 'Active & failed downloads', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.downloadedBooksLink),
        // Batch 497: the Storage section now shows this account's downloads, other accounts, transcripts and ebooks, the cover cache and free space.
        SettingsSearchEntry(title: String(localized: "Storage"), keywords: ["storage", "space", "free space", "free on this iphone", "cover cache", "transcripts", "ebooks", "other accounts", "signed-out servers", "remove all downloads", "downloaded", "offline"], localizedKeywords: String(localized: "storage, space, free space, free on this iPhone, cover cache, transcripts, ebooks, other accounts, signed-out servers, remove all downloads, downloaded, offline", comment: "Settings search keywords for 'Storage', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.storage),
        // T3 (REVIEW_2026-09-04_UI.md)
        SettingsSearchEntry(title: String(localized: "Downloaded books"), keywords: ["downloaded books", "what's downloaded", "offline books", "on this device", "downloaded", "offline"], localizedKeywords: String(localized: "downloaded books, what's downloaded, offline books, on this device, downloaded, offline", comment: "Settings search keywords for 'Downloaded books', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .downloads, row: SettingsRow.downloadedBooksLink),

        // Diagnostics
        SettingsSearchEntry(title: String(localized: "Positions waiting to sync"), keywords: ["sync now", "pending", "waiting to sync", "unsynced"], localizedKeywords: String(localized: "sync now, pending, waiting to sync, unsynced", comment: "Settings search keywords for 'Positions waiting to sync', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .diagnostics, row: SettingsRow.syncStatus),
        SettingsSearchEntry(title: String(localized: "Server diagnostics"), keywords: ["diagnostics", "server health", "token expiry"], localizedKeywords: String(localized: "diagnostics, server health, token expiry", comment: "Settings search keywords for 'Server diagnostics', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .diagnostics, row: SettingsRow.serverDiagnostics),
        SettingsSearchEntry(title: String(localized: "Download health"), keywords: ["download health", "paused", "repair"], localizedKeywords: String(localized: "download health, paused, repair", comment: "Settings search keywords for 'Download health', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .diagnostics, row: SettingsRow.downloadHealth),
        SettingsSearchEntry(title: String(localized: "Server backups"), keywords: ["backup", "back up", "restore"], localizedKeywords: String(localized: "backup, back up, restore", comment: "Settings search keywords for 'Server backups', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .serverTools, row: SettingsRow.serverBackups, condition: .isAdmin),
        SettingsSearchEntry(title: String(localized: "Library Doctor"), keywords: ["doctor", "duplicates", "missing cover", "series", "chapters", "metadata", "fix"], localizedKeywords: String(localized: "doctor, duplicates, missing cover, series, chapters, metadata, fix", comment: "Settings search keywords for 'Library Doctor', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .serverTools, row: SettingsRow.libraryDoctor, condition: .canUpdateLibrary),
        SettingsSearchEntry(title: String(localized: "Upload"), keywords: ["upload", "add book", "import", "epub", "m4b", "audiobook"], localizedKeywords: String(localized: "upload, add book, import, epub, m4b, audiobook", comment: "Settings search keywords for 'Upload', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .serverTools, row: SettingsRow.upload, condition: .canUpload),
        SettingsSearchEntry(title: String(localized: "Release Radar"), keywords: ["release radar", "upcoming", "new releases", "audible", "series", "reminder"], localizedKeywords: String(localized: "release radar, upcoming, new releases, audible, series, reminder", comment: "Settings search keywords for 'Release Radar', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .services, row: SettingsRow.releaseRadar),
        // Batch 496 (REVIEW 2026-11-11 W13): Settings › Apple Watch, only with a Watch paired.
        SettingsSearchEntry(title: String(localized: "Set up Apple Watch"), keywords: ["watch", "apple watch", "set up watch", "watch sign in", "sign in on watch", "send sign-in"], localizedKeywords: String(localized: "watch, apple watch, set up watch, watch sign in, sign in on watch, send sign-in", comment: "Settings search keywords for 'Set up Apple Watch', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .appleWatch, row: SettingsRow.watchStatus, condition: .watchPaired),
        SettingsSearchEntry(title: String(localized: "What the Watch can do"), keywords: ["watch", "standalone", "without iphone", "remote", "wrist", "run"], localizedKeywords: String(localized: "watch, standalone, without iphone, remote, wrist, run", comment: "Settings search keywords for 'What the Watch can do', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .appleWatch, row: SettingsRow.watchCapabilities, condition: .watchPaired),

        // Critique 2026-10-06 (clarify): Recent Changes was on the Settings root; Batch 511 moved
        // its row to About › Support. The page itself is unchanged.
        SettingsSearchEntry(title: String(localized: "Recent Changes"), keywords: ["recent changes", "undo", "history", "playback history", "changed position", "mark finished"], localizedKeywords: String(localized: "recent changes, undo, history, playback history, changed position, mark finished", comment: "Settings search keywords for 'Recent Changes', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .recentChanges),

        // Batch 511: Support and More Features.
        SettingsSearchEntry(title: String(localized: "Share Feedback Report"), keywords: ["feedback", "feedback report", "report a problem", "bug", "support"], localizedKeywords: String(localized: "feedback, feedback report, report a problem, bug, support", comment: "Settings search keywords for 'Share Feedback Report', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .support, row: SettingsRow.feedbackReport),
        SettingsSearchEntry(title: String(localized: "Send Feedback"), keywords: ["feedback", "github", "issue", "bug", "contact", "support"], localizedKeywords: String(localized: "feedback, github, issue, bug, contact, support", comment: "Settings search keywords for 'Send Feedback', comma-separated. Keep GitHub untranslated; translate the other terms."), page: .support, row: SettingsRow.sendFeedback),
        SettingsSearchEntry(title: String(localized: "More Features"), keywords: ["more features", "optional", "set up", "extras"], localizedKeywords: String(localized: "more features, optional, set up, extras", comment: "Settings search keywords for 'More Features', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .moreFeatures, row: SettingsRow.moreFeatures, condition: .moreFeaturesListed),

        // Stage 6 (REDESIGN_PROPOSAL_2026-08-26.md §7d): features that live in the Player or
        // around iOS, not on any Settings page, land on their Features & Tips explainer.
        // Batch 490 (REVIEW 2026-11-11 N3): every Features & Tips row is searchable. Batch 511
        // dropped the rows a tip or a visible setting already explains, with their entries.
        SettingsSearchEntry(title: String(localized: "Home Screen widgets"), keywords: ["widget", "widgets", "home screen", "lock screen widget"], localizedKeywords: String(localized: "widget, widgets, home screen, lock screen widget", comment: "Settings search keywords for 'Home Screen widgets', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureWidget),
        SettingsSearchEntry(title: String(localized: "Apple Watch app"), keywords: ["watch", "apple watch", "wrist"], localizedKeywords: String(localized: "watch, apple watch, wrist", comment: "Settings search keywords for 'Apple Watch app', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureWatch),
        SettingsSearchEntry(title: String(localized: "Search inside a book"), keywords: ["search in book", "find a line", "transcript search", "quote"], localizedKeywords: String(localized: "search in book, find a line, transcript search, quote", comment: "Settings search keywords for 'Search inside a book', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureTranscriptSearch),
        SettingsSearchEntry(title: String(localized: "Live captions"), keywords: ["captions", "subtitles", "read while listening", "lyrics"], localizedKeywords: String(localized: "captions, subtitles, read while listening, lyrics", comment: "Settings search keywords for 'Live captions', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureCaptions),
        SettingsSearchEntry(title: String(localized: "Previously On and I Zoned Out"), keywords: ["previously on", "zoned out", "catch up", "summary", "recap", "what happened"], localizedKeywords: String(localized: "previously on, zoned out, catch up, summary, recap, what happened", comment: "Settings search keywords for 'Previously On and I Zoned Out', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureRecaps),
        SettingsSearchEntry(title: String(localized: "X-Ray"), keywords: ["x-ray", "xray", "characters", "who is", "places", "people"], localizedKeywords: String(localized: "x-ray, xray, characters, who is, places, people", comment: "Settings search keywords for 'X-Ray', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureXRay),
        SettingsSearchEntry(title: String(localized: "Ask the Book"), keywords: ["ask the book", "question", "ask", "apple intelligence"], localizedKeywords: String(localized: "ask the book, question, ask, apple intelligence", comment: "Settings search keywords for 'Ask the Book', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureAskTheBook),
        SettingsSearchEntry(title: String(localized: "Read Along"), keywords: ["read along", "epub", "ebook", "follow the text", "highlight words"], localizedKeywords: String(localized: "read along, epub, ebook, follow the text, highlight words", comment: "Settings search keywords for 'Read Along', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureReadAlong),
        // Batch 505 (scan 2026-12-11 S4): leads to the goal picker on Settings › Playback, not the Features & Tips explainer.
        SettingsSearchEntry(title: String(localized: "Daily listening goal"), keywords: ["goal", "listening goal", "minutes a day", "streak", "ring"], localizedKeywords: String(localized: "goal, listening goal, minutes a day, streak, ring", comment: "Settings search keywords for 'Daily listening goal', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .playback, row: SettingsRow.dailyGoal),
        SettingsSearchEntry(title: String(localized: "Control Centre controls"), keywords: ["control centre", "control center", "controls", "action button", "lock screen controls"], localizedKeywords: String(localized: "control centre, control center, controls, action button, lock screen controls", comment: "Settings search keywords for 'Control Centre controls', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureControls),
        SettingsSearchEntry(title: String(localized: "Siri and Shortcuts"), keywords: ["shortcuts", "shortcut", "automation", "siri phrase"], localizedKeywords: String(localized: "shortcuts, shortcut, automation, siri phrase", comment: "Settings search keywords for 'Siri and Shortcuts', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureSiri),
        // Batch 493 (REVIEW 2026-11-11 N3)
        SettingsSearchEntry(title: String(localized: "Suggested chapters"), keywords: ["chapters", "auto chapters", "suggest chapters", "no chapters", "long chapter", "silence"], localizedKeywords: String(localized: "chapters, auto chapters, suggest chapters, no chapters, long chapter, silence", comment: "Settings search keywords for 'Suggested chapters', comma-separated. Translate each term and add common synonyms; keep commas between terms."), page: .featuresTips, row: SettingsRow.featureAutoChapters),
    ]

    /// Case-insensitive match against each entry's title or any of its keywords. Empty
    /// query returns no results, matching `SettingsView`'s "show search results only
    /// once the user has actually typed something" behavior.
    ///
    /// Critique 2026-10-06 (clarify): the query is trimmed first, so a trailing space from
    /// the keyboard ("sleep ") still matches, and a query of only spaces is empty. Live
    /// state filters conditional rows: pass the number of saved servers.
    static func results(for query: String, savedServerCount: Int = 1) -> [SettingsSearchEntry] {
        results(for: query, state: SettingsSearchEntry.LiveState(savedServerCount: savedServerCount))
    }

    /// Batch 490 (REVIEW 2026-11-11 N3): `SettingsView` passes the live permissions,
    /// household membership and transcript support, so a hidden row isn't offered.
    static func results(for query: String, state: SettingsSearchEntry.LiveState) -> [SettingsSearchEntry] {
        results(for: query, in: entries(includesClassicLockScreen: isClassicLockScreenAvailable, state: state))
    }

    static func results(for query: String, in entries: [SettingsSearchEntry]) -> [SettingsSearchEntry] {
        let q = folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return [] }
        return entries.filter { entry in
            folded(entry.title).contains(q)
                || entry.keywords.contains { folded($0).contains(q) }
                || entry.localizedKeywords.contains { folded($0).contains(q) }
        }
    }

    /// Polish pass (ST-4): titles now use curly apostrophes, so a query typed with a
    /// straight one (hardware keyboard, Smart Punctuation off) must still match.
    static func folded(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
    }

    /// Whether the search box holds a query at all (after trimming) — `SettingsView`
    /// shows results instead of the menu only then.
    static func isSearching(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
