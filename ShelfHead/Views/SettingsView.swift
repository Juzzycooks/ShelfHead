import SwiftUI
import UniformTypeIdentifiers

/// Settings root menu — deep-links into the category pages and the inline About section.
///
/// Critique 2026-10-06 (distill): nine category rows in three groups (Account & Storage,
/// Listening, App); "Playback & Appearance" became Playback, Sleep Timer, Sound,
/// Appearance and System & Privacy. Routing goes through `SettingsDestinationView`
/// (`PlaybackAppearanceSettingsView.swift`). The history below predates that split.
///
/// UI-12 (REVIEW_2026-08-12.md, "Split SettingsView.swift into Views/Settings/"): this
/// file used to be 1547 lines containing the root menu plus all 4 category pages plus
/// `ServerDiagnosticsView`/`DownloadHealthView` as extra top-level structs. It's now
/// trimmed to just the root menu — every category page moved to its own file:
///   - `AccountSecuritySettingsView.swift`
///   - `PlaybackAppearanceSettingsView.swift` (+ `PlaybackSettingsSection.swift`,
///     `SleepTimerSettingsSection.swift`, `AudioSettingsSection.swift`,
///     `AppearanceSettingsSection.swift`)
///   - `DownloadsView.swift` (`DownloadsSettingsView` — merged in Batch 266 from
///     this file and the former `DownloadsNotificationsSettingsView.swift`, now
///     deleted, since the two read as accidental duplicates on the root menu)
///   - `DiagnosticsSettingsView.swift`
///   - `Views/Diagnostics/ServerDiagnosticsView.swift`, `DownloadHealthView.swift`
/// Shared row builders (`menuRow`/`settingRow`) moved to `SettingsComponents.swift`;
/// the search index moved to `SettingsSearchIndex.swift`. Navigation structure (which
/// screen is reached from where) is unchanged — every `NavigationLink` here still goes
/// to the exact same content, just now split across files instead of one.
struct SettingsView: View {
    /// Measured mini-player + tab-bar height, passed from ContentView.
    var bottomInset: CGFloat = 0
    @Environment(AuthViewModel.self) private var authViewModel
    @Environment(PlayerViewModel.self) private var playerViewModel
    /// Root-menu search — with settings spread across 4 pages, this is the fastest way
    /// back to a specific toggle without remembering which page it lives on. Matches
    /// against `SettingsSearchIndex` (a small static keyword list per entry) rather
    /// than reflecting over `@AppStorage` properties, since several settings are known
    /// by more than one name (e.g. "EQ" for the bass/treble sliders).
    @State private var searchText = ""

    /// "2.2 (5)" read from the bundle rather than hardcoded.
    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }

    /// Batch 511: which optional features are set up, read when the root appears (and again
    /// on coming back from a page), so a row never vanishes from under a page it pushed.
    @State private var setup = SettingsSetupState.everything

    /// Critique 2026-10-06 (clarify): filtered by live state — "Remove All Servers from
    /// This Device" is only offered when that row is shown (more than one saved server).
    /// Batch 490 (REVIEW 2026-11-11 N3): also hides Upload, Library Doctor, the Household
    /// sharing toggle and the transcript rows when the page they'd open doesn't show them.
    private var searchResults: [SettingsSearchEntry] {
        let user = authViewModel.currentUser
        let state = SettingsSearchEntry.LiveState(
            savedServerCount: authViewModel.accounts.count,
            canUpload: user?.canUpload == true,
            canUpdateLibrary: user?.canUpdateLibrary == true,
            isAdmin: user?.isAdmin == true,
            isInHousehold: HouseholdStore.shared.isInHousehold,
            transcriptsSupported: TranscriptionCenter.shared.isSupportedOS,
            hasPairedWatch: watchSetup.showsSettingsPage,
            hasMoreFeatures: !OptionalSettingsFeature.unset(in: setup).isEmpty)
        return SettingsSearchIndex.results(for: searchText, state: state)
    }

    /// Batch 496 (REVIEW 2026-11-11 W13): pairing and the Watch's setup report.
    private var watchSetup: WatchSetupModel { WatchSetupModel.shared }

    /// Batch 490 (REVIEW 2026-11-11 N3): public pages for the About section.
    /// Batch 511: the feedback link moved to `SupportSettingsView`.
    private static let privacyPolicyURL = URL(string: "https://github.com/Juzzycooks/ShelfHead/blob/main/ShelfHead/AppStore/PRIVACY.md")!
    private static let licenceURL = URL(string: "https://github.com/Juzzycooks/ShelfHead/blob/main/LICENSE")!
    @State private var showsWhatsNew = false

    /// One About row: muted glyph, cream title, optional muted subtitle (IC-3).
    /// Batch 511: shared with `SupportSettingsView`.
    static func aboutRow(_ icon: String, _ title: LocalizedStringResource,
                         subtitle: LocalizedStringResource? = nil) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Color.shelfCream)
                if let subtitle {
                    Typo.supporting(Text(subtitle))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    /// D5 (design brief 2026-08-12): on iOS 26+, `ContentView`'s `modernTabs` puts
    /// a real `TabView` + `.tabViewBottomAccessory` in charge of the bottom of the
    /// screen, so the collision this originally forced `.navigationBarDrawer`
    /// to avoid (see the comment on `.searchable` below) no longer applies there —
    /// `.automatic` lets iOS 26's floating search field render as intended. Below
    /// iOS 26 (`legacyTabs`, the custom bar), the forced placement is unchanged.
    private var searchPlacement: SearchFieldPlacement {
        if #available(iOS 26.0, *) {
            return .automatic
        }
        return .navigationBarDrawer(displayMode: .always)
    }

    /// Critique 2026-10-06 (distill): one router (`SettingsDestinationView`) for the root
    /// menu and search, so a page can't be reached two different ways.
    private func destination(for page: SettingsPage, focusRow: String? = nil) -> some View {
        SettingsDestinationView(page: page, bottomInset: bottomInset, focusRow: focusRow)
    }

    private func categoryLink(_ page: SettingsPage, icon: String, subtitle: LocalizedStringResource?) -> some View {
        NavigationLink { destination(for: page) } label: {
            menuRow(icon, LocalizedStringResource(stringLiteral: page.title), subtitle: subtitle)
        }
    }

    // MARK: - Root groups (Batch 492, REVIEW 2026-11-11 N2)

    struct RootGroup: Identifiable, Equatable {
        let title: LocalizedStringResource
        let pages: [SettingsPage]
        var id: String { String(localized: title) }
        static func == (lhs: RootGroup, rhs: RootGroup) -> Bool { lhs.pages == rhs.pages && lhs.id == rhs.id }
    }

    /// The Settings root, as data so a test can pin it. No group has more than four rows. Server
    /// Tools is left out for an account that has none of the permissions its rows need.
    /// Batch 496 (REVIEW 2026-11-11 W13): Apple Watch joins Sharing & Services (the one group
    /// with room), shown only with a Watch paired or the Watch app installed.
    ///
    /// Batch 511 (owner: "the app feels cluttered"; HIG Settings, "Minimize the number of
    /// settings you offer"): Household, Kids & Profiles and Services take a row only once set
    /// up. Until then they are listed on one More Features row, last in Sharing & Services.
    /// When that group would hold More Features alone (no Watch, nothing set up) it is dropped
    /// and More Features ends the App group instead, so no group is one odd row. Recent Changes
    /// and Diagnostics moved to About › Support, so App is Appearance and System & Privacy.
    static func rootGroups(showsServerTools: Bool, showsAppleWatch: Bool = true,
                           setup: SettingsSetupState = .everything) -> [RootGroup] {
        let server: [SettingsPage] = [.account, .downloads]
            + (showsServerTools ? [.serverTools] : [])
            + (setup.kids ? [.kids] : [])
        var sharing: [SettingsPage] = (setup.household ? [.household] : [])
            + (setup.services ? [.services] : [])
            + (showsAppleWatch ? [.appleWatch] : [])
        var app: [SettingsPage] = [.appearance, .systemPrivacy]
        if !OptionalSettingsFeature.unset(in: setup).isEmpty {
            if sharing.isEmpty {
                app.append(.moreFeatures)
            } else {
                sharing.append(.moreFeatures)
            }
        }
        var groups = [
            RootGroup(title: "Server", pages: server),
            RootGroup(title: "Listening", pages: [.playback, .sleepTimer, .sound, .transcripts]),
        ]
        if !sharing.isEmpty {
            groups.append(RootGroup(title: "Sharing & Services", pages: sharing))
        }
        groups.append(RootGroup(title: "App", pages: app))
        return groups
    }

    private var showsServerTools: Bool {
        let user = authViewModel.currentUser
        return ServerToolsSettingsSection.isAvailable(canUpdateLibrary: user?.canUpdateLibrary == true,
                                                      canUpload: user?.canUpload == true)
    }

    @ViewBuilder
    private func rootRow(_ page: SettingsPage) -> some View {
        switch page {
        case .account:
            categoryLink(.account, icon: "person.crop.circle.fill",
                         subtitle: LocalizedStringResource(stringLiteral: authViewModel.username))  // user data, shown verbatim
        case .downloads:
            // Batch 266: one Downloads row (was two look-alike rows). Critique 2026-10-06
            // (distill): preferences and storage; the books themselves are on the Downloads
            // page, linked from there.
            categoryLink(.downloads, icon: "arrow.down.circle.fill", subtitle: "Preferences and storage")
        case .serverTools:
            categoryLink(.serverTools, icon: "wrench.and.screwdriver.fill",
                         subtitle: "Backups, Library Doctor, Upload")
        case .kids:
            categoryLink(.kids, icon: "figure.and.child.holdinghands",
                         subtitle: "Child accounts and the profile picker")
        case .playback:
            categoryLink(.playback, icon: "play.circle.fill", subtitle: "Speed, skips, Up Next")
        case .sleepTimer:
            categoryLink(.sleepTimer, icon: "moon.zzz.fill", subtitle: "Fade, bedtime window, shake")
        case .sound:
            categoryLink(.sound, icon: "speaker.wave.2.fill", subtitle: "Volume boost, bass, treble")
        case .transcripts:
            categoryLink(.transcripts, icon: "text.quote", subtitle: "On-device, search and captions")
        case .household:
            categoryLink(.household, icon: "person.2.fill", subtitle: "Recommendations and book clubs")
        case .services:
            // Batch 511: Reading Sites and Release Radar, one page.
            categoryLink(.services, icon: "books.vertical.fill", subtitle: "Reading sites and Release Radar")
        case .moreFeatures:
            // Batch 511: names what is waiting to be set up, so the row says what's behind it.
            categoryLink(.moreFeatures, icon: "square.grid.2x2",
                         subtitle: .verbatim(OptionalSettingsFeature.summary(of: OptionalSettingsFeature.unset(in: setup))))
        case .appleWatch:
            // Batch 496 (REVIEW 2026-11-11 W13): the row says whether this account is set up there.
            categoryLink(.appleWatch, icon: "applewatch",
                         subtitle: AppleWatchSettingsSection.headline(for: watchSetup.status))
        case .appearance:
            categoryLink(.appearance, icon: "circle.lefthalf.filled", subtitle: "Theme, accent colour")
        case .systemPrivacy:
            categoryLink(.systemPrivacy, icon: "lock.shield", subtitle: "Spotlight, iCloud, reminders")
        case .featuresTips, .support, .recentChanges, .diagnostics, .readingSites, .releaseRadar:
            // Not root rows. Features & Tips and Support are in the About section below;
            // Batch 511 moved Recent Changes and Diagnostics into Support, and Reading Sites and
            // Release Radar are the two sections of Services.
            EmptyView()
        }
    }

    /// Height reserved so the last row clears the floating mini-player + tab bar.
    private var bottomClearance: CGFloat {
        bottomBarClearance(bottomInset: bottomInset, hasMiniPlayer: playerViewModel.currentBook != nil)
    }

    // MARK: - Root menu

    // Code review fix (26 August 2026): this used to supply its own `NavigationStack`
    // here — the only tab root that did. `HomeView`/`LibraryView` both explicitly
    // document the opposite convention ("NavigationStack is provided by the caller"),
    // and the legacy tab path (`ContentView.legacyTabs`) already respects that,
    // mounting this view bare. But `ContentView.modernTabs` (iOS 26+) wraps it in
    // `NavigationStack(path: $settingsPath) { SettingsView() }` regardless — so on
    // iOS 26 there were two nested stacks. Every `NavigationLink` in this file pushed
    // onto the INNER one (this file's own, now removed), leaving `settingsPath` (the
    // outer one) permanently empty — which meant re-tapping the Settings tab while
    // several pages deep did nothing on iOS 26, unlike every other tab. Removed;
    // `ContentView.modernTabs`'s `NavigationStack(path: $settingsPath)` is now the
    // only stack, on both tab paths.
    var body: some View {
            ZStack {
                Color.shelfBackground
                    .ignoresSafeArea()

                List {
                    // While searching, show only matches (each deep-links straight into
                    // the page that setting lives on) instead of the normal category
                    // menu — searching and browsing are different intents, and mixing
                    // both in one scroll view just makes search results harder to scan.
                    // Critique 2026-10-06 (clarify): a query of only spaces isn't a search.
                    if SettingsSearchIndex.isSearching(searchText) {
                        Section {
                            if searchResults.isEmpty {
                                Text("No settings found for \u{201C}\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}")
                                    .font(.subheadline)
                                    .foregroundStyle(Color.shelfMuted)
                            } else {
                                // Critique 2026-10-06 (clarify): each result opens its page
                                // scrolled to the row it names, highlighted for a moment.
                                ForEach(searchResults) { entry in
                                    NavigationLink(destination: destination(for: entry.page, focusRow: entry.row)) {
                                        // Critique 2026-10-06 (clarify): the page the
                                        // result opens, as its subtitle.
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .foregroundStyle(Color.shelfCream)
                                            Typo.supporting(Text(entry.page.title))
                                                .foregroundStyle(Color.shelfMuted)
                                        }
                                        .accessibilityElement(children: .combine)
                                    }
                                }
                            }
                        } header: {
                            RetroSectionHeader(title: "Search Results")
                        }
                        .listRowBackground(Color.shelfCard)
                    } else {
                    // Batch 492 (REVIEW 2026-11-11 N2): four groups of at most four rows, by what
                    // the user is deciding (`rootGroups`): the server and who uses it, how books
                    // play, what is shared or looked up elsewhere, and how the app itself behaves.
                    // Earlier history: Critique 2026-10-06 (distill) split "Playback & Appearance"
                    // into five pages; P-7 (REVIEW_2026-09-14_DESIGN.md) → the tiles carry no amber
                    // `tint`, `menuRow`'s quiet tile is the default (DESIGN.md, One Light Rule).
                    ForEach(Self.rootGroups(showsServerTools: showsServerTools,
                                            showsAppleWatch: watchSetup.showsSettingsPage,
                                            setup: setup)) { group in
                        Section {
                            ForEach(group.pages, id: \.self) { page in
                                rootRow(page)
                            }
                        } header: {
                            RetroSectionHeader(title: group.title)
                        }
                        .listRowBackground(Color.shelfCard)
                    }

                    aboutSection
                    }
                }
                .scrollContentBackground(.hidden)
                // Batch 504: a 720pt column on iPad; the List (and scrolling) still fills the pane.
                .readableListColumn()
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: bottomClearance)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            // Batch 482: lets the app push a page by value (an accepted household invite opens Household).
            .navigationDestination(for: SettingsPage.self) { destination(for: $0) }
            // iOS 26 changed the default `.searchable` placement to a floating field
            // near the bottom of the screen (its own new "unified search" pattern,
            // e.g. Maps/Photos). Below iOS 26, this app's custom floating mini-player
            // + tab pill (anchored via a `safeAreaInset` one level up in
            // `MainTabView`'s `legacyTabs`) has no way to coordinate with that — the
            // two floating bottom elements collided, with the search field ending up
            // rendered underneath/behind the custom bar instead of reachable, hence
            // `searchPlacement` forcing `.navigationBarDrawer(displayMode: .always)`
            // there (the classic top-of-nav-bar position, matching every other search
            // field in this app — Library, narrator browse). On iOS 26+, `MainTabView`
            // now uses a real `TabView` + `.tabViewBottomAccessory` (`modernTabs`,
            // D5), which the system DOES know how to coordinate with, so
            // `searchPlacement` reverts to `.automatic` there instead.
            .searchable(text: $searchText, placement: searchPlacement, prompt: "Search Settings")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // Critique 2026-10-06 (typeset): was a bare system(size: 18); nearest
                    // existing role is `cardTitle` (17 semibold rounded, .headline-relative).
                    Typo.cardTitle(Text("Settings"))
                        .foregroundStyle(Color.shelfCream)
                }
            }
            .task {
                watchSetup.refresh()   // Batch 496 (W13)
                await authViewModel.loadAccounts()
            }
            // Batch 511: read on every appearance, so a feature set up on its page has its own
            // row when the root shows again, and More Features no longer lists it.
            .onAppear { setup = .current() }
            .reexpandsTabBarOnAppear()
    }

    // MARK: - About (inline on the root menu)

    private var aboutSection: some View {
        Section {
            // Stage 6 (REDESIGN_PROPOSAL_2026-08-26.md §10, §7c): the "cheap half" of
            // this app's discoverability answer — see `FeaturesTipsView`'s own doc
            // comment.
            NavigationLink { destination(for: .featuresTips) } label: {
                HStack {
                    // IC-3 (docs/visual-design-review.md, Round V1): every About row is
                    // `shelfMuted`, so none reads as an unexplained "active" icon.
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.shelfMuted)
                        .frame(width: 24)
                    Text("Features & Tips")
                        .foregroundStyle(Color.shelfCream)
                }
            }

            // Batch 490 (REVIEW 2026-11-11 N3): this release's notes, on demand.
            Button {
                showsWhatsNew = true
            } label: {
                Self.aboutRow("gift", "What’s New")
            }
            .sheet(isPresented: $showsWhatsNew) {
                WhatsNewSheet()
            }

            // Batch 511: Share Feedback Report and Send Feedback moved into Support, with Recent
            // Changes and Diagnostics from the root list. Each page and action is unchanged.
            NavigationLink { destination(for: .support) } label: {
                Self.aboutRow("lifepreserver", "Support", subtitle: "Recent changes, diagnostics and feedback")
            }

            Link(destination: Self.privacyPolicyURL) {
                Self.aboutRow("hand.raised", "Privacy Policy")
            }
            .accessibilityHint("Opens in Safari")
            Link(destination: Self.licenceURL) {
                Self.aboutRow("doc.text", "Licence", subtitle: "Open source under the MIT Licence")
            }
            .accessibilityHint("Opens in Safari")

            // ASO pass (AppStoreListing.md, 14 Sep 2026): only rendered once
            // `ReviewPromptManager.appStoreID` is filled in from App Store Connect —
            // `writeReviewURL` returns `nil` for the placeholder `nil` ID, so a
            // dead/placeholder link can never ship.
            if let url = ReviewPromptManager.writeReviewURL(appStoreID: ReviewPromptManager.appStoreID) {
                Link(destination: url) {
                    HStack {
                        Image(systemName: "star")
                            .foregroundStyle(Color.shelfMuted)
                            .frame(width: 24)
                        Text("Rate ShelfHead")
                            .foregroundStyle(Color.shelfCream)
                        Spacer()
                    }
                }
                .accessibilityLabel("Rate ShelfHead on the App Store")
            }
        } header: {
            RetroSectionHeader(title: "About")
        } footer: {
            // Critique 2026-10-06 (distill): the Version and "ShelfHead for
            // Audiobookshelf" rows were two non-interactive rows (one with a decorative
            // amber glyph); one footer line says both.
            Typo.supporting(Text("ShelfHead for Audiobookshelf \u{00B7} Version \(Self.appVersion)"))
                .foregroundStyle(Color.shelfMuted)
                .textSelection(.enabled)
        }
        .listRowBackground(Color.shelfCard)
    }
}

// MARK: - Optional features (Batch 511)

/// Batch 511: which optional features this device has set up. Pure, so the root's rows and the
/// More Features list can be pinned by a test (`Batch511SettingsDeclutterTests`); `current()`
/// reads the live state.
struct SettingsSetupState: Equatable {
    /// In a household (owner or member), or a household notice is waiting to be read
    /// (an invite just accepted, or removed from one).
    var household = false
    /// At least one child profile, or the profile picker is on.
    var kids = false
    /// Hardcover connected, or a Want to Read list imported.
    var readingSites = false
    /// Release Radar switched on.
    var releaseRadar = false

    /// The Services page takes its root row when either of its two sections is in use.
    var services: Bool { readingSites || releaseRadar }

    static let nothing = SettingsSetupState()
    static let everything = SettingsSetupState(household: true, kids: true, readingSites: true, releaseRadar: true)

    @MainActor
    static func current(defaults: UserDefaults = .standard) -> SettingsSetupState {
        let household = HouseholdStore.shared
        return SettingsSetupState(
            household: household.isInHousehold || household.notice != nil,
            kids: KidProfileStore(defaults: defaults).hasAnyKid
                || defaults.bool(forKey: SettingsKeys.showProfilePickerAtLaunch),
            readingSites: defaults.bool(forKey: SettingsKeys.readingSiteConnected) || !WantToReadStore.load().isEmpty,
            releaseRadar: defaults.bool(forKey: SettingsKeys.releaseRadarEnabled))
    }
}

/// Batch 511: one row on Settings › More Features. Each opens the same page it always did
/// (Reading Sites and Release Radar open their section of Services).
enum OptionalSettingsFeature: CaseIterable, Identifiable {
    case household, kids, readingSites, releaseRadar

    var id: Self { self }

    var page: SettingsPage {
        switch self {
        case .household: return .household
        case .kids: return .kids
        case .readingSites: return .readingSites
        case .releaseRadar: return .releaseRadar
        }
    }

    var icon: String {
        switch self {
        case .household: return "person.2.fill"
        case .kids: return "figure.and.child.holdinghands"
        case .readingSites: return "books.vertical.fill"
        case .releaseRadar: return "calendar.badge.clock"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .household: return "Household"
        case .kids: return "Kids & Profiles"
        case .readingSites: return "Reading Sites"
        case .releaseRadar: return "Release Radar"
        }
    }

    /// One line on what it does. Reuses the Features & Tips sentences these rows replace.
    var detail: LocalizedStringResource {
        switch self {
        case .household: return "Share recommendations and run book clubs with family and friends over iCloud."
        case .kids: return "Child accounts and the profile picker"
        case .readingSites: return "Sync with Hardcover, or import and export Goodreads and StoryGraph lists."
        case .releaseRadar: return "Opt in to hear when the next book in a series you follow is announced."
        }
    }

    /// What More Features lists for this state, in this order. Reading Sites and Release Radar
    /// share the Services page, so once either is in use Services has a root row and both
    /// leave this list.
    static func unset(in state: SettingsSetupState) -> [OptionalSettingsFeature] {
        allCases.filter { feature in
            switch feature {
            case .household: return !state.household
            case .kids: return !state.kids
            case .readingSites, .releaseRadar: return !state.services
            }
        }
    }

    /// The More Features row's subtitle: the names, joined for the current language.
    static func summary(of features: [OptionalSettingsFeature]) -> String {
        ListFormatter.localizedString(byJoining: features.map { String(localized: $0.title) })
    }
}

/// Batch 511: Settings › More Features. The list is read when the page appears, not live, so a
/// feature set up on the page it pushed doesn't pull the row out from under it; coming back
/// re-reads it.
struct MoreFeaturesSettingsView: View {
    var bottomInset: CGFloat = 0
    var focusRow: String? = nil
    @State private var features: [OptionalSettingsFeature] = []
    @State private var didLoad = false

    var body: some View {
        SettingsCategoryPage(title: .verbatim(SettingsPage.moreFeatures.title), bottomInset: bottomInset, focusRow: focusRow) {
            Section {
                if didLoad && features.isEmpty {
                    Typo.supporting(Text("Everything here is set up."))
                        .foregroundStyle(Color.shelfMuted)
                        .settingsRowAnchor(SettingsRow.moreFeatures)
                }
                ForEach(features) { feature in
                    NavigationLink {
                        SettingsDestinationView(page: feature.page, bottomInset: bottomInset)
                    } label: {
                        menuRow(feature.icon, feature.title, subtitle: feature.detail)
                    }
                    .settingsRowAnchor(ifPresent: feature == features.first ? SettingsRow.moreFeatures : nil)
                }
            } footer: {
                Typo.supporting(Text("Each one gets its own row in Settings once it’s set up."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)
        }
        .onAppear {
            features = OptionalSettingsFeature.unset(in: .current())
            didLoad = true
        }
    }
}

// MARK: - Support (Batch 511)

/// Batch 511: About › Support. Recent Changes and Diagnostics (from the root's App group) and
/// the two feedback rows (from About), so the root list holds only settings. Each destination
/// and action is the same as before.
struct SupportSettingsView: View {
    var bottomInset: CGFloat = 0
    var focusRow: String? = nil
    @Environment(AuthViewModel.self) private var authViewModel

    // Computed once (in `.task`), not inline in `body` — `ShareLink(item:)` evaluates
    // its `item` argument on every render of the containing view, so calling
    // `ShelfLog.exportDiagnostics()` there directly re-assembled and re-redacted the
    // whole report (including scanning the in-memory log buffer) every time ANY
    // `@AppStorage` toggle anywhere in Settings changed, not just when the user
    // actually taps Export.
    /// Batch 493 (N3): the report being shared; built when the row is tapped.
    @State private var diagnosticsShare: DiagnosticsShare?
    @State private var isBuildingDiagnostics = false

    /// Batch 490 (REVIEW 2026-11-11 N3): where to report a problem.
    private static let issuesURL = URL(string: "https://github.com/Juzzycooks/ShelfHead/issues/new")!

    /// Batch 493 (N3): the server's version from `/status`, or nil when it can't be reached.
    private static func fetchServerVersion(rawURL: String) async -> String? {
        guard !rawURL.isEmpty else { return nil }
        let result = await ReachabilityStore.testConnection(rawURL: rawURL)
        return result.serverStatus?.serverVersion
    }

    var body: some View {
        SettingsCategoryPage(title: .verbatim(SettingsPage.support.title), bottomInset: bottomInset, focusRow: focusRow) {
            Section {
                NavigationLink {
                    SettingsDestinationView(page: .recentChanges, bottomInset: bottomInset)
                } label: {
                    menuRow("arrow.uturn.backward.circle", "Recent Changes", subtitle: "Undo a position change")
                }
                NavigationLink {
                    SettingsDestinationView(page: .diagnostics, bottomInset: bottomInset)
                } label: {
                    menuRow("stethoscope", "Diagnostics", subtitle: "Server and download health")
                }
            }
            .listRowBackground(Color.shelfCard)

            Section {
                // Batch 493 (N3): the short, redacted `FeedbackDiagnostics` report, not the raw log.
                // Built on tap, so the one `/status` request for the server version is made only
                // when the listener asks to share, not every time Settings opens.
                Button {
                    guard !isBuildingDiagnostics else { return }
                    isBuildingDiagnostics = true
                    Task {
                        let serverURL = authViewModel.serverURL
                        let serverVersion = await Self.fetchServerVersion(rawURL: serverURL)
                        diagnosticsShare = DiagnosticsShare(text: FeedbackDiagnostics.report(serverVersion: serverVersion,
                                                                                            serverURL: serverURL))
                        isBuildingDiagnostics = false
                    }
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(Color.shelfMuted)
                            .frame(width: 24)
                        // Batch 505 (scan 2026-12-11 S7): was "Share Diagnostics", which read as
                        // part of the unrelated Diagnostics page. This shares the short, redacted
                        // report to paste into feedback.
                        Text("Share Feedback Report")
                            .foregroundStyle(Color.shelfCream)
                        Spacer()
                        if isBuildingDiagnostics { ProgressView() }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Share Feedback Report")
                .sheet(item: $diagnosticsShare) { share in
                    ActivityView(items: [share.text])
                }
                .settingsRowAnchor(SettingsRow.feedbackReport)

                // Batch 490 (REVIEW 2026-11-11 N3): opens in Safari.
                Link(destination: Self.issuesURL) {
                    HStack {
                        SettingsView.aboutRow("exclamationmark.bubble", "Send Feedback",
                                              subtitle: "Opens a GitHub issue. You can paste in a feedback report; it leaves out your server address.")
                        Image(systemName: "arrow.up.right")
                            .scaledFont(13, relativeTo: .footnote)
                            .foregroundStyle(Color.shelfMuted)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityHint("Opens in Safari")
                .settingsRowAnchor(SettingsRow.sendFeedback)
            } header: {
                RetroSectionHeader(title: "Feedback")
            }
            .listRowBackground(Color.shelfCard)
        }
    }
}

#Preview {
    SettingsView()
        .environment(AuthViewModel())
        .environment(PlayerViewModel())
}

// MARK: - Feedback diagnostics (Batch 493, REVIEW 2026-11-11 N3)

/// The plain-text report behind About › Share Feedback Report (Batch 505; was Share Diagnostics). It is short on purpose: the app and
/// iOS versions, the device model, the server version and a handful of setting states. It has no
/// log lines, no account or server details beyond the version, and every value is passed through
/// `ShelfLog.redact` and has any host replaced by "your server", so it is safe to paste into a
/// public GitHub issue. Pure and parameterised, so a test can pin it.
enum FeedbackDiagnostics {
    /// The setting states included, as (label, defaults key). Booleans print On/Off, a missing
    /// value prints "default".
    static let settingKeys: [(String, String)] = [
        ("Wi-Fi only downloads", SettingsKeys.wifiOnlyDownloads),
        ("Download while charging", SettingsKeys.downloadWhileCharging),
        ("Auto-download Continue Listening", SettingsKeys.autoDownloadContinueListening),
        ("Auto-delete finished", SettingsKeys.autoDeleteFinished),
        ("Stream on cellular", SettingsKeys.allowCellularStreaming),
        ("Token in stream URL", SettingsKeys.streamWithURLToken),
        // Batch 505 (scan 2026-12-11 S1): the setting's one name (was "Stay signed in (password stored)").
        ("Remember password", SettingsKeys.storePassword),
        ("Smart rewind", SettingsKeys.smartRewind),
        ("Autoplay next", SettingsKeys.autoplayNext),
        ("Auto-continue series", SettingsKeys.autoContinueSeries),
        ("Transcripts", SettingsKeys.transcriptsEnabled),
        ("Live Activities", SettingsKeys.liveActivities),
        ("Spotlight indexing", SettingsKeys.spotlightIndexing),
        ("Default speed", SettingsKeys.defaultPlaybackSpeed),
    ]

    /// Replaces any `http(s)://host[:port]` and the given server's bare host with "your server".
    static func scrubHosts(_ input: String, serverURL: String) -> String {
        var result = input
        if let regex = try? NSRegularExpression(pattern: #"https?://[^/\s"']+"#) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "your server")
        }
        let trimmed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        if let url = URL(string: candidate), let host = url.host, !host.isEmpty {
            if let port = url.port {
                result = result.replacingOccurrences(of: "\(host):\(port)", with: "your server")
            }
            result = result.replacingOccurrences(of: host, with: "your server")
        }
        return result
    }

    /// "iPhone16,2" style identifier; the simulator reports its host model, which is fine.
    static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    static func stateText(_ value: Any?) -> String {
        switch value {
        case let number as NSNumber:
            // UserDefaults hands booleans back as NSNumber; 1.0 must not read as "On".
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "On" : "Off" }
            return number.stringValue
        case let text as String: return text
        default: return "default"
        }
    }

    /// Builds the report. `settings` is (label, value text) pairs; pass `currentSettings()` live.
    static func report(appVersion: String, build: String, osVersion: String, deviceModel: String,
                       serverVersion: String?, serverURL: String, settings: [(String, String)],
                       now: Date = Date()) -> String {
        var lines = [
            "ShelfHead feedback diagnostics",
            "App: \(appVersion) (\(build))",
            "iOS: \(osVersion)",
            "Device: \(deviceModel)",
            "Audiobookshelf server: \(serverVersion ?? "unknown")",
            "Generated: \(ISO8601DateFormatter().string(from: now))",
            "",
            "Settings:",
        ]
        lines += settings.map { "\($0.0): \($0.1)" }
        lines += ["", "Left out on purpose: your server address, account, tokens and passwords, and the app log."]
        return scrubHosts(ShelfLog.redact(lines.joined(separator: "\n")), serverURL: serverURL)
    }

    static func currentSettings(_ defaults: UserDefaults = .standard) -> [(String, String)] {
        settingKeys.map { ($0.0, stateText(defaults.object(forKey: $0.1))) }
    }

    /// The live report for this device.
    static func report(serverVersion: String?, serverURL: String) -> String {
        let info = Bundle.main.infoDictionary
        return report(appVersion: info?["CFBundleShortVersionString"] as? String ?? "?",
                      build: info?["CFBundleVersion"] as? String ?? "?",
                      osVersion: UIDevice.current.systemVersion,
                      deviceModel: deviceModel,
                      serverVersion: serverVersion, serverURL: serverURL,
                      settings: currentSettings())
    }
}

/// Batch 493 (N3): a built diagnostics report waiting for the share sheet.
struct DiagnosticsShare: Identifiable {
    let id = UUID()
    let text: String
}

// MARK: - Apple Watch (Batch 496, REVIEW 2026-11-11 W13)

/// Settings › Apple Watch: whether this account is set up on the Watch, a way to send it
/// the sign-in, and what the Watch does by itself versus as a remote. Routed by
/// `SettingsDestinationView` inside a `SettingsCategoryPage`. The Watch's own preference
/// (Play On) lives in Settings on the Watch; the phone has no Watch preferences to gather.
struct AppleWatchSettingsSection: View {
    private var model: WatchSetupModel { WatchSetupModel.shared }

    /// The root row's subtitle and the status row's title.
    static func headline(for status: WatchSetupStatus) -> LocalizedStringResource {
        switch status {
        case .unknown: return "Open ShelfHead on your Watch to check"
        case .notSetUp: return "Not set up"
        case .signedOutOnPhone: return "Signed out on iPhone"
        case .thisAccount(let isBorrowed): return isBorrowed ? "Set up for a short while" : "Set up with this account"
        case .ownSignInSameServer: return "Signed in on the Watch"
        case .otherAccount: return "Set up with another account"
        case .expired: return "Sign-in expired"
        }
    }

    private static func detail(for status: WatchSetupStatus) -> LocalizedStringResource {
        switch status {
        case .unknown:
            return "The Watch tells this iPhone whether it’s signed in once ShelfHead runs there."
        case .notSetUp:
            return "The Watch works as a remote for this iPhone. Set it up to play there on its own."
        case .signedOutOnPhone:
            return "Switching accounts or signing out on this iPhone signed the Watch out too."
        case .thisAccount(let isBorrowed):
            return isBorrowed
                ? "This account signs in with single sign-on, so the Watch borrows this iPhone’s sign-in, which lasts about an hour. It asks again when your iPhone is nearby."
                : "The Watch can play this account’s books without your iPhone."
        case .ownSignInSameServer:
            return "Someone signed in on the Watch itself, on this account’s server."
        case .otherAccount:
            return "The Watch is playing from an account that isn’t the one on this iPhone now."
        case .expired:
            return "The Watch’s sign-in ran out. Send it a new one, or sign in on the Watch."
        }
    }

    private var actionTitle: LocalizedStringResource {
        switch model.status {
        case .unknown, .notSetUp, .signedOutOnPhone: return "Set Up Watch"
        default: return "Send Sign-In to Watch"
        }
    }

    var body: some View {
        let status = model.status
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(for: status))
                    .foregroundStyle(Color.shelfCream)
                Typo.supporting(Text(Self.detail(for: status)))
                    .foregroundStyle(Color.shelfMuted)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .settingsRowAnchor(SettingsRow.watchStatus)

            if status.offersSignIn {
                Button {
                    model.sendSignInToWatch()
                } label: {
                    settingRow("applewatch.radiowaves.left.and.right", actionTitle)
                }
                .disabled(!model.isReachable)
                .accessibilityHint("Sends this account’s sign-in to ShelfHead on your Watch")
                switch model.offerState {
                case .sent:
                    SettingsCaption(text: "Sent. Check your Watch.")
                case .failed:
                    SettingsCaption(text: "Couldn’t reach the Watch. Open ShelfHead on it and try again.")
                case .idle:
                    if !model.isReachable {
                        SettingsCaption(text: "Open ShelfHead on your Watch first. It can also sign in on its own from its Settings.")
                    }
                }
            }

            // Batch 499 (REVIEW 2026-11-11 F30): an SSO account's Watch would otherwise borrow
            // this iPhone's one-hour token. A second browser sign-in gives it a session of its own.
            if WatchSetupModel.offersOwnSignIn(usesSingleSignOn: model.usesSingleSignOn, status: status) {
                Button {
                    Task { await model.giveWatchOwnSignIn() }
                } label: {
                    settingRow("person.badge.key", "Give Apple Watch Its Own Sign-In")
                }
                .disabled(!model.isReachable || model.ownSignInState == .working)
                .accessibilityHint("Signs in again with single sign-on so the Watch keeps its own session")
                switch model.ownSignInState {
                case .sent:
                    SettingsCaption(text: "Signed in. Check your Watch.")
                case .cancelled:
                    SettingsCaption(text: "Sign-in cancelled.")
                case .failed:
                    SettingsCaption(text: "Couldn’t give the Watch its own sign-in. Open ShelfHead on it and try again.")
                case .idle, .working:
                    SettingsCaption(text: "Your account uses single sign-on, so the Watch only borrows this iPhone’s sign-in. Signing in once more here gives it one of its own that lasts without the iPhone.")
                }
            }
        } header: {
            RetroSectionHeader(title: "On Your Watch")
        } footer: {
            Typo.supporting(Text("Switching accounts or signing out on this iPhone signs the Watch out too. It doesn’t sign back in by itself, so it never picks up an account you didn’t choose for it."))
                .foregroundStyle(Color.shelfMuted)
        }
        .listRowBackground(Color.shelfCard)

        Section {
            capabilityRow(icon: "applewatch", title: "On its own",
                          detail: "Once it’s set up, the Watch plays books you’ve downloaded to it, or streams over Wi-Fi or cellular, with your iPhone left behind.")
                .settingsRowAnchor(SettingsRow.watchCapabilities)
            capabilityRow(icon: "iphone.radiowaves.left.and.right", title: "As a remote",
                          detail: "With your iPhone nearby, it controls what’s playing on the iPhone: play and pause, skips, chapters, speed, the sleep timer and bookmarks. No setup needed.")
            capabilityRow(icon: "gearshape", title: "Play On",
                          detail: "Choose where the Watch plays in Settings on the Watch: Automatic, iPhone or This Watch.")
        } header: {
            RetroSectionHeader(title: "What the Watch Can Do")
        }
        .listRowBackground(Color.shelfCard)
        .task { model.refresh(); await model.refreshAccountKind() }
    }

    private func capabilityRow(icon: String, title: LocalizedStringResource, detail: LocalizedStringResource) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .scaledFont(16, relativeTo: .body)
                .foregroundStyle(Color.shelfMuted)
                .frame(minWidth: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Color.shelfCream)
                Typo.supporting(Text(detail))
                    .foregroundStyle(Color.shelfMuted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
