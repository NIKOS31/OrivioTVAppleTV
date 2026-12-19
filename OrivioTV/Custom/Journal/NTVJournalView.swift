import SwiftUI

/// The Library's « Journal » tab: what this profile finished, day by day.
/// OK on a line rates the film or the show.
struct NTVJournalPane: View {
    @EnvironmentObject private var theme: ThemeManager
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var ratings: RatingsStore

    /// Built off the body: a Trakt import can hold thousands of plays, and
    /// every remote press re-evaluates this view.
    @State private var days: [NTVJournal.Day] = []
    @State private var rating: NTVJournal.Entry?

    var body: some View {
        Group {
            if days.isEmpty {
                OrivioEmptyState(icon: "book.closed",
                                 title: "Le journal est vide",
                                 message: "Chaque film ou épisode que vous terminez s’inscrit ici, jour par jour.")
                    .frame(maxWidth: .infinity)
                    .frame(height: 460)
            } else {
                LazyVStack(alignment: .leading, spacing: OrivioSpacing.sm) {
                    Text("OK sur une ligne pour noter le film ou la série")
                        .font(.system(size: 23))
                        .foregroundStyle(theme.palette.textTertiary)
                        .padding(.bottom, OrivioSpacing.sm)
                    ForEach(days) { day in
                        Text(day.title)
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(theme.palette.textSecondary)
                            .padding(.top, OrivioSpacing.lg)
                            .accessibilityIdentifier("ntv.journal.day")
                        ForEach(day.entries) { entry in
                            Button { rating = entry } label: {
                                NTVJournalRow(entry: entry, note: ratings.rating(for: entry.contentID))
                            }
                            .buttonStyle(PlainCardButtonStyle())
                            .accessibilityIdentifier("ntv.journal.entry")
                        }
                    }
                }
                .frame(maxWidth: 1300, alignment: .leading)
                .pageInset()
                .padding(.bottom, OrivioSpacing.huge)
                .focusSection()
            }
        }
        .onAppear(perform: rebuild)
        .onChange(of: watched.items.count) { _, _ in rebuild() }
        .fullScreenCover(item: $rating) { entry in
            RatingPickerOverlay(title: entry.title, current: ratings.rating(for: entry.contentID)) { value in
                ratings.setRating(value, for: entry.contentID, type: entry.contentType)
                rating = nil
                ToastCenter.shared.show(value == nil ? "Note effacée" : "Note enregistrée", icon: "star.fill")
            } onCancel: { rating = nil }
            .environmentObject(theme)
        }
    }

    private func rebuild() {
        #if DEBUG
        if NTVJournalFixture.enabled {
            days = NTVJournal.days(from: NTVJournalFixture.items(), names: NTVJournalFixture.names)
            return
        }
        #endif
        days = NTVJournal.days(from: Array(watched.items.values), names: NTVJournalNames.all())
    }
}

private struct NTVJournalRow: View {
    @EnvironmentObject private var theme: ThemeManager
    @Environment(\.isFocused) private var isFocused
    let entry: NTVJournal.Entry
    let note: Int?

    var body: some View {
        let ink = SettingsInk(theme: theme, focused: isFocused)
        HStack(alignment: .firstTextBaseline, spacing: OrivioSpacing.lg) {
            Text(entry.time)
                .font(.system(size: 24, weight: .medium).monospacedDigit())
                .foregroundStyle(ink.tertiary)
                .frame(width: 90, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.system(size: ink.titleSize, weight: .semibold))
                    .foregroundStyle(ink.primary)
                    .lineLimit(1)
                if let detail = entry.detail {
                    Text(detail)
                        .font(.system(size: ink.subtitleSize))
                        .foregroundStyle(ink.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: OrivioSpacing.lg)
            if let note {
                Label("\(note)/10", systemImage: "star.fill")
                    .font(.system(size: 24, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink.accent)
                    .accessibilityLabel("Votre note : \(note) sur 10")
            }
        }
        .padding(.horizontal, OrivioSpacing.lg)
        .padding(.vertical, OrivioSpacing.md)
        .frame(minHeight: 84)
        .background(SettingsRowBackground(isFocused: isFocused))
        .accessibilityElement(children: .combine)
    }
}
