import SwiftUI
import Combine   // Batch 499: Timer.publish(...).autoconnect() (MemberImportVisibility)

/// Batch 424: "Search in Book". Searches the on-device transcript and jumps to the match.
/// The index is built once off the main actor; each (debounced) query runs off-main too.
/// Matches past how far the listener has heard are hidden by default, since a hit can
/// spoil the story; a footer toggle brings them in.
struct TranscriptSearchSheet: View {
    let itemId: String
    let bookTitle: String
    let chapters: [Chapter]
    let onSelect: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var includeAhead = false
    @State private var phase: Phase = .building
    @State private var index: TranscriptSearchIndex?
    @State private var transcript: Transcript?
    @State private var results: TranscriptSearchResults = .empty
    /// Kept so the toggle still reads "(N more)" after turning it on empties `hiddenAheadCount`.
    @State private var lastHiddenCount = 0

    private enum Phase { case building, noTranscript, ready }

    private struct SearchKey: Hashable {
        let query: String
        let includeAhead: Bool
        let ready: Bool
    }

    init(itemId: String, bookTitle: String, chapters: [Chapter], onSelect: @escaping (Double) -> Void) {
        self.itemId = itemId
        self.bookTitle = bookTitle
        self.chapters = chapters
        self.onSelect = onSelect
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearchable: Bool { TranscriptSearch.isSearchable(trimmedQuery) }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.shelfBackground.ignoresSafeArea()
                content
            }
            .navigationTitle("Search in Book")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search what's said"))
            .modifier(AutoFocusSearchModifier())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                        .monochromeToolbarItem()
                }
            }
        }
        .systemChromeTint()
        .task { await buildIndex() }
        .task(id: SearchKey(query: trimmedQuery, includeAhead: includeAhead, ready: index != nil)) {
            await runSearch()
        }
    }

    // MARK: - States

    @ViewBuilder private var content: some View {
        switch phase {
        case .building:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noTranscript:
            // Polish pass (ST-8): the app's one empty-state component.
            EmptyStateView(icon: "text.magnifyingglass", title: "No transcript yet",
                           subtitle: "Make a transcript from Book Details to search what’s said in this book.")
        case .ready:
            if !isSearchable {
                VStack(spacing: 12) {
                    ContentUnavailableView {
                        Label("Search what’s said in this book", systemImage: "text.magnifyingglass")
                    } description: {
                        Text("Type a word or phrase to find the moment it was spoken.")
                    }
                    coverageNote
                        .padding(.horizontal, 20)
                }
            } else if results.hits.isEmpty && results.hiddenAheadCount == 0 {
                VStack(spacing: 12) {
                    ContentUnavailableView.search(text: trimmedQuery)
                    coverageNote
                        .padding(.horizontal, 20)
                }
            } else {
                resultsList
            }
        }
    }

    private var resultsList: some View {
        List {
            Section {
                ForEach(results.hits) { hit in
                    row(hit)
                        .listRowBackground(Color.shelfCard)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    if results.isTruncated {
                        Typo.supporting(Text("Showing the first \(TranscriptSearch.defaultLimit) matches"))
                            .foregroundStyle(Color.shelfMuted)
                    }
                    if results.hiddenAheadCount > 0 || includeAhead {
                        aheadToggle
                    }
                    coverageNote
                }
                .padding(.top, 6)
            }
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var coverageNote: some View {
        if let transcript, !transcript.isComplete {
            Typo.supporting(Text("Transcript covers the first \(transcript.coveredUntil.formattedDuration) so far"))
                .foregroundStyle(Color.shelfMuted)
                .multilineTextAlignment(.leading)
        }
    }

    private var aheadToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $includeAhead) {
                if lastHiddenCount > 0 {
                    Text("Include parts you haven't heard (\(lastHiddenCount) more)")
                } else {
                    Text("Include parts you haven't heard")
                }
            }
            .tint(Color.shelfAmber)
            .frame(minHeight: 44)
            Typo.supporting(Text("Matches from later in the book might spoil the story."))
                .foregroundStyle(Color.shelfMuted)
        }
    }

    // MARK: - Rows

    private func row(_ hit: TranscriptSearchHit) -> some View {
        // Batch 490 (REVIEW 2026-11-11 P5): the time is chapter-relative beside its chapter title,
        // as the player shows it (whole-book time only for a chapterless book).
        let chapter = BookMoment.chapter(at: hit.time, in: chapters)
        let chapterTitle = chapter.map { PlayerView.displayChapterTitle($0.title) }
        let timeText = BookmarksSheet.momentTime(time: hit.time, chapter: chapter)
        let snippet = Self.highlighted(hit)
        return Button {
            Haptics.selection()
            dismiss()
            onSelect(hit.time)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    if let chapterTitle {
                        Typo.supporting(Text(verbatim: chapterTitle))
                            .foregroundStyle(Color.shelfMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Typo.figure(Text(verbatim: timeText))
                        .foregroundStyle(Color.shelfMuted)
                        .monospacedDigit()
                }
                Typo.rowTitle(Text(snippet))
                    .foregroundStyle(Color.shelfCream)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [chapterTitle, timeText, hit.snippet].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint("Plays from this point")
        .accessibilityAddTraits(.isButton)
    }

    /// The snippet as an `AttributedString` with each match bold in the accent text colour.
    /// Ranges that don't map back (a stale or out-of-range NSRange) are skipped.
    static func highlighted(_ hit: TranscriptSearchHit) -> AttributedString {
        var attributed = AttributedString(hit.snippet)
        for nsRange in hit.highlights {
            guard let strRange = Range(nsRange, in: hit.snippet),
                  let lower = AttributedString.Index(strRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(strRange.upperBound, within: attributed),
                  lower <= upper else { continue }
            // Emphasis, not a `.font`: a font here replaces the row's `Typo` size, so the match
            // rendered a size larger than the rest of the snippet.
            attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            attributed[lower..<upper].foregroundColor = Color.shelfAmberText
        }
        return attributed
    }

    // MARK: - Work

    private func buildIndex() async {
        guard let loaded = TranscriptionCenter.shared.transcript(for: itemId), !loaded.segments.isEmpty else {
            phase = .noTranscript
            return
        }
        transcript = loaded
        let built = await Task.detached(priority: .userInitiated) {
            TranscriptSearchIndex(transcript: loaded)
        }.value
        index = built
        phase = .ready
    }

    private func runSearch() async {
        guard let index else { return }
        let text = trimmedQuery
        guard TranscriptSearch.isSearchable(text) else {
            results = .empty
            lastHiddenCount = 0
            return
        }
        // Debounce: a cancelled task (next keystroke) throws out of the sleep.
        do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
        let frontier: Double? = TranscriptionCenter.shared.frontier(for: itemId)
        let ahead = includeAhead
        let found = await Task.detached(priority: .userInitiated) {
            TranscriptSearch.search(text, in: index, frontier: frontier, includeAhead: ahead)
        }.value
        guard !Task.isCancelled else { return }
        results = found
        if !ahead { lastHiddenCount = found.hiddenAheadCount }
    }
}

/// Focuses the search field when the sheet opens. `searchFocused` is iOS 18+.
private struct AutoFocusSearchModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            Focused(content: content)
        } else {
            content
        }
    }

    @available(iOS 18.0, *)
    private struct Focused: View {
        let content: Content
        @FocusState private var focused: Bool
        var body: some View {
            content
                .searchFocused($focused)
                .task { focused = true }
        }
    }
}

// MARK: - Batch 499 (REVIEW 2026-11-11 F24): full transcript

/// Batch 499 (F24): pure decisions for the full transcript view. Pinned by `FullTranscriptTests`.
enum FullTranscriptFollow {
    /// The sentence being spoken at `time`, or the last one that started (the view holds it through a pause).
    /// Nil before the first sentence or for a non-finite time.
    nonisolated static func currentIndex(segments: [TranscriptSegment], time: Double) -> Int? {
        TranscriptLookup.segmentIndex(in: segments, at: time, gapTolerance: .infinity)
    }

    /// The row to scroll to: only while following, only when the current sentence changed, never to nothing.
    nonisolated static func scrollTarget(isFollowing: Bool, previous: Int?, current: Int?) -> Int? {
        guard isFollowing, let current, current != previous else { return nil }
        return current
    }

    /// "Back to Now" is offered once the user has scrolled away from a book that is playing.
    nonisolated static func showsBackToNow(isFollowing: Bool, isLive: Bool, current: Int?) -> Bool {
        !isFollowing && isLive && current != nil
    }

    /// Whether following starts on. Off under VoiceOver, where rows jumping under the cursor would fight the
    /// reader; "Back to Now" is still there.
    nonisolated static func startsFollowing(voiceOverRunning: Bool) -> Bool { !voiceOverRunning }
}

/// Batch 499 (F24): the whole on-device transcript as a scrolling list that follows the sentence being spoken
/// while the book plays. Scrolling by hand stops the following and offers "Back to Now"; tapping a sentence seeks
/// there (the player's own seek path, so the Jump back chip appears). Works with or without an EPUB, since it
/// reads the transcript Phase 1 made. Each sentence is a button whose spoken label starts with its time.
struct FullTranscriptSheet: View {
    let itemId: String
    let bookTitle: String
    let chapters: [Chapter]
    /// True from Book Detail (the tap may start this book, so the sheet closes first); false in the player,
    /// where the sheet stays up so the transcript keeps following.
    var dismissOnSelect: Bool = false
    let onSelect: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverRunning

    @State private var transcript: Transcript?
    @State private var phase: Phase = .loading
    @State private var currentIndex: Int?
    @State private var isFollowing = true
    @State private var didSetFollowing = false

    private enum Phase { case loading, none, ready }

    private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var isLive: Bool { playerViewModel.currentBook?.id == itemId && playerViewModel.currentBook != nil }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.shelfBackground.ignoresSafeArea()
                content
            }
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
            }
        }
        .systemChromeTint()
        .task {
            if !didSetFollowing {
                isFollowing = FullTranscriptFollow.startsFollowing(voiceOverRunning: voiceOverRunning)
                didSetFollowing = true
            }
            guard let loaded = TranscriptionCenter.shared.transcript(for: itemId), !loaded.segments.isEmpty else {
                phase = .none
                return
            }
            transcript = loaded
            currentIndex = liveIndex(in: loaded)
            phase = .ready
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .none:
            EmptyStateView(icon: "text.alignleft", title: "No transcript yet",
                           subtitle: "Make a transcript from Book Details to read what’s said in this book.")
        case .ready:
            if let transcript { transcriptList(transcript) }
        }
    }

    private func liveIndex(in transcript: Transcript) -> Int? {
        guard isLive else { return nil }
        return FullTranscriptFollow.currentIndex(segments: transcript.segments, time: playerViewModel.currentTime)
    }

    private func transcriptList(_ transcript: Transcript) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !isLive {
                        Typo.supporting(Text("Play this book and the transcript follows along."))
                            .foregroundStyle(Color.shelfMuted)
                            .padding(.horizontal, 20).padding(.vertical, 12)
                    }
                    ForEach(transcript.segments.indices, id: \.self) { index in
                        row(index: index, segment: transcript.segments[index])
                            .id(index)
                    }
                    if !transcript.isComplete {
                        Typo.supporting(Text("Transcript covers the first \(transcript.coveredUntil.formattedDuration) so far"))
                            .foregroundStyle(Color.shelfMuted)
                            .padding(20)
                    }
                }
                .padding(.bottom, 60)
            }
            // Any drag on the list is the reader taking over: stop following.
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
                if isFollowing { isFollowing = false }
            })
            .overlay(alignment: .bottom) {
                if FullTranscriptFollow.showsBackToNow(isFollowing: isFollowing, isLive: isLive, current: currentIndex) {
                    Button {
                        Haptics.selection()
                        isFollowing = true
                        scroll(proxy, to: currentIndex)
                    } label: {
                        Label("Back to Now", systemImage: "arrow.down.to.line")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(Color.shelfCard))
                            .overlay(Capsule().stroke(Color.shelfAmberText.opacity(0.6), lineWidth: 1))
                            .foregroundStyle(Color.shelfAmberText)
                    }
                    .padding(.bottom, 12)
                    .transition(.opacity)
                }
            }
            .onReceive(tick) { _ in
                guard isLive else {
                    if currentIndex != nil { currentIndex = nil }
                    return
                }
                let next = FullTranscriptFollow.currentIndex(segments: transcript.segments, time: playerViewModel.currentTime)
                guard next != currentIndex else { return }
                let target = FullTranscriptFollow.scrollTarget(isFollowing: isFollowing, previous: currentIndex, current: next)
                currentIndex = next
                if let target { scroll(proxy, to: target) }
            }
            .task {
                // Open on the current sentence, without animation.
                if let index = currentIndex, isFollowing {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    proxy.scrollTo(index, anchor: .center)
                }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to index: Int?) {
        guard let index else { return }
        if reduceMotion {
            proxy.scrollTo(index, anchor: .center)
        } else {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(index, anchor: .center) }
        }
    }

    private func row(index: Int, segment: TranscriptSegment) -> some View {
        let isCurrent = index == currentIndex
        let chapter = BookMoment.chapter(at: segment.start, in: chapters)
        let timeText = BookmarksSheet.momentTime(time: segment.start, chapter: chapter)
        return Button {
            Haptics.selection()
            if dismissOnSelect { dismiss() }
            onSelect(segment.start)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Typo.figure(Text(verbatim: timeText))
                    .foregroundStyle(isCurrent ? Color.shelfAmberText : Color.shelfMuted)
                    .monospacedDigit()
                Typo.rowTitle(Text(verbatim: segment.text))
                    .foregroundStyle(isCurrent ? Color.shelfCream : Color.shelfCream.opacity(0.7))
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(isCurrent ? Color.shelfCard : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(timeText), \(segment.text)"))
        .accessibilityHint("Plays from this point")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}
