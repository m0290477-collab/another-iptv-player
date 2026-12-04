import Foundation

/// Movie list sort options that rely only on data already persisted at import
/// time (name, rating, added, containerExtension). No metadata fetch required.
nonisolated enum VODSortOption: String, CaseIterable, Identifiable {
    /// Keep the incoming order untouched (store's `sortIndex`, or search relevance
    /// when a query is active). Acts as an identity sort.
    case defaultOrder
    case nameAsc
    case nameDesc
    case ratingDesc
    case recentlyAdded
    /// Build 61 (B8, C1): newest-first by the record's own release
    /// year (parsed from `releaseDate`); undated items go last.
    case yearDesc

    var id: String { rawValue }

    static let storageKey = "vod.sortOption"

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

    func apply(to items: [VODWithCategory]) -> [VODWithCategory] {
        switch self {
        case .defaultOrder:
            // Identity: preserve caller's ordering (sortIndex or search relevance).
            return items
        case .nameAsc:
            return items.sorted {
                $0.stream.name.localizedCaseInsensitiveCompare($1.stream.name) == .orderedAscending
            }
        case .nameDesc:
            return items.sorted {
                $0.stream.name.localizedCaseInsensitiveCompare($1.stream.name) == .orderedDescending
            }
        case .ratingDesc:
            // Build 92 (a03 F1): sort by the ONE normalized value
            // the cards display (ContentRating.normalizedRating10 —
            // rating5Based-aware). The old comparator parsed the
            // raw `rating` string alone and ignored rating5Based,
            // so the order contradicted the ★ chips on the cards.
            // Keys are computed once per item, not per comparison.
            let keyed = items.map { item in
                (
                    item: item,
                    key: ContentRating.normalizedRating10(
                        rating: item.stream.rating,
                        rating5Based: item.stream.rating5Based
                    ) ?? -1
                )
            }
            return keyed
                .sorted { a, b in
                    if a.key != b.key { return a.key > b.key }
                    // Stable tie-break by API order so equal/unrated items stay grouped.
                    return a.item.stream.sortIndex < b.item.stream.sortIndex
                }
                .map(\.item)
        case .recentlyAdded:
            return items.sorted { a, b in
                // B95-errors (cross-team finding, Series + Data Layer
                // workers): this was parsed with strict `Int.init`
                // while EVERY other movie "newest" computation
                // (PlaylistContentStore's shared ranking, VODView's
                // Newest grid) goes through the tolerant
                // CatalogTimestampParsing — panels that send `added`
                // as a date string ("2024-05-01 12:30:00", ISO-8601,
                // "2024-05-01") produced NO key here, so "Recently
                // Added" silently degenerated to provider
                // (sortIndex) order under a newest-first label.
                // Epoch strings parse identically (the tolerant
                // parser tries Int first); unparseable values keep
                // the old fallback (Int.min, then sortIndex).
                let t1 = CatalogTimestampParsing.epochSeconds(from: a.stream.added) ?? Int.min
                let t2 = CatalogTimestampParsing.epochSeconds(from: b.stream.added) ?? Int.min
                if t1 != t2 { return t1 > t2 }
                return a.stream.sortIndex < b.stream.sortIndex
            }
        case .yearDesc:
            return items.sorted { a, b in
                let y1 = DetailFormatting.releaseYear(from: a.stream.releaseDate) ?? Int.min
                let y2 = DetailFormatting.releaseYear(from: b.stream.releaseDate) ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return a.stream.sortIndex < b.stream.sortIndex
            }
        }
    }
}

/// Helpers for the container-extension (file type) filter.
/// Pure stateless namespace — called from background filtering tasks.
nonisolated enum VODFileType {
    static func normalized(_ ext: String?) -> String? {
        guard let ext = ext?.trimmingCharacters(in: .whitespaces).lowercased(), !ext.isEmpty else { return nil }
        return ext
    }

    /// Distinct file types present in a list, sorted alphabetically. Returns fewer
    /// than 2 entries when there's nothing meaningful to filter on.
    static func available(in items: [VODWithCategory]) -> [String] {
        var set = Set<String>()
        for item in items {
            if let e = normalized(item.stream.containerExtension) { set.insert(e) }
        }
        return set.sorted()
    }

    /// Keeps only items whose file type is in `selection`. Empty selection = all.
    static func filter(_ items: [VODWithCategory], selection: Set<String>) -> [VODWithCategory] {
        guard !selection.isEmpty else { return items }
        return items.filter { item in
            guard let e = normalized(item.stream.containerExtension) else { return false }
            return selection.contains(e)
        }
    }
}
