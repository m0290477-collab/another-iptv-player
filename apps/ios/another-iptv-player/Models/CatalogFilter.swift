import Foundation

/// Build 61 (B8, C1): advanced filter facets for Movies / Series.
///
/// Facets are built ONLY from values actually present in the loaded
/// catalog (genres split from the records' own `genre` strings, years
/// parsed from their own `releaseDate`s, countries from their own
/// `country` field where the provider supplied one). A facet with no
/// values in the catalog produces no UI — nothing is invented.
///
/// Country honesty note: the Xtream list endpoints
/// (get_vod_streams / get_series) carry no country field; a movie's
/// country arrives only via get_vod_info (persisted to
/// `DBVODStream.country` when the provider returns one), and series
/// records carry no country at all. The country facet therefore
/// appears only when at least one loaded record actually has one.
nonisolated enum CatalogFacets {
    static func splitGenres(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func year(of releaseDate: String?) -> Int? {
        DetailFormatting.releaseYear(from: releaseDate)
    }

    /// Distinct facet values present in a movie list.
    static func vodFacets(in items: [DBVODStream]) -> (genres: [String], years: [Int], countries: [String]) {
        var genres = Set<String>()
        var years = Set<Int>()
        var countries = Set<String>()
        for item in items {
            for genre in splitGenres(item.genre) { genres.insert(genre) }
            if let year = year(of: item.releaseDate) { years.insert(year) }
            if let country = item.country?.trimmingCharacters(in: .whitespaces), !country.isEmpty {
                countries.insert(country)
            }
        }
        return (
            genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
            years.sorted(by: >),
            countries.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        )
    }

    /// Distinct facet values present in a series list (no country —
    /// series records carry none; see the honesty note above).
    static func seriesFacets(in items: [DBSeries]) -> (genres: [String], years: [Int]) {
        var genres = Set<String>()
        var years = Set<Int>()
        for item in items {
            for genre in splitGenres(item.genre) { genres.insert(genre) }
            if let year = year(of: item.releaseDate) { years.insert(year) }
        }
        return (
            genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
            years.sorted(by: >)
        )
    }
}

/// The user's facet selection for one list screen (screen-local state,
/// like the existing file-type / genre filters).
nonisolated struct CatalogFacetSelection: Equatable {
    var genres: Set<String> = []
    var years: Set<Int> = []
    var countries: Set<String> = []
    /// Minimum rating on the provider's 0–10 scale; nil = no floor.
    var minRating: Double? = nil

    var isEmpty: Bool {
        genres.isEmpty && years.isEmpty && countries.isEmpty && minRating == nil
    }

    mutating func clear() {
        genres.removeAll()
        years.removeAll()
        countries.removeAll()
        minRating = nil
    }

    func matches(genre: String?, releaseDate: String?, country: String?, rating: String?, rating5Based: Double?) -> Bool {
        if !genres.isEmpty {
            let itemGenres = Set(CatalogFacets.splitGenres(genre))
            if itemGenres.isDisjoint(with: genres) { return false }
        }
        if !years.isEmpty {
            guard let year = CatalogFacets.year(of: releaseDate), years.contains(year) else { return false }
        }
        if !countries.isEmpty {
            guard let country = country?.trimmingCharacters(in: .whitespaces), !country.isEmpty,
                  countries.contains(country) else { return false }
        }
        if let minRating {
            let value = ContentRating.normalizedRating10(rating: rating, rating5Based: rating5Based) ?? -1
            if value < minRating { return false }
        }
        return true
    }
}

nonisolated extension CatalogFacetSelection {
    func apply(to items: [VODWithCategory]) -> [VODWithCategory] {
        guard !isEmpty else { return items }
        return items.filter {
            matches(genre: $0.stream.genre, releaseDate: $0.stream.releaseDate,
                    country: $0.stream.country, rating: $0.stream.rating,
                    rating5Based: $0.stream.rating5Based)
        }
    }

    func apply(to items: [SeriesWithCategory]) -> [SeriesWithCategory] {
        guard !isEmpty else { return items }
        return items.filter {
            matches(genre: $0.series.genre, releaseDate: $0.series.releaseDate,
                    country: nil, rating: $0.series.rating,
                    rating5Based: $0.series.rating5Based)
        }
    }
}

// MARK: - Build 95 (W3): backup-channel variants

/// Backup copies of a channel, as providers name them in the raw
/// catalog: the primary channel's name plus a trailing backup
/// marker — "Bein_Sport HD 1_Back_1" is the owner-reported raw
/// example. Evidence check (build 95): NO literal backup suffix
/// exists anywhere in the app's code or fixtures — neither
/// `M3UParser` (names pass through verbatim: the EXTINF display
/// name, else tvg-name, else a URL-derived fallback) nor
/// `XtreamModels` / the Xtream importer normalizes channel names
/// at all, and `MockFixture` carries no backup-named channel.
/// The only in-code precedent for the naming is the Matches
/// Watch matcher (`WatchChannelMatch.isDeprioritised` in
/// MatchesExtras.swift), which treats a standalone "backup"
/// token in a channel name as a variant of a clean twin. The
/// patterns below are therefore the provider conventions around
/// that token, matched conservatively:
///
///  - a SEPARATED trailing token `back`, `backup`, `back up` or
///    `bkp` (any case), where the separator is whitespace, `_`,
///    `-`, `.` or an opening bracket — "…_Back_1", "… Back",
///    "… BACKUP", "… (Backup)", "… [BACKUP 1]";
///  - an optional trailing copy number, attached or separated
///    ("Back1", "Back_1", "Backup 2");
///  - stacked markers strip repeatedly ("… Back 1 Back 2").
///
/// The separator requirement is the false-positive guard: a
/// name that merely ENDS in the letters "back" ("Playback",
/// "Backstage") never matches, and a channel actually named
/// "Back"/"Backup" (no separator, no primary before it) stays
/// a primary. Detection is suffix-only — a marker anywhere
/// else in the name ("… BACKUP HD") is part of that channel's
/// own name, not a copy suffix.
///
/// This classifier NEVER deletes or renames anything: browse
/// surfaces use it to keep a backup variant from rendering as
/// its own tile next to its primary, and the variant stays
/// reachable wherever the raw catalog is browsed (the group
/// See-All grids, search, favorites, playback queues — see the
/// call sites). A backup whose primary is ABSENT from the list
/// being filtered (an orphan backup, or the primary was hidden
/// / dead-filtered first) is NOT suppressed — it is the only
/// copy of that channel the user has, so it keeps its tile.
nonisolated enum ChannelBackupClassifier {
    /// Trailing backup marker: 1+ separator chars, the marker
    /// word, an optional separated/attached copy number, and
    /// any closing brackets. Anchored at the end of the name.
    private static let suffixRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: "[\\s._\\-\\(\\[\\{]+(?:back\\s+up|backup|back|bkp)(?:[\\s._\\-]*([0-9]+))?[\\s\\)\\]\\}]*$",
            options: [.caseInsensitive]
        )
    }()

    /// The copy number of a backup variant (0 when the marker
    /// carries no number), or nil when `name` is not a backup
    /// variant of some primary channel.
    static func backupIndex(forName name: String) -> Int? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let match = suffixRegex.firstMatch(
                  in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)
              ),
              match.range.location > 0
        else { return nil }
        // Something name-like must precede the marker — a name
        // that is ONLY a marker is a primary, not a copy.
        let primary = (trimmed as NSString)
            .substring(to: match.range.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primary.isEmpty else { return nil }
        if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
            return Int((trimmed as NSString).substring(with: match.range(at: 1))) ?? 0
        }
        return 0
    }

    static func isBackup(name: String) -> Bool {
        backupIndex(forName: name) != nil
    }

    /// The primary channel's name: `name` with every trailing
    /// backup marker stripped ("Bein_Sport HD 1_Back_1" →
    /// "Bein_Sport HD 1"). A non-backup name returns unchanged.
    static func primaryName(forName name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Stacked markers ("… Back 1 Back 2") strip one per pass.
        for _ in 0..<3 {
            guard let match = suffixRegex.firstMatch(
                      in: result, range: NSRange(result.startIndex..., in: result)
                  ),
                  match.range.location > 0
            else { break }
            let stripped = (result as NSString)
                .substring(to: match.range.location)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !stripped.isEmpty else { break }
            result = stripped
        }
        return result
    }

    /// The grouping key two spellings of one channel share:
    /// the primary name folded (case + diacritics) and split on
    /// non-alphanumerics, so "Bein_Sport HD 1" and
    /// "Bein Sport HD 1" — and the latter's "_Back_1" copy —
    /// all key alike, while "… HD 1" and "… HD 2" stay distinct.
    static func primaryKey(forName name: String) -> String {
        primaryName(forName: name)
            .folding(options: [.caseInsensitive, .diacriticInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The primary keys present in a name list — the primaries
    /// a backup can be suppressed in favour of.
    static func primaryKeys(inNames names: [String]) -> Set<String> {
        var keys = Set<String>()
        for name in names where !isBackup(name: name) {
            keys.insert(primaryKey(forName: name))
        }
        return keys
    }

    /// True when `name` is a backup variant AND its primary is
    /// among `primaryKeys` — the one case where a browse tile
    /// for the variant would duplicate the primary's tile.
    static func isSuppressedBackup(name: String, primaryKeys: Set<String>) -> Bool {
        isBackup(name: name) && primaryKeys.contains(primaryKey(forName: name))
    }

    /// The browse-display form of a channel list: backup
    /// variants whose primary is also in the list drop out;
    /// primaries, orphan backups and every other channel keep
    /// their place and order. Playback queues, search results
    /// and See-All grids keep the unfiltered list.
    static func browseDisplayList<T>(_ items: [T], name: (T) -> String) -> [T] {
        let primaries = primaryKeys(inNames: items.map(name))
        guard !primaries.isEmpty else { return items }
        return items.filter { !isSuppressedBackup(name: name($0), primaryKeys: primaries) }
    }

    /// The backup variants of one primary within a list — the
    /// grouping half of the classifier, for surfaces that want
    /// to attach the copies to their primary explicitly.
    static func backups<T>(of primary: T, in items: [T], name: (T) -> String) -> [T] {
        let key = primaryKey(forName: name(primary))
        return items.filter {
            isBackup(name: name($0)) && primaryKey(forName: name($0)) == key
        }
    }
}
