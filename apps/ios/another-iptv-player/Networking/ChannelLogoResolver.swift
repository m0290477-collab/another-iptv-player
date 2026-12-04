import Foundation

/// Build 94 (B6, sharpness lever 1): channel-logo resolution.
///
/// The panel's `stream_icon` / `tvg-logo` is typically a 100–200 px
/// image; displayed on the 168 pt-wide channel tile (504 px at 3x)
/// it upscales soft no matter how correct the decode pipeline is
/// (build 95 sharpness audit). The free iptv-org database carries
/// genuinely larger logos for the same channels. This resolver
/// prefers the library logo over the panel logo when a confident
/// match exists, and falls back to the panel logo on any miss,
/// any doubt, or while the library is still loading.
///
/// Data source — VERIFIED LIVE 2026-11-21 (see build report):
/// the current iptv-org API no longer embeds logos in
/// channels.json. The live shape is two static files on GitHub
/// Pages, no auth, no key:
///   - https://iptv-org.github.io/api/channels.json
///     ~8.0 MB, 31,850 entries: {id, name, alt_names, …} — NO logo.
///   - https://iptv-org.github.io/api/logos.json
///     ~5.8 MB, 35,669 entries:
///     {channel (id), feed, in_use, width, height, format, url}.
/// Both are fetched ONCE in the background, reduced to a compact
/// id→logo / normalized-name→logo index (only the single best
/// raster logo per channel is kept), and ONLY that index is
/// persisted to disk (~a few MB). The index doubles as the
/// per-channel resolved-URL cache: after the first successful
/// build, matches are disk lookups, never per-scroll network work.
/// A stale index (7 days) is served immediately and refreshed in
/// the background. SVG logos are excluded — the image pipeline
/// cannot decode SVG — as are logos flagged not-in-use.
///
/// Build 95 (IMG-logos) — measured source limits (live
/// logos.json, 2026-11-22; 30,144 channels carry a usable
/// raster logo): the KEPT logo reaches the tile's 504 px need
/// for only ~43% of channels; ~31% land at 240–503 px, ~19% at
/// 120–239 px and ~7% below 120 px — below-504 sources upscale
/// soft on the tile no matter how exact the decode is, and the
/// ~26% under the 240 px gate in `url()` fall back to the panel
/// logo unless the panel has none. 552 channels offer ONLY an
/// SVG or not-in-use logo and get no library logo at all.
/// Fallback order (verified unchanged): tvg-id → normalized
/// name → panel logo.
enum ChannelLogoResolver {

    /// The one entry point for channel-logo call sites. Returns
    /// the library logo when matched, else the panel logo parsed
    /// through the usual lenient front door.
    static func url(tvgId: String?, name: String?, panelLogo: String?) -> URL? {
        ChannelLogoLibrary.shared.kickOff()
        let panelTrimmed = panelLogo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let match = ChannelLogoLibrary.shared.match(tvgId: tvgId, name: name) {
            // Prefer the library logo when the panel has none, or
            // when the library logo is genuinely large (its known
            // width clears the tile's 504 px display size at least
            // halfway — a 240 px+ source upscales far less than
            // the typical 100–200 px panel icon, and for an exact
            // tvg-id match a smaller library logo still beats an
            // unknown panel one only when the panel is missing).
            // Build 98 (F1): a NAME-only match (the channel has no
            // tvg-id for the exact path) accepts at ≥200 px — the
            // 240 gate stranded the beIN-class logos on the small
            // panel asset even after the name fold below made the
            // match. The tvg-id path keeps the 240 gate: an exact
            // id match is certain, so certainty, not size, is what
            // it trades on.
            let gate = match.viaId ? 240 : 200
            if panelTrimmed.isEmpty || match.entry.width >= gate {
                return ArtworkURL.url(from: match.entry.urlString)
            }
        }
        return ArtworkURL.url(from: panelLogo)
    }

    /// Name normalization shared by index building and lookup:
    /// lowercase, diacritic-folded, bracketed segments dropped,
    /// a leading short country prefix ("us:") dropped, punctuation
    /// turned to spaces, and quality suffix tokens (HD/FHD/UHD/SD/
    /// 4K/1080p/…) removed wherever they appear as whole tokens.
    /// Both sides of a match pass through this exact function, so
    /// "CNN HD", "CNN (US)" and "US: CNN" all reduce to "cnn".
    static func normalizedName(_ raw: String) -> String {
        var s = raw.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        // Drop (...) and [...] segments (region / package notes).
        s = s.replacingOccurrences(
            of: "\\([^)]*\\)|\\[[^\\]]*\\]",
            with: " ",
            options: .regularExpression
        )
        // Drop a leading "xx:" / "xx|" country-style prefix.
        if let sep = s.firstIndex(where: { $0 == ":" || $0 == "|" }) {
            let prefix = s[..<sep].trimmingCharacters(in: .whitespaces)
            if prefix.count <= 4, !prefix.contains(" ") {
                s = String(s[s.index(after: sep)...])
            }
        }
        // Punctuation → space, then tokenize.
        let qualityTokens: Set<String> = [
            "hd", "fhd", "uhd", "sd", "4k", "8k", "hevc",
            "1080p", "720p", "576p", "480p", "360p", "2160p",
            "h265", "h264",
        ]
        let spaced = s.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        let tokens = String(spaced)
            .split(separator: " ")
            .map(String.init)
            .filter { !qualityTokens.contains($0) }
            // Build 98 (F1): fold the plural of the two generic
            // vocabulary words — the panel's "Bein Sport 1" and
            // iptv-org's "beIN Sports 1" differed by exactly this
            // token and never matched, so the resolver fell back
            // to the small panel logo (the blurry beIN tiles).
            // Symmetric by construction (index build and lookup
            // share this function) and deliberately narrow: no
            // generic trailing-s strip, which would corrupt
            // legitimate tokens ("news", "plus").
            .map { token -> String in
                switch token {
                case "sports": return "sport"
                case "channels": return "channel"
                default: return token
                }
            }
        return tokens.joined(separator: " ")
    }
}

/// The persisted logo index + its one-time background build.
/// Thread-safe via a single lock; all disk/network work happens
/// off the caller's thread.
final class ChannelLogoLibrary {
    static let shared = ChannelLogoLibrary()

    struct LogoEntry: Codable, Equatable {
        var urlString: String
        var width: Int
    }

    private struct PersistedIndex: Codable {
        var builtAt: TimeInterval
        var byId: [String: LogoEntry]
        var byName: [String: LogoEntry]
    }

    private static let channelsURL = URL(string: "https://iptv-org.github.io/api/channels.json")!
    private static let logosURL = URL(string: "https://iptv-org.github.io/api/logos.json")!
    /// Rebuild from the network at most weekly; the upstream
    /// files change daily but logo assignments are stable.
    private static let maxIndexAge: TimeInterval = 7 * 24 * 3600

    private let lock = NSLock()
    private var byId: [String: LogoEntry] = [:]
    private var byName: [String: LogoEntry] = [:]
    private var didKickOff = false
    private var isReady = false

    private init() {}

    // MARK: - Lookup

    /// tvg-id first (exact, case-insensitive — iptv-org ids are
    /// case-sensitive in the file but panel epg ids vary in case,
    /// so the index is keyed lowercased), then normalized name.
    /// Build 98 (F1): the result reports WHICH path matched —
    /// `url()` applies a lower size gate to name-only matches.
    func match(tvgId: String?, name: String?) -> (entry: LogoEntry, viaId: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard isReady else { return nil }
        if let tvgId {
            let key = tvgId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, let entry = byId[key] { return (entry, true) }
        }
        if let name {
            let key = ChannelLogoResolver.normalizedName(name)
            if !key.isEmpty, let entry = byName[key] { return (entry, false) }
        }
        return nil
    }

    // MARK: - Lifecycle

    /// Idempotent: the first logo request starts the one-time
    /// load (disk first, network refresh behind it). Never blocks
    /// the caller — until the index is ready, `match` returns nil
    /// and call sites render the panel logo exactly as before.
    func kickOff() {
        lock.lock()
        if didKickOff { lock.unlock(); return }
        didKickOff = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var needsFetch = true
            if let persisted = self.loadPersistedIndex() {
                self.install(persisted)
                needsFetch = Date().timeIntervalSince1970 - persisted.builtAt > Self.maxIndexAge
            }
            if needsFetch {
                self.fetchAndBuild()
            }
        }
    }

    private func install(_ index: PersistedIndex) {
        lock.lock()
        byId = index.byId
        byName = index.byName
        isReady = true
        lock.unlock()
    }

    // MARK: - Disk persistence

    private var indexFileURL: URL? {
        guard let dir = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first else { return nil }
        let folder = dir.appendingPathComponent("ChannelLogoLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true
        )
        // Build 98 (F1): v2 — the persisted byName keys are
        // normalized names, and the build-98 plural fold changed
        // normalization; a v1 index would miss every folded key
        // until its weekly rebuild. The new filename forces one
        // fresh build on first launch after the update (panel
        // logos serve meanwhile, exactly like a first install).
        return folder.appendingPathComponent("logo-index-v2.json")
    }

    private func loadPersistedIndex() -> PersistedIndex? {
        guard let file = indexFileURL,
              let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(PersistedIndex.self, from: data),
              !decoded.byId.isEmpty else { return nil }
        return decoded
    }

    private func persist(_ index: PersistedIndex) {
        guard let file = indexFileURL,
              let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: - Network build

    /// Fetches both iptv-org files concurrently, reduces them to
    /// the best-logo index and persists it. Any failure leaves the
    /// previous state untouched (panel logos keep working).
    private func fetchAndBuild() {
        let group = DispatchGroup()
        var channelsData: Data?
        var logosData: Data?
        let dataLock = NSLock()
        for (url, isChannels) in [(Self.channelsURL, true), (Self.logosURL, false)] {
            group.enter()
            let request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 60
            )
            URLSession.shared.dataTask(with: request) { data, response, _ in
                defer { group.leave() }
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let data else { return }
                dataLock.lock()
                if isChannels { channelsData = data } else { logosData = data }
                dataLock.unlock()
            }.resume()
        }
        group.wait()
        guard let channelsData, let logosData,
              let built = Self.buildIndex(channelsData: channelsData, logosData: logosData)
        else { return }
        install(built)
        persist(built)
    }

    /// Pure reduction of the two upstream files to the index.
    /// Kept static and side-effect free so the shape handling is
    /// auditable in one place:
    ///   logos.json    — one row per logo: {channel, url, width,
    ///                   height, format, in_use}. Keep, per
    ///                   channel, the in-use RASTER logo (no SVG —
    ///                   undecodable by the pipeline) with the
    ///                   largest width.
    ///   channels.json — {id, name, alt_names}. Maps each
    ///                   channel's display + alternative names,
    ///                   normalized, onto its best logo.
    ///
    /// Build 95 (IMG-logos) — variant choice, measured against
    /// the live logos.json fetched 2026-11-22 (35,669 rows /
    /// 30,696 channels): only 1,631 channels offer more than one
    /// usable raster variant at all, so for ~95% of channels the
    /// single offered URL is kept as-is — there is no bigger
    /// variant to prefer (honest source limit). Where variants
    /// DO exist, "largest" is now a deterministic score instead
    /// of first-row-wins on ties (293 channels have width ties):
    ///   1. larger width (the sharpness term — the tile needs
    ///      504 px and only ~43% of best logos reach it);
    ///   2. at equal width, a transparency-capable format
    ///      (PNG/WebP) over JPEG/GIF — a JPEG logo carries a
    ///      baked opaque background that boxes the logo on the
    ///      dark card gradient, a PNG of the same width does
    ///      not (286 multi-variant channels mix formats);
    ///   3. larger height, then the URL string itself, so the
    ///      choice never depends on upstream row order.
    /// Height/format are used only inside this reduction; the
    /// persisted `LogoEntry` still stores just url + width (the
    /// `url()` gate's only input), so the on-disk schema — and
    /// existing persisted indexes — are unchanged.
    private static func buildIndex(channelsData: Data, logosData: Data) -> PersistedIndex? {
        guard let logosRaw = (try? JSONSerialization.jsonObject(with: logosData)) as? [[String: Any]],
              let channelsRaw = (try? JSONSerialization.jsonObject(with: channelsData)) as? [[String: Any]]
        else { return nil }

        /// Transient per-variant score for the reduction above;
        /// never persisted.
        struct VariantCandidate {
            var entry: LogoEntry
            var height: Int
            var formatRank: Int

            /// True when `self` should replace `other` as the
            /// channel's kept logo under the build-95 score.
            func beats(_ other: VariantCandidate) -> Bool {
                if entry.width != other.entry.width { return entry.width > other.entry.width }
                if formatRank != other.formatRank { return formatRank > other.formatRank }
                if height != other.height { return height > other.height }
                return entry.urlString < other.entry.urlString
            }
        }

        var bestByChannel: [String: LogoEntry] = [:]
        var bestCandidate: [String: VariantCandidate] = [:]
        for row in logosRaw {
            guard let channel = row["channel"] as? String,
                  let urlString = row["url"] as? String,
                  !urlString.isEmpty else { continue }
            if let inUse = row["in_use"] as? Bool, !inUse { continue }
            let format = (row["format"] as? String)?.uppercased() ?? ""
            if format == "SVG" || urlString.lowercased().hasSuffix(".svg") { continue }
            let width = (row["width"] as? NSNumber)?.intValue ?? 0
            let height = (row["height"] as? NSNumber)?.intValue ?? 0
            // Transparency-capable raster formats rank above
            // opaque ones at equal width (see header note).
            let formatRank = (format == "PNG" || format == "WEBP") ? 1 : 0
            let candidate = VariantCandidate(
                entry: LogoEntry(urlString: urlString, width: width),
                height: height,
                formatRank: formatRank
            )
            let key = channel.lowercased()
            if let existing = bestCandidate[key], !candidate.beats(existing) { continue }
            bestCandidate[key] = candidate
            bestByChannel[key] = candidate.entry
        }
        guard !bestByChannel.isEmpty else { return nil }

        var nameIndex: [String: LogoEntry] = [:]
        for row in channelsRaw {
            guard let id = row["id"] as? String,
                  let entry = bestByChannel[id.lowercased()] else { continue }
            var names: [String] = []
            if let name = row["name"] as? String { names.append(name) }
            if let alts = row["alt_names"] as? [String] { names.append(contentsOf: alts) }
            for rawName in names {
                let key = ChannelLogoResolver.normalizedName(rawName)
                guard !key.isEmpty else { continue }
                // First channel to claim a normalized name keeps
                // it unless a later one carries a larger logo.
                if let existing = nameIndex[key], existing.width >= entry.width { continue }
                nameIndex[key] = entry
            }
        }

        return PersistedIndex(
            builtAt: Date().timeIntervalSince1970,
            byId: bestByChannel,
            byName: nameIndex
        )
    }
}
