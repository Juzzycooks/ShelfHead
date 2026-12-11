import SwiftUI

/// Batch 441: Settings > Server > Library Doctor. Scans the selected library for duplicates, missing
/// covers, series numbering problems and chapter problems, and offers confirmed fixes through the
/// Audiobookshelf API. Nothing is ever deleted. Only for admins or users with the update permission.
struct LibraryDoctorView: View {
    var bottomInset: CGFloat = 0
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(AuthViewModel.self) private var authViewModel
    @Environment(LibraryViewModel.self) private var libraryViewModel

    @State private var model: LibraryDoctorViewModel?
    @State private var selected: DoctorFinding?

    private var bottomClearance: CGFloat {
        bottomBarClearance(bottomInset: bottomInset, hasMiniPlayer: playerViewModel.currentBook != nil)
    }

    var body: some View {
        Group {
            if let model { content(model) } else { LoadingView("Checking access\u{2026}") }
        }
        .background(Color.shelfBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { Color.clear.frame(height: bottomClearance) }
        .navigationTitle("Library Doctor")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if model == nil {
                let created = LibraryDoctorViewModel(libraryId: libraryViewModel.selectedLibrary?.id)
                model = created
                created.start(user: authViewModel.currentUser)
            }
        }
        .onDisappear { model?.cancel() }
        .tint(Color.shelfAmberText)
        .systemChromeTint()
        .reexpandsTabBarOnAppear()
    }

    @ViewBuilder
    private func content(_ model: LibraryDoctorViewModel) -> some View {
        switch model.phase {
        case .idle, .checkingAccess:
            LoadingView("Checking access\u{2026}")
        case .notPermitted:
            EmptyStateView(icon: "lock.shield", title: LocalizedStringResource("Admins only"),
                           subtitle: LocalizedStringResource("Library Doctor needs a server admin, or an account that is allowed to update items."))
        case .scanning(let loaded, let total):
            VStack(spacing: 16) {
                if total > 0 {
                    ProgressView(value: Double(loaded), total: Double(total)).shelfSpinner()
                        .padding(.horizontal, 40)
                    Text("Scanning \(loaded) of \(total) books\u{2026}")
                        .foregroundStyle(Color.shelfMuted)
                } else {
                    ProgressView().shelfSpinner()
                    Text("Scanning library\u{2026}").foregroundStyle(Color.shelfMuted)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            // Batch 490 (REVIEW 2026-11-11 V4): the empty state's own action button, not a
            // Retry overlaid at the bottom of the screen.
            EmptyStateView(icon: "exclamationmark.triangle", title: LocalizedStringResource("Couldn’t scan the library"),
                           subtitle: .verbatim(message),
                           actionTitle: LocalizedStringResource("Retry")) { model.start(user: authViewModel.currentUser) }
        case .ready:
            if model.findings.isEmpty {
                EmptyStateView(icon: "checkmark.seal", title: LocalizedStringResource("Nothing to fix"),
                               subtitle: LocalizedStringResource("No duplicates, missing covers, series or chapter problems were found."),
                               actionTitle: LocalizedStringResource("Scan Again")) { model.rescan() }
            } else {
                list(model)
            }
        }
    }

    private func list(_ model: LibraryDoctorViewModel) -> some View {
        List {
            Section {
                Typo.supporting(Text("\(model.findings.count) things to look at across \(model.scannedCount) books. Nothing is changed until you confirm, and nothing is ever deleted."))
                    .foregroundStyle(Color.shelfMuted)
                Button("Scan Again") { model.rescan() }
            }
            .listRowBackground(Color.shelfCard)

            ForEach(model.grouped, id: \.kind) { group in
                Section {
                    ForEach(group.findings) { finding in
                        Button { selected = finding } label: { row(finding, model) }
                            .buttonStyle(.plain)
                    }
                } header: {
                    HStack {
                        RetroSectionHeader(title: Self.title(group.kind))
                        Spacer()
                        Text(verbatim: "\(group.findings.count)").foregroundStyle(Color.shelfMuted)
                    }
                }
                .listRowBackground(Color.shelfCard)
            }
        }
        .scrollContentBackground(.hidden)
        .readableListColumn()   // Batch 504: 720pt column on iPad
        .sheet(item: $selected) { finding in
            LibraryDoctorFindingSheet(finding: finding, model: model)
        }
    }

    private func row(_ finding: DoctorFinding, _ model: LibraryDoctorViewModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: finding.severity == .warning ? "exclamationmark.circle" : "info.circle")
                .foregroundStyle(finding.severity == .warning ? Color.shelfAmberText : Color.shelfMuted)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: finding.subject).foregroundStyle(Color.shelfCream)
                Typo.supporting(Self.summary(finding)).foregroundStyle(Color.shelfMuted)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.shelfMuted)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    static func title(_ kind: DoctorFindingKind) -> LocalizedStringResource {
        switch kind {
        case .duplicate: return "Possible Duplicates"
        case .missingCover: return "Missing Covers"
        case .seriesMissingSequence: return "Series: No Number"
        case .seriesDuplicateSequence: return "Series: Repeated Number"
        case .seriesGap: return "Series: Gaps"
        case .badChapters: return "Chapters"
        }
    }

    static func summary(_ finding: DoctorFinding) -> Text {
        switch finding.detail {
        case .duplicate(let reason, _):
            switch reason {
            case .asin: return Text("\(finding.itemIds.count) books share an ASIN")
            case .isbn: return Text("\(finding.itemIds.count) books share an ISBN")
            case .titleAndAuthor: return Text("\(finding.itemIds.count) books share title and author")
            }
        case .missingCover: return Text("No cover image")
        case .seriesMissingSequence(let series): return Text("Has no number in \(series)")
        case .seriesDuplicateSequence(let series, let sequence):
            return Text("\(finding.itemIds.count) books are #\(SeriesSequenceFormat.string(sequence)) in \(series)")
        case .seriesGap(_, let missing):
            return Text("No book numbered \(missing.map(String.init).joined(separator: ", "))")
        case .badChapters(let issues):
            return Text(chapterIssueText(issues))
        }
    }

    static func chapterIssueText(_ issues: [ChapterHealthIssue]) -> String {
        issues.compactMap { issue -> String? in
            switch issue {
            case .none: return String(localized: "No chapters")
            case .single: return String(localized: "Only one chapter")
            case .overlong: return String(localized: "A chapter is over 3 hours")
            case .dropped: return String(localized: "Some chapters couldn\u{2019}t be read")
            }
        }.joined(separator: ". ")
    }
}

// MARK: - Finding sheet

struct LibraryDoctorFindingSheet: View {
    let finding: DoctorFinding
    let model: LibraryDoctorViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var sequenceText = ""
    @State private var pending: LibraryDoctorViewModel.PendingChange?
    @State private var done = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Typo.supporting(LibraryDoctorView.summary(finding)).foregroundStyle(Color.shelfCream)
                    if case .seriesGap = finding.detail {
                        Typo.supporting(Text("This is only a heads-up. Renumbering books would break their real order."))
                            .foregroundStyle(Color.shelfMuted)
                    }
                    if case .duplicate = finding.detail {
                        Typo.supporting(Text("Library Doctor never deletes anything. Open each book to decide what to keep."))
                            .foregroundStyle(Color.shelfMuted)
                    }
                }
                .listRowBackground(Color.shelfCard)

                Section {
                    ForEach(finding.itemIds, id: \.self) { id in
                        if let item = model.item(id) {
                            NavigationLink { BookDetailView(item: item) } label: {
                                Text(verbatim: model.title(id)).foregroundStyle(Color.shelfCream)
                            }
                        } else {
                            Text(verbatim: model.title(id)).foregroundStyle(Color.shelfCream)
                        }
                    }
                } header: { RetroSectionHeader(title: "Books") }
                .listRowBackground(Color.shelfCard)

                fixSection
                    .listRowBackground(Color.shelfCard)

                lookUpSection
                    .listRowBackground(Color.shelfCard)

                if let error = model.actionError {
                    // Batch 490 (REVIEW 2026-11-11 V4): DESIGN.md orange rule, orange glyph
                    // beside a cream sentence (was red text).
                    Section {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.shelfOrange)
                                .frame(width: 20)
                                .accessibilityHidden(true)
                            Typo.supporting(Text(verbatim: error))
                                .foregroundStyle(Color.shelfCream)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .listRowBackground(Color.shelfCard)
                }
            }
            .scrollContentBackground(.hidden)
            .readableListColumn()   // Batch 504: 720pt column on iPad
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle(Text(LibraryDoctorView.title(finding.kind)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Batch 490 (REVIEW 2026-11-11 V1): the shared close button (system ✕ on iOS 26).
                ToolbarItem(placement: .confirmationAction) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)
            }
            .alert(Text("Apply This Change?"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
                Button("Apply") {
                    guard let change = pending else { return }
                    pending = nil
                    Task { if await model.apply(change) { done = true } }
                }
                Button("Cancel", role: .cancel) { pending = nil }
            } message: {
                if let p = pending { Text(verbatim: "\(p.title)\n\(p.before)  \u{2192}  \(p.after)") }
            }
        }
        .tint(Color.shelfAmberText)
        .systemChromeTint()
        .onAppear {
            model.actionError = nil
            sequenceText = model.proposedSequence(for: finding)
        }
    }

    /// Batch 499 (REVIEW 2026-11-11 F10): match from a metadata provider, and (for chapter findings) find
    /// chapters online. Both push a screen that previews before anything is written; the shared
    /// "Apply This Change?" alert confirms the write.
    @ViewBuilder
    private var lookUpSection: some View {
        if !done {
            Section {
                ForEach(finding.itemIds, id: \.self) { id in
                    NavigationLink {
                        LibraryDoctorMatchView(itemId: id, model: model, done: $done) { pending = $0 }
                    } label: {
                        Label {
                            Text("Match \(model.title(id))\u{2026}")
                        } icon: {
                            Image(systemName: "text.magnifyingglass").foregroundStyle(Color.shelfAmberText)
                        }
                        .frame(minHeight: 44)
                    }
                    if finding.kind == .badChapters {
                        NavigationLink {
                            LibraryDoctorChapterLookupView(itemId: id, model: model, done: $done) { pending = $0 }
                        } label: {
                            Label {
                                Text("Find Chapters for \(model.title(id))\u{2026}")
                            } icon: {
                                Image(systemName: "list.bullet.rectangle").foregroundStyle(Color.shelfAmberText)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
            } header: { RetroSectionHeader(title: "Look It Up") }
            footer: {
                Typo.supporting(Text("Searches a metadata provider through your server. You see exactly what would change before anything is written."))
                    .foregroundStyle(Color.shelfMuted)
            }
        }
    }

    @ViewBuilder
    private var fixSection: some View {
        if done {
            Section {
                Label("Fixed. The book was refreshed from the server.", systemImage: "checkmark.circle")
                    .foregroundStyle(Color.shelfAmberText)
            }
        } else if let fix = finding.fix {
            switch fix {
            case .setCover(let itemId):
                Section {
                    if model.isSearchingCovers { ProgressView().shelfSpinner() }
                    if let note = model.coverSearchNote {
                        Typo.supporting(Text(verbatim: note)).foregroundStyle(Color.shelfMuted)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(model.coverCandidates, id: \.self) { url in
                                Button { pending = model.proposeCover(itemId: itemId, url: url) } label: {
                                    AsyncImage(url: url) { image in
                                        image.resizable().scaledToFit()
                                    } placeholder: { Color.shelfCard }
                                    .frame(width: 96, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                .accessibilityLabel(Text("Use this cover"))
                            }
                        }
                    }
                } header: { RetroSectionHeader(title: "Pick a Cover") }
                .task { await model.searchCovers(for: itemId) }
            case .setSequence(let itemId, let series, _):
                Section {
                    HStack {
                        Text("Number in \(series)")
                        Spacer()
                        TextField("Number", text: $sequenceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 100)
                    }
                    Button("Review Change") {
                        pending = model.proposeSequence(itemId: itemId, series: series, value: sequenceText)
                    }
                    .disabled(model.proposeSequence(itemId: itemId, series: series, value: sequenceText) == nil)
                } header: { RetroSectionHeader(title: "Set the Number") }
            case .chapters(let itemId):
                Section {
                    if model.localChapters(itemId: itemId) != nil {
                        Button("Upload These Chapters to the Server") { pending = model.proposeChapters(itemId: itemId) }
                    } else {
                        Typo.supporting(Text("To fix this, open the book, go to its chapter list and use Suggest Chapters. After you accept them on this device you can send them to the server from here."))
                            .foregroundStyle(Color.shelfMuted)
                    }
                } header: { RetroSectionHeader(title: "Fix") }
            }
        }
    }
}


// MARK: - Batch 499 (REVIEW 2026-11-11 F10): Match this book

/// Searches a metadata provider for the book, lets the user pick a result, and hands the choice to the
/// finding sheet's confirmation alert. Applying overwrites the book's details on the server (the server
/// re-runs the provider search and applies its first result; the picked result's ASIN and ISBN steer it).
struct LibraryDoctorMatchView: View {
    let itemId: String
    let model: LibraryDoctorViewModel
    @Binding var done: Bool
    let onPropose: (LibraryDoctorViewModel.PendingChange) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var provider = "audible"
    @State private var titleText = ""
    @State private var authorText = ""
    @State private var overrideCover = true

    var body: some View {
        List {
            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(LibraryDoctorViewModel.matchProviders, id: \.value) { entry in
                        Text(entry.label).tag(entry.value)
                    }
                }
                TextField("Title", text: $titleText)
                    .textInputAutocapitalization(.words)
                TextField("Author", text: $authorText)
                    .textInputAutocapitalization(.words)
                Toggle("Replace the Cover Too", isOn: $overrideCover)
                    .tint(Color.shelfAmber)
                Button("Search") { search() }
                    .disabled(titleText.trimmingCharacters(in: .whitespaces).isEmpty || model.isSearchingMatches)
            }
            .listRowBackground(Color.shelfCard)

            Section {
                if model.isSearchingMatches { ProgressView().shelfSpinner() }
                if let note = model.matchNote {
                    Typo.supporting(Text(verbatim: note)).foregroundStyle(Color.shelfMuted)
                }
                ForEach(model.matchResults) { result in
                    Button {
                        onPropose(model.proposeMatch(itemId: itemId, provider: provider, result: result,
                                                     overrideCover: overrideCover))
                    } label: { resultRow(result) }
                        .buttonStyle(.plain)
                }
            } header: {
                if !model.matchResults.isEmpty { RetroSectionHeader(title: "Results") }
            }
            .listRowBackground(Color.shelfCard)

            if let error = model.actionError {
                Section {
                    Typo.supporting(Text(verbatim: error)).foregroundStyle(Color.shelfCream)
                }
                .listRowBackground(Color.shelfCard)
            }
        }
        .scrollContentBackground(.hidden)
        .readableListColumn()   // Batch 504: 720pt column on iPad
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle("Match This Book")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if titleText.isEmpty { titleText = model.title(itemId) }
            if authorText.isEmpty { authorText = model.authorName(for: itemId) }
            model.matchResults = []
            model.matchNote = nil
            model.actionError = nil
        }
        .onChange(of: done) { _, finished in if finished { dismiss() } }
    }

    private func search() {
        Task { await model.searchMatches(itemId: itemId, provider: provider, title: titleText, author: authorText) }
    }

    private func resultRow(_ result: ProviderBookMatch) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: result.title ?? "").foregroundStyle(Color.shelfCream)
            let detail = [result.author, result.narrator.map { String(localized: "Read by \($0)") },
                          result.publishedYear, result.seriesText].compactMap { $0 }.joined(separator: " \u{00B7} ")
            if !detail.isEmpty {
                Typo.supporting(Text(verbatim: detail)).foregroundStyle(Color.shelfMuted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Reviews applying this result")
    }
}

// MARK: - Batch 499 (REVIEW 2026-11-11 F10): Find chapters

/// Looks chapters up by ASIN (Audnexus, through the server), previews them against the book, and
/// hands them to the confirmation alert, which writes them with the existing chapters POST.
struct LibraryDoctorChapterLookupView: View {
    let itemId: String
    let model: LibraryDoctorViewModel
    @Binding var done: Bool
    let onPropose: (LibraryDoctorViewModel.PendingChange) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var asin = ""
    @State private var region = "us"

    var body: some View {
        List {
            Section {
                TextField("ASIN", text: $asin)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Picker("Region", selection: $region) {
                    ForEach(ProviderChapterPlanner.regions, id: \.self) { Text(verbatim: $0.uppercased()).tag($0) }
                }
                Button("Find Chapters") {
                    Task { await model.lookUpChapters(itemId: itemId, asin: asin, region: region) }
                }
                .disabled(model.isLookingUpChapters || asin.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Typo.supporting(Text("The ASIN is the Audible ID, filled in when the book was matched. Chapters from Audible only line up with the same edition of the audiobook."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)

            Section {
                if model.isLookingUpChapters { ProgressView().shelfSpinner() }
                if let note = model.chapterLookupNote {
                    Typo.supporting(Text(verbatim: note)).foregroundStyle(Color.shelfMuted)
                }
                if let diff = model.chapterLookupMismatch {
                    Label {
                        Typo.supporting(Text("The provider\u{2019}s length differs from this book by \(Int(diff / 60).formatted()) min. The chapters may not line up. Check them before applying."))
                            .foregroundStyle(Color.shelfCream)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.shelfOrange)
                    }
                }
                ForEach(model.chapterLookupChapters) { chapter in
                    HStack {
                        Text(verbatim: chapter.title).foregroundStyle(Color.shelfCream).lineLimit(2)
                        Spacer(minLength: 8)
                        Typo.figure(Text(verbatim: chapter.start.formattedTime))
                            .foregroundStyle(Color.shelfMuted).monospacedDigit()
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                if !model.chapterLookupChapters.isEmpty { RetroSectionHeader(title: "Preview") }
            }
            .listRowBackground(Color.shelfCard)

            if let pending = model.proposeLookedUpChapters(itemId: itemId) {
                Section {
                    Button("Review and Upload These Chapters") { onPropose(pending) }
                }
                .listRowBackground(Color.shelfCard)
            }

            if let error = model.actionError {
                Section {
                    Typo.supporting(Text(verbatim: error)).foregroundStyle(Color.shelfCream)
                }
                .listRowBackground(Color.shelfCard)
            }
        }
        .scrollContentBackground(.hidden)
        .readableListColumn()   // Batch 504: 720pt column on iPad
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle("Find Chapters")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if asin.isEmpty { asin = model.asin(for: itemId) ?? "" }
            model.chapterLookupChapters = []
            model.chapterLookupNote = nil
            model.chapterLookupMismatch = nil
            model.actionError = nil
        }
        .onChange(of: done) { _, finished in if finished { dismiss() } }
    }
}

// MARK: - Batch 499 (REVIEW 2026-11-11 F9): Share a Listening Link

/// Book Detail's "Share a Listening Link". Admin only (the server enforces it). Shows the book's existing
/// link with a `ShareLink`, or creates one (name, expiry, downloadable) after explaining that anyone with
/// the link can listen without an account. An existing link can be turned off here.
struct ListeningLinkSheet: View {
    let itemId: String
    let bookTitle: String
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable { case loading, none, shared(ItemShare), failed(String) }
    @State private var phase: Phase = .loading
    @State private var lifetime: ListeningLink.Lifetime = .week
    @State private var downloadable = false
    @State private var isWorking = false
    @State private var errorText: String?
    @State private var confirmStop = false

    var body: some View {
        NavigationStack {
            List {
                switch phase {
                case .loading:
                    Section { ProgressView().shelfSpinner().frame(maxWidth: .infinity) }
                        .listRowBackground(Color.shelfCard)
                case .failed(let message):
                    Section { Typo.supporting(Text(verbatim: message)).foregroundStyle(Color.shelfCream) }
                        .listRowBackground(Color.shelfCard)
                case .none:
                    createSection
                case .shared(let share):
                    sharedSection(share)
                }
                if let errorText {
                    Section { Typo.supporting(Text(verbatim: errorText)).foregroundStyle(Color.shelfCream) }
                        .listRowBackground(Color.shelfCard)
                }
            }
            .scrollContentBackground(.hidden)
            .readableListColumn()   // Batch 504: 720pt column on iPad
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle("Listening Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
            }
            .confirmationDialog("Turn off this link?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Turn Off Link", role: .destructive) { stopSharing() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Anyone using the link will lose access. The book itself is not deleted.")
            }
        }
        .tint(Color.shelfAmberText)
        .systemChromeTint()
        .task { await load() }
    }

    private var createSection: some View {
        Group {
            Section {
                Picker("Link Lasts", selection: $lifetime) {
                    Text("1 day").tag(ListeningLink.Lifetime.day)
                    Text("1 week").tag(ListeningLink.Lifetime.week)
                    Text("30 days").tag(ListeningLink.Lifetime.month)
                    Text("Until I turn it off").tag(ListeningLink.Lifetime.never)
                }
                Toggle("Allow Downloading", isOn: $downloadable).tint(Color.shelfAmber)
                Button("Create Link") { create() }.disabled(isWorking)
            } footer: {
                Typo.supporting(Text("Anyone who has the link can listen to this book in a web browser without an account. Only share it with people you trust."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .listRowBackground(Color.shelfCard)
        }
    }

    private func sharedSection(_ share: ItemShare) -> some View {
        Group {
            Section {
                if let url = AudiobookshelfAPI.shared.publicShareURL(slug: share.slug) {
                    Text(verbatim: url.absoluteString)
                        .foregroundStyle(Color.shelfCream)
                        .textSelection(.enabled)
                    ShareLink(item: url, subject: Text(verbatim: bookTitle),
                              message: Text("Listen to \(bookTitle)")) {
                        Label("Share Link", systemImage: "square.and.arrow.up")
                    }
                }
                if let date = share.expiryDate {
                    Typo.supporting(Text("Expires \(date.formatted(date: .abbreviated, time: .shortened))"))
                        .foregroundStyle(Color.shelfMuted)
                } else {
                    Typo.supporting(Text("Never expires")).foregroundStyle(Color.shelfMuted)
                }
                Button("Turn Off Link", role: .destructive) { confirmStop = true }.disabled(isWorking)
            }
            .listRowBackground(Color.shelfCard)
        }
    }

    private func load() async {
        do {
            if let share = try await AudiobookshelfAPI.shared.fetchItemShare(itemId: itemId) {
                phase = .shared(share)
            } else {
                phase = .none
            }
        } catch {
            phase = .failed(ListeningLink.message(for: error))
        }
    }

    private func create() {
        isWorking = true
        errorText = nil
        let slug = ListeningLink.makeSlug(title: bookTitle, randomSuffix: String(UUID().uuidString.prefix(6)).lowercased())
        let expiry = ListeningLink.expiry(for: lifetime, now: Date())
        Task {
            defer { isWorking = false }
            do {
                let share = try await AudiobookshelfAPI.shared.createItemShare(
                    itemId: itemId, slug: slug, expiresAt: expiry, isDownloadable: downloadable)
                Haptics.success()
                phase = .shared(share)
            } catch {
                errorText = ListeningLink.message(for: error)
            }
        }
    }

    private func stopSharing() {
        guard case .shared(let share) = phase else { return }
        isWorking = true
        errorText = nil
        Task {
            defer { isWorking = false }
            do {
                try await AudiobookshelfAPI.shared.deleteItemShare(shareId: share.id)
                phase = .none
            } catch {
                errorText = ListeningLink.message(for: error)
            }
        }
    }
}
