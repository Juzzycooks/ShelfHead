import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F3, F7, F4a): Genre/Tag/Language filters and the new sorts,
/// live library events from the socket, and the Latest Episodes shelf's decoding.
@MainActor
final class Batch499LibraryHomeTests: XCTestCase {

    private func book(_ id: String, title: String, year: String? = nil, size: Int? = nil) throws -> ShelfHead.LibraryItem {
        let y = year.map { #", "publishedYear": "\#($0)""# } ?? ""
        let s = size.map { #", "size": \#($0)"# } ?? ""
        let json = #"""
        {"id": "\#(id)", "mediaType": "book"\#(s),
         "media": {"metadata": {"title": "\#(title)", "authorName": "A"\#(y)}, "duration": 100, "numAudioFiles": 1}}
        """#
        return try JSONDecoder().decode(ShelfHead.LibraryItem.self, from: Data(json.utf8))
    }

    // MARK: - F3 sorts

    func testNewSortKeysMatchTheServer() {
        XCTAssertEqual(LibrarySort.publishedYear.rawValue, "media.metadata.publishedYear")
        XCTAssertEqual(LibrarySort.size.rawValue, "size")
        XCTAssertTrue(LibrarySort.allCases.contains(.publishedYear))
        // Podcast libraries keep their four sorts.
        XCTAssertFalse(LibraryViewModel.sortOptions(isPodcast: true).contains(.size))
        XCTAssertEqual(LibraryViewModel.serverSortKey(.size, isPodcast: false), "size")
        XCTAssertEqual(LibraryViewModel.serverSortKey(.size, isPodcast: true), "media.metadata.title")
    }

    func testLocalSortByPublishedYearPutsUndatedLast() throws {
        let items = [try book("a", title: "A"), try book("b", title: "B", year: "2001"), try book("c", title: "C", year: "1999")]
        let asc = LibraryLocalQuery.apply(items, filter: .all, sort: .publishedYear, descending: false) { _ in nil }.map(\.id)
        XCTAssertEqual(asc, ["c", "b", "a"])
        let desc = LibraryLocalQuery.apply(items, filter: .all, sort: .publishedYear, descending: true) { _ in nil }.map(\.id)
        XCTAssertEqual(desc, ["b", "c", "a"])
    }

    func testLocalSortBySize() throws {
        let items = [try book("a", title: "A", size: 5), try book("b", title: "B", size: 50), try book("c", title: "C", size: 20)]
        XCTAssertEqual(LibraryLocalQuery.apply(items, filter: .all, sort: .size, descending: true) { _ in nil }.map(\.id), ["b", "c", "a"])
    }

    // MARK: - F3 attribute filter

    func testAttributeFilterEncodesLikeTheServerExpects() {
        let f = LibraryAttributeFilter.genre("Sci-Fi")
        XCTAssertEqual(f.filterValue, "genres." + Data("Sci-Fi".utf8).base64EncodedString())
        XCTAssertEqual(LibraryAttributeFilter.tag("x").group, "tags")
        XCTAssertEqual(LibraryAttributeFilter.language("English").group, "languages")
    }

    func testServerFilterTakesTheOneSlotForTheAttribute() {
        let genre = LibraryAttributeFilter.genre("Fantasy")
        XCTAssertEqual(LibraryViewModel.serverFilter(.finished, attribute: genre, isPodcast: false), genre.filterValue)
        XCTAssertEqual(LibraryViewModel.serverFilter(.finished, attribute: nil, isPodcast: false), LibraryProgressFilter.finished.filterValue)
        XCTAssertNil(LibraryViewModel.serverFilter(.all, attribute: nil, isPodcast: false))
        XCTAssertNil(LibraryViewModel.serverFilter(.finished, attribute: genre, isPodcast: true))
    }

    func testEffectiveFiltersAttributeOverridesProgressAndIsOverridden() {
        let genre = LibraryAttributeFilter.genre("Fantasy")
        let on = LibraryLocalQuery.effectiveFilters(smartFilter: nil, progressFilter: .finished, downloadedOnly: false,
                                                    sort: .title, attribute: genre)
        XCTAssertEqual(on.attribute, genre)
        XCTAssertNil(on.progress)
        XCTAssertFalse(on.isEmpty)
        // Downloaded only, Recently Played and a Smart Filter each outrank it.
        XCTAssertNil(LibraryLocalQuery.effectiveFilters(smartFilter: nil, progressFilter: .all, downloadedOnly: true,
                                                        sort: .title, attribute: genre).attribute)
        XCTAssertNil(LibraryLocalQuery.effectiveFilters(smartFilter: nil, progressFilter: .all, downloadedOnly: false,
                                                        sort: .recent, attribute: genre).attribute)
        XCTAssertNil(LibraryLocalQuery.effectiveFilters(smartFilter: SmartFilter.allCases[0], progressFilter: .all, downloadedOnly: false,
                                                        sort: .title, attribute: genre).attribute)
        // Without an attribute nothing changed.
        XCTAssertTrue(LibraryLocalQuery.effectiveFilters(smartFilter: nil, progressFilter: .all, downloadedOnly: false, sort: .title).isEmpty)
    }

    func testAttributeKindsSkipEmptyLists() {
        let kinds = LibraryFilterSheet.attributeKinds(genres: ["A"], tags: [], languages: nil)
        XCTAssertEqual(kinds.map(\.group), ["genres"])
        XCTAssertEqual(LibraryFilterSheet.attributeKinds(genres: ["A"], tags: ["t"], languages: ["en"]).map(\.group), ["genres", "tags", "languages"])
        XCTAssertTrue(LibraryFilterSheet.attributeKinds(genres: nil, tags: nil, languages: nil).isEmpty)
    }

    func testPickerListFilterIsCaseAndAccentInsensitiveAndSorted() {
        let values = ["Mystery", "Fantasy", "Épopée", "Sci-Fi"]
        XCTAssertEqual(LibraryAttributePickerList.filtered(values, query: ""), ["Épopée", "Fantasy", "Mystery", "Sci-Fi"])
        XCTAssertEqual(LibraryAttributePickerList.filtered(values, query: "epopee"), ["Épopée"])
        XCTAssertEqual(LibraryAttributePickerList.filtered(values, query: " FANT "), ["Fantasy"])
    }

    func testSettingAnAttributeFilterClearsOnDownloadedOnly() {
        let vm = LibraryViewModel()
        vm.attributeFilter = .genre("Fantasy")
        vm.downloadedOnly = true
        XCTAssertNil(vm.attributeFilter)
        vm.downloadedOnly = false
    }

    // MARK: - F7 live events

    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testLiveEventParsing() {
        let added = LibraryLiveEvent.parse(name: "item_added", payload: data(#"{"id":"i1","libraryId":"L1","media":{}}"#))
        XCTAssertEqual(added, LibraryLiveEvent(kind: .itemsChanged, libraryIds: ["L1"]))
        let batch = LibraryLiveEvent.parse(name: "items_updated", payload: data(#"[{"id":"a","libraryId":"L1"},{"id":"b","libraryId":"L2"}]"#))
        XCTAssertEqual(batch?.libraryIds, ["L1", "L2"])
        let removed = LibraryLiveEvent.parse(name: "item_removed", payload: data(#"{"id":"i1","libraryId":"L1"}"#))
        XCTAssertEqual(removed?.kind, .itemsChanged)
        XCTAssertEqual(LibraryLiveEvent.parse(name: "collection_updated", payload: data(#"{"id":"c","libraryId":"L1"}"#))?.kind, .collectionsChanged)
        XCTAssertEqual(LibraryLiveEvent.parse(name: "playlist_removed", payload: data(#"{"id":"p","libraryId":"L1"}"#))?.kind, .playlistsChanged)
        XCTAssertNil(LibraryLiveEvent.parse(name: "user_updated", payload: data("{}")))
        XCTAssertNil(LibraryLiveEvent.parse(name: "item_added", payload: nil))
    }

    func testLiveRefreshPlanOnlyForTheOpenLibrary() {
        let other = LibraryLiveEvent(kind: .itemsChanged, libraryIds: ["L2"])
        let mine = LibraryLiveEvent(kind: .itemsChanged, libraryIds: ["L1"])
        XCTAssertTrue(LibraryLiveRefresh.plan(events: [other], selectedLibraryId: "L1", collectionsLoaded: true, playlistsLoaded: true).isEmpty)
        XCTAssertTrue(LibraryLiveRefresh.plan(events: [other, mine], selectedLibraryId: "L1", collectionsLoaded: false, playlistsLoaded: false).items)
        XCTAssertTrue(LibraryLiveRefresh.plan(events: [mine], selectedLibraryId: nil, collectionsLoaded: true, playlistsLoaded: true).isEmpty)
        let coll = LibraryLiveEvent(kind: .collectionsChanged, libraryIds: ["L1"])
        XCTAssertTrue(LibraryLiveRefresh.plan(events: [coll], selectedLibraryId: "L1", collectionsLoaded: false, playlistsLoaded: true).isEmpty)
        XCTAssertTrue(LibraryLiveRefresh.plan(events: [coll], selectedLibraryId: "L1", collectionsLoaded: true, playlistsLoaded: false).collections)
    }

    func testLiveRefreshDelayIsQuietSpellButCapped() {
        XCTAssertEqual(LibraryLiveRefresh.delay(sinceFirstEvent: 0), 2)
        XCTAssertEqual(LibraryLiveRefresh.delay(sinceFirstEvent: 9), 1)
        XCTAssertEqual(LibraryLiveRefresh.delay(sinceFirstEvent: 30), 0)
    }

    // MARK: - F4a Latest Episodes

    func testDecodeRecentEpisodes() {
        let json = #"""
        {"episodes":[
          {"libraryItemId":"show1","libraryId":"L1","id":"ep1","title":"Pilot","publishedAt":1700000000000,"duration":1800.5,
           "podcast":{"id":"p","metadata":{"title":"The Show","author":"Host"},"coverPath":null,"episodes":[]}},
          {"id":"orphan","title":"No item id"},
          {"libraryItemId":"show1","libraryId":"L1","id":"ep1","title":"Duplicate"},
          {"libraryItemId":"show2","id":"ep9","title":"Other","podcast":{"metadata":{"title":"Second"}}}
        ],"limit":15,"page":0}
        """#
        let matches = AudiobookshelfAPI.decodeRecentEpisodes(Data(json.utf8))
        XCTAssertEqual(matches.map(\.id), ["show1/ep1", "show2/ep9"])
        XCTAssertEqual(matches[0].item.title, "The Show")
        XCTAssertEqual(matches[0].item.libraryId, "L1")
        XCTAssertTrue(matches[0].item.isPodcast)
        XCTAssertEqual(matches[0].episode.title, "Pilot")
        XCTAssertTrue(AudiobookshelfAPI.decodeRecentEpisodes(Data("[]".utf8)).isEmpty)
    }

    func testLatestEpisodesShelfCap() {
        XCTAssertEqual(LatestEpisodesShelf.shown(Array(0..<20)).count, LatestEpisodesShelf.rowCap)
        XCTAssertEqual(LatestEpisodesShelf.shown([1, 2]), [1, 2])
    }

    func testLatestEpisodesShelfIsDefaultVisible() {
        XCTAssertTrue(HomeView.defaultVisibleBrowseKeys.contains(HomeView.latestEpisodesKey))
    }
}
