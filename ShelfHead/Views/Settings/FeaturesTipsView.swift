import SwiftUI
import TipKit

/// Stage 6 (REDESIGN_PROPOSAL_2026-08-26.md §10, §7c): the cheap, no-flow-to-maintain
/// half of this app's discoverability answer — a short static list of things the app
/// does that you'd otherwise have to stumble into, plus a way to see the three TipKit
/// tips (`AppTips.swift`) again. Deliberately not a tour or a carousel: just a list,
/// reached from Settings > About, for the person who wants to go looking rather than
/// wait to be told. Batch 511: shortened to the features no tip, setting or row explains
/// (see `groups`).
struct FeaturesTipsView: View {
    var bottomInset: CGFloat = 0
    /// Critique 2026-10-06 (clarify): the `SettingsRow` a search result opened, if any.
    var focusRow: String? = nil
    @State private var didResetTips = false

    private struct Feature: Identifiable {
        /// A `SettingsRow` id: stable, so search can scroll to it (was a fresh `UUID()`).
        let id: String
        let icon: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
        /// Critique 2026-10-06 (clarify): the Settings page that configures this feature,
        /// when there is one, so the row opens it instead of only describing it.
        var settingsPage: SettingsPage? = nil
        var settingsRow: String? = nil
        /// Batch 490 (REVIEW 2026-11-11 N3): the OS the feature needs, when this device is
        /// below it. Shown as a short note instead of hiding the row (HIG: explain, don't hide).
        var requirement: Requirement = .none
    }

    /// Batch 490 (REVIEW 2026-11-11 N3): OS floors some features have.
    private enum Requirement {
        case none, iOS18, iOS26

        /// The note to show, or nil when this device already meets it.
        var unmetNote: LocalizedStringResource? {
            switch self {
            case .none:
                return nil
            case .iOS18:
                if #available(iOS 18.0, *) { return nil }
                return "Needs iOS 18 or later."
            case .iOS26:
                if #available(iOS 26.0, *) { return nil }
                return "Needs iOS 26 or later."
            }
        }
    }

    private struct FeatureGroup: Identifiable {
        let id: String
        let title: LocalizedStringResource
        let features: [Feature]
    }

    // Batch 490 (REVIEW 2026-11-11 N3): four groups instead of one flat list, and the
    // features added since Stage 6 (transcripts, Apple Intelligence, Stats extras, system
    // surfaces). Each title matches its `SettingsSearchIndex` entry so a search result
    // names the row it lands on. Keep this list and the index in step.
    //
    // Batch 511: only what nothing else explains. Kept: features behind a prerequisite this
    // page names (a transcript, Apple Intelligence, an EPUB, a download), and features outside
    // the app (widgets, Control Centre, Siri, the Watch). Dropped, with their search entries:
    // Driving Mode, Cassette view and Fine scrubbing (each has a TipKit tip, and "Show tips
    // again" below brings it back); shake to extend, Deck skins, Live Activities and Daily
    // listening goal (each is a visible setting with its own search entry); B-Side, Quote clips
    // and Mixtapes, Cassette Wall, Listening Passport and Year in Review (each is a labelled row
    // on Home, the player's menu or Stats); Release Radar, Hardcover and Household (More
    // Features lists them, with a line each, until they're set up). "Just for Fun" went with them.
    private let groups: [FeatureGroup] = [
        FeatureGroup(id: "player", title: "In the Player", features: [
            Feature(id: SettingsRow.featureTranscriptSearch, icon: "text.magnifyingglass", title: "Search inside a book",
                    detail: "Find a line you heard and jump to it, with Search in Book…, under Explore the Story in the player’s ⋯ menu. Needs a transcript.",
                    settingsPage: .transcripts, settingsRow: SettingsRow.transcriptsEnabled, requirement: .iOS26),
            Feature(id: SettingsRow.featureCaptions, icon: "captions.bubble", title: "Live captions",
                    detail: "Read along with the narrator in place of the cover, with Show Captions, under Explore the Story in the player’s ⋯ menu. Needs a transcript.",
                    settingsPage: .transcripts, settingsRow: SettingsRow.transcriptsEnabled, requirement: .iOS26),
            // Batch 493 (REVIEW 2026-11-11 N3); Batch 511 moved it here from About the Book.
            Feature(id: SettingsRow.featureAutoChapters, icon: "list.bullet.indent", title: "Suggested chapters",
                    detail: "For a book with no chapters, or one very long chapter, tap Suggest Chapters… at the foot of the player’s chapter list. Needs the book downloaded."),
        ]),
        FeatureGroup(id: "book", title: "About the Book", features: [
            Feature(id: SettingsRow.featureRecaps, icon: "sparkles", title: "Previously On and I Zoned Out",
                    detail: "A short catch-up on what you’ve heard so far, or on the last few minutes. Under Explore the Story in the player’s ⋯ menu; needs a transcript and Apple Intelligence.",
                    requirement: .iOS26),
            Feature(id: SettingsRow.featureXRay, icon: "person.2", title: "X-Ray",
                    detail: "The people, places and terms you’ve met so far, each with a jump back to where they came up. Only uses what you’ve already heard.",
                    requirement: .iOS26),
            Feature(id: SettingsRow.featureAskTheBook, icon: "questionmark.circle", title: "Ask the Book",
                    detail: "Ask a question about the story so far and jump to the passage the answer came from. No spoilers: it only uses what you’ve heard.",
                    requirement: .iOS26),
            Feature(id: SettingsRow.featureReadAlong, icon: "book", title: "Read Along",
                    detail: "Follow the book’s EPUB as it plays, with the sentence being read highlighted. For books with an EPUB and a transcript.",
                    requirement: .iOS26),
        ]),
        FeatureGroup(id: "system", title: "Around iOS", features: [
            Feature(id: SettingsRow.featureWidget, icon: "apps.iphone.badge.plus", title: "Home Screen widgets",
                    detail: "Add the ShelfHead widget for at-a-glance progress and quick controls."),
            Feature(id: SettingsRow.featureControls, icon: "switch.2", title: "Control Centre controls",
                    detail: "Add Playback, Resume Last Book, Sleep Timer or Open Now Playing to Control Centre, the Lock Screen or the Action button.",
                    requirement: .iOS18),
            Feature(id: SettingsRow.featureSiri, icon: "waveform", title: "Siri and Shortcuts",
                    detail: "Resume, play a book by name, find a line, skip, or set a sleep timer by voice or in a shortcut.",
                    settingsPage: .systemPrivacy, settingsRow: SettingsRow.siri),
            // Batch 490 (REVIEW 2026-11-11 N3): the Watch plays on its own now, not only as a remote.
            // Batch 496 (REVIEW 2026-11-11 W13): names both modes and opens Settings › Apple Watch.
            Feature(id: SettingsRow.featureWatch, icon: "applewatch", title: "Apple Watch app",
                    detail: "With your iPhone nearby, the Watch is a remote for it. Set it up once and it plays downloaded books on its own, with your iPhone left behind.",
                    settingsPage: .appleWatch, settingsRow: SettingsRow.watchStatus),
        ]),
    ]

    @ViewBuilder
    private func featureLabel(_ feature: Feature) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: feature.icon)
                // VD-7 (docs/design-review.md, Round 4): leads the row's title
                // text (default `.body` styling), so scale with it — `minWidth`
                // below (was a fixed `width`) lets the leading column grow with
                // it instead of clipping the glyph at AX sizes.
                .scaledFont(16, relativeTo: .body)
                // Critique 2026-10-06 (distill): muted, like every other Settings row
                // glyph; the accent is for action or live state (One Light Rule).
                .foregroundStyle(Color.shelfMuted)
                .frame(minWidth: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                    .foregroundStyle(Color.shelfCream)
                Typo.supporting(Text(feature.detail))
                    .foregroundStyle(Color.shelfMuted)
                if let note = feature.requirement.unmetNote {
                    Typo.supporting(Text(note))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        SettingsAnchoredList(focusRow: focusRow) {
            ForEach(groups) { group in
            Section {
                // iPad has no Watch connectivity (WCSession.isSupported() is false): no Watch row.
                ForEach(group.features.filter { $0.id != SettingsRow.featureWatch || WatchSessionManager.isWatchSupported }) { feature in
                    Group {
                        if let page = feature.settingsPage {
                            NavigationLink {
                                SettingsDestinationView(page: page, bottomInset: bottomInset,
                                                        focusRow: feature.settingsRow)
                            } label: {
                                featureLabel(feature)
                            }
                            .accessibilityHint("Opens \(page.title) settings")
                        } else {
                            featureLabel(feature)
                        }
                    }
                    .settingsRowAnchor(feature.id)
                }
            } header: {
                RetroSectionHeader(title: group.title)
            }
            .listRowBackground(Color.shelfCard)
            }

            Section {
                Button {
                    // Stage 6: honest about what this actually does — TipKit's own
                    // `resetDatastore()` is documented to run *before* `Tips.configure()`
                    // (called once at launch, in `ShelfHeadApp.init()`), so calling it
                    // mid-session doesn't retroactively un-dismiss a tip already shown
                    // this launch. What this button can do right now: zero each tip's
                    // own trigger counter, so the *next* time its trigger condition is
                    // met from scratch, it's eligible again; `resetDatastore()` is also
                    // called so a fresh launch starts clean. **[device check]** — the
                    // exact boundary of what "reappears immediately" vs. "reappears next
                    // launch" looks like in practice needs an on-device TipKit session
                    // to confirm; the subtitle below is written to not overpromise.
                    FineScrubTip.scrubCount = 0
                    CassetteFlipTip.playerOpenCount = 0
                    DrivingModeTip.minutesPlayedLifetime = 0
                    // Code review fix (26 August 2026): added alongside `drivingModeOpened`
                    // itself — resetting the counter but leaving this `true` would leave
                    // `DrivingModeTip`'s own rule permanently unsatisfiable after "Show
                    // tips again."
                    DrivingModeTip.drivingModeOpened = false
                    // Batch 505: the two player tips added with the bookmark and rail hints.
                    QuickBookmarkTip.sheetBookmarkCount = 0
                    QuickBookmarkTip.quickBookmarkUsed = false
                    WholeBookScrubTip.chapterScrubCount = 0
                    WholeBookScrubTip.railScrubbed = false
                    try? Tips.resetDatastore()
                    didResetTips = true
                    Haptics.success()
                } label: {
                    HStack {
                        Image(systemName: "sparkles")
                            .frame(width: 24)
                        Text(didResetTips ? "Tips reset" : "Show tips again")
                    }
                }
                .disabled(didResetTips)
            } header: {
                RetroSectionHeader(title: "Tips")
            } footer: {
                // Critique 2026-10-06 (distill): Typo.supporting, like every other
                // Settings footer, and shorter.
                Typo.supporting(Text("Each tip can appear again when its moment comes around. One already shown this launch may need a relaunch."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)
        }
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle("Features & Tips")
        .navigationBarTitleDisplayMode(.inline)
        .reexpandsTabBarOnAppear()
    }
}

// MARK: - What’s New

/// Batch 490 (REVIEW 2026-11-11 N3): decides when the What’s New sheet appears — once per
/// marketing version (`CFBundleShortVersionString`), never on a fresh install. The caller
/// (the app root) reads `shouldPresentAfterUpdate`, presents `WhatsNewSheet`, then calls
/// `markPresented()`. Settings › About also opens the sheet on demand.
enum WhatsNew {
    /// Device-local; on `SettingsExport.excludedKeys` (an import must not replay or hide it).
    static let lastSeenVersionKey = "settings_whatsNewLastSeenVersion"

    private static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// True once after an update to a newer marketing version. On a fresh install (nothing
    /// stored yet) it stores the current version silently and returns false, so a new user
    /// isn't told what changed in an app they've never used. An existing user updating to
    /// the first build that has this key also counts as a fresh install, so their first
    /// sheet is at the release after it.
    static var shouldPresentAfterUpdate: Bool {
        let defaults = UserDefaults.standard
        let lastSeen = defaults.string(forKey: lastSeenVersionKey)
        if lastSeen == nil, !currentVersion.isEmpty {
            defaults.set(currentVersion, forKey: lastSeenVersionKey)
            return false
        }
        return shouldPresent(current: currentVersion, lastSeen: lastSeen)
    }

    /// Records the running version as seen, so the sheet doesn't come back until the next one.
    static func markPresented() {
        guard !currentVersion.isEmpty else { return }
        UserDefaults.standard.set(currentVersion, forKey: lastSeenVersionKey)
    }

    /// Pure rule: present only when a version was seen before and the running one is newer
    /// (numeric compare, so "7.10" > "7.9", and a downgrade or reinstall of an older build
    /// doesn't show it).
    static func shouldPresent(current: String, lastSeen: String?) -> Bool {
        guard let lastSeen, !lastSeen.isEmpty, !current.isEmpty else { return false }
        return current.compare(lastSeen, options: .numeric) == .orderedDescending
    }
}

/// Batch 490 (REVIEW 2026-11-11 N3): the release notes for the running version, in the app
/// skin. Presented after an update (see `WhatsNew`) and from Settings › About.
struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    init() {}

    private struct Item: Identifiable {
        let id: Int
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
    }

    /// The version these notes describe. Update at each release cut, with `items`.
    private let version = "8.1"

    // Update this list at each release cut, from that release's `WhatsNew-<version>.txt`
    // (plain user-facing language; no file names). Currently WhatsNew-8.1.txt.
    private let items: [Item] = [
        Item(id: 1, title: "Send to Nearby Device",
             detail: "Fixed: devices signed in to the same account now find each other."),
        Item(id: 2, title: "Bookmarks",
             detail: "Bookmark this moment saves straight away, and you can add a title afterwards."),
        Item(id: 3, title: "Up Next",
             detail: "Tapping a queued book keeps the one you were playing, with Undo. Play in Order plays the rest next."),
        Item(id: 4, title: "Player",
             detail: "Listening Profiles say what they changed and can be undone. Touch and hold Speed for presets."),
        Item(id: 5, title: "Home",
             detail: "Mixtapes and Want to Read have their own rows on Home."),
        Item(id: 6, title: "Library",
             detail: "Create playlists in the app, see covers on collections and playlists, and start from recent searches on the Search tab."),
        Item(id: 7, title: "Transcripts",
             detail: "Off until you turn them on. If you already use them, nothing changes."),
        Item(id: 8, title: "Notifications and widgets",
             detail: "Quieter download notifications, a daily reminder that knows you listened, and a sleep timer that shows when it ends.")
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Typo.rowTitle(Text(item.title))
                                .foregroundStyle(Color.shelfCream)
                            Typo.supporting(Text(item.detail))
                                .foregroundStyle(Color.shelfMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    RetroSectionHeader(title: "Version \(version)")
                }
                .listRowBackground(Color.shelfCard)
            }
            .scrollContentBackground(.hidden)
            .readableListColumn()   // Batch 504: 720pt column on iPad
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle("What’s New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)
            }
        }
    }
}

#Preview {
    NavigationStack {
        FeaturesTipsView()
    }
}
