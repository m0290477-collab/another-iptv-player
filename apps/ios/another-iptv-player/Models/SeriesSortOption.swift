import Foundation

/// Series list sort options using only data persisted at import time
/// (name, rating, lastModified). No metadata fetch required.
nonisolated enum SeriesSortOption: String, CaseIterable, Identifiable {
    /// Identity: preserve caller's ordering (sortIndex or search relevance).
    case defaultOrder
    case nameAsc
    case nameDesc
    case ratingDesc
    case recentlyAdded
    /// Build 61 (B8, C1): newest-first by release year.
    case yearDesc

    var id: String { rawValue }

    static let storageKey = "series.sortOption"

    var titleKey: String {
        switch self {
        case .defaultOrder: return "sort.default"
        case .nameAsc: return "sort.name_asc"
        case .nameDesc: return "sort.name_desc"
        case .ratingDesc: return "sort.rating_desc"
        case .recentlyAdded: return "sort.recently_added"
        case .yearDesc: return "filter.sort_year"
        }
    }

    var systemImage: String {
        switch self {
        case .defaultOrder: return "list.number"
        case .nameAsc: return "arrow.up"
        case .nameDesc: return "arrow.down"
        case .ratingDesc: return "star"
        case .recentlyAdded: return "clock"
        case .yearDesc: return "calendar"
        }
    }

    func apply(to items: [SeriesWithCategory]) -> [SeriesWithCategory] {
        switch self {
        case .defaultOrder:
            return items
        case .nameAsc:
            return items.sorted {
                $0.series.name.localizedCaseInsensitiveCompare($1.series.name) == .orderedAscending
            }
        case .nameDesc:
            return items.sorted {
                $0.series.name.localizedCaseInsensitiveCompare($1.series.name) == .orderedDescending
            }
        case .ratingDesc:
            // Build 92 (a04): same fix as the movie side — sort by
            // the ONE normalized value the cards display
            // (ContentRating.normalizedRating10, rating5Based-aware),
            // not the raw `rating` string. Keys computed once per
            // item, not per comparison.
            let keyed = items.map { item in
                (
                    item: item,
                    key: ContentRating.normalizedRating10(
                        rating: item.series.rating,
                        rating5Based: item.series.rating5Based
                    ) ?? -1
                )
            }
            return keyed
                .sorted { a, b in
                    if a.key != b.key { return a.key > b.key }
                    return a.item.series.sortIndex < b.item.series.sortIndex
                }
                .map(\.item)
        case .recentlyAdded:
            return items.sorted { a, b in
                // Series uses `lastModified` as its "added" analog.
                // B95-errors: this was parsed with strict `Int.init`
                // while EVERY other series "newest" computation
                // (PlaylistContentStore's shared ranking and
                // SeriesView's Newest grid) goes through the tolerant
                // CatalogTimestampParsing — panels that send
                // `last_modified` as a date string ("2024-05-01
                // 12:30:00", ISO-8601, "2024-05-01") produced NO
                // key here, so "Recently Added" silently degenerated
                // to provider (sortIndex) order under a newest-first
                // label. Unparseable values keep the old fallback
                // (Int.min, then sortIndex).
                let t1 = CatalogTimestampParsing.epochSeconds(from: a.series.lastModified) ?? Int.min
                let t2 = CatalogTimestampParsing.epochSeconds(from: b.series.lastModified) ?? Int.min
                if t1 != t2 { return t1 > t2 }
                return a.series.sortIndex < b.series.sortIndex
            }
        case .yearDesc:
            return items.sorted { a, b in
                let y1 = DetailFormatting.releaseYear(from: a.series.releaseDate) ?? Int.min
                let y2 = DetailFormatting.releaseYear(from: b.series.releaseDate) ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return a.series.sortIndex < b.series.sortIndex
            }
        }
    }
}

/// Genre filter for series. `genre` is populated at import, so this needs no
/// metadata backfill. Handles the common comma/slash/pipe-separated form.
/// Pure stateless namespace — called from background filtering tasks.
nonisolated enum SeriesGenre {
    static func split(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func available(in items: [SeriesWithCategory]) -> [String] {
        var set = Set<String>()
        for item in items {
            for genre in split(item.series.genre) { set.insert(genre) }
        }
        return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func filter(_ items: [SeriesWithCategory], selection: Set<String>) -> [SeriesWithCategory] {
        guard !selection.isEmpty else { return items }
        return items.filter { item in
            !Set(split(item.series.genre)).isDisjoint(with: selection)
        }
    }
}
