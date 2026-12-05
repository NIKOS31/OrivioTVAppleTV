import SwiftUI

/// History changes invalidate this small leaf, not the search result grids.
struct NTVRecentSearchRow: View {
    @EnvironmentObject private var profiles: ProfileStore
    @ObservedObject private var history = NTVRecentSearches.current
    @FocusState private var focusedQuery: String?
    var onFocusSearch: () -> Void = {}
    let onSelect: (String) -> Void

    var body: some View {
        let profile = profiles.activeProfileID
        let queries = history.queries(profile: profile)
        if !queries.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                Text("Recherches récentes").font(.system(size: 29, weight: .semibold))
                ScrollView(.horizontal) {
                    HStack(spacing: 20) {
                        ForEach(queries, id: \.self) { query in
                            Button { onSelect(query) } label: {
                                // Wide enough for its menu: tvOS opens none on a narrow control.
                                Label(query, systemImage: "clock.arrow.circlepath")
                                    .lineLimit(1).frame(minWidth: 160, maxWidth: 320, alignment: .leading)
                            }
                            .buttonStyle(NTVActionButtonStyle())
                            .focused($focusedQuery, equals: query)
                            .accessibilityLabel("Rechercher à nouveau : \(query)")
                            .accessibilityIdentifier("ntv.search.recent.query.\(query)")
                            .accessibilityHint("Appui prolongé pour supprimer cette recherche.")
                            .contextMenu {
                                // No destructive role: tvOS refuses to open such a menu.
                                Button("Supprimer cette recherche", systemImage: "trash") {
                                    history.remove(query, profile: profile)
                                    if history.queries(profile: profile).isEmpty { onFocusSearch() }
                                }
                            }
                        }
                        // Last in the row, after the queries it clears.
                        Button("Tout effacer") {
                            onFocusSearch()
                            history.clear(profile: profile)
                        }
                        .buttonStyle(NTVActionButtonStyle())
                        .accessibilityIdentifier("ntv.search.recent.clear")
                    }.padding(8)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                // The buttons draw no platter at rest: pull the row out by their
                // inner padding (30) so the first icon sits by the heading and the
                // posters, 75 px further in before. The row's own 8 stay, so the
                // lifted platter keeps clear of the screen edge.
                .padding(.horizontal, -30)
                // A horizontal ScrollView otherwise takes all remaining
                // height from Search's VStack and squeezes out the posters.
                .frame(height: 98)
                // Full-width section: Down from the Discover button (trailing)
                // must not skip the history for the posters.
                .focusSection()
            }
            .focusSection()
            // Entering the history lands on the latest search. The field's
            // focus stop is its Rechercher button, at the far right, so the
            // nearest control below it was Tout effacer (owner's TV, 3 Dec 2026).
            .defaultFocus($focusedQuery, queries.first, priority: .userInitiated)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ntv.search.recent")
        }
    }
}
