// The library switcher menu Home and Library put in their nav bar.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

/// Batch 505 (scan 2026-12-11 B7): the library switcher both Home and Library put in their nav
/// bar. Home's used to list names only while Library's showed each library's icon (Batch 492
/// L2). An inline `Picker` inside the `Menu` draws the system checkmark on the current library
/// and VoiceOver reads it as selected; choosing the current one again no longer reloads it.
/// Callers keep their own "more than one library" check and chrome tint.
struct LibrarySwitcherMenu: View {
    @Environment(LibraryViewModel.self) private var libraryViewModel

    /// The library a pick should switch to: nil for the one already selected or an unknown id.
    /// Pure; pinned by `Batch505BrowsingTests`.
    static func libraryToSelect(id: String?, in libraries: [Library], currentId: String?) -> Library? {
        guard let id, id != currentId else { return nil }
        return libraries.first { $0.id == id }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { libraryViewModel.selectedLibrary?.id },
            set: { newId in
                guard let library = Self.libraryToSelect(id: newId, in: libraryViewModel.libraries,
                                                         currentId: libraryViewModel.selectedLibrary?.id) else { return }
                Task { await libraryViewModel.selectLibrary(library) }
            })
    }

    var body: some View {
        Menu {
            Picker(selection: selection) {
                ForEach(libraryViewModel.libraries) { library in
                    LibrarySwitcherRowLabel(library: library)
                        .tag(Optional(library.id))
                }
            } label: {
                Text("Library")
            }
            .pickerStyle(.inline)
        } label: {
            // Batch 218 (R10.7): one glyph for this action on both screens. iPhone Duo (§2):
            // titled Label so the item can sit in the side bar.
            Label("Switch library", systemImage: "square.stack.fill")
        }
    }
}

/// Batch 505 (B7): one library in the switcher, with its own icon when it has a match (Batch 492 L2).
private struct LibrarySwitcherRowLabel: View {
    let library: Library

    var body: some View {
        if let symbol = library.symbolName {
            Label(library.name, systemImage: symbol)
        } else {
            Text(verbatim: library.name)
        }
    }
}
