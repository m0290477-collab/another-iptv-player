import SwiftUI

/// Horizontal shelves with group (group-title) headings. The same pattern as the Xtream Live TV view.
struct M3UChannelsView: View {
    static let hiddenCategoryType = "m3u"

    let playlist: Playlist
    @ObservedObject private var store = M3UContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var hiddenChannelStore = HiddenChannelStore.shared
    @ObservedObject private var orderStore = CategoryOrderStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    // Build 93 (E1, C5#5): Downloads is hosted ONCE by
    // M3UDashboardView (build 92); the header button reaches it
    // through the environment, exactly like Home's.
    @Environment(\.openDownloadsSheet) private var openDownloadsSheet

    /// Build 93 (E1, C1#3): the M3U sort preference — the same
    /// LiveSortOption set as the Xtream side, its own storage
    /// key so the two dashboards stay independent.
    @AppStorage(LiveSortOption.m3uStorageKey) private var sortRaw = LiveSortOption.defaultOrder.rawValue
    /// Build 93 (E1, C5#5): the notifications sheet state —
    /// Home's bell, mirrored on this tab's header.
    @State private var showNotificationsSheet = false

    private var currentSort: LiveSortOption {
        LiveSortOption(rawValue: sortRaw) ?? .defaultOrder
    }

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?

    /// The groups filtered after a search.
    @State private var displayGroups: [String] = []
    @State private var displayChannelsByGroup: [String: [DBM3UChannel]] = [:]

    /// Category jump: whether the picker sheet is open, and the most recently requested group (for scrollTo).
    @State private var showingCategoryPicker = false
    /// Build 80 (item 13, F3): unsanitizable-URL tap alert.
    @State private var showPlayFailure = false
    @State private var pendingScrollTarget: String? = nil

    /// The groups to show in the shelf list (hidden ones removed). The picker sees all groups.
    private var visibleShelfGroups: [String] {
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: Self.hiddenCategoryType)
        return orderStore.applyOrder(
            displayGroups.filter { !hidden.contains($0) },
            playlistId: playlist.id, type: Self.hiddenCategoryType
        ) { $0 }
    }

    var body: some View {
        // Build 90 (M3U parity, the build-89 item 3 pattern): the
        // header/search moved out of the navigation bar — the
        // app's shared in-view search field sits fixed above the
        // content (the Favorites pattern; NEVER inside the
        // ScrollViewReader-anchored scroll view — the build-81
        // lesson), the title + actions live in an in-scroll
        // header row (see shelvesList), and the navigation bar
        // is hidden on this tab root. Search wiring is
        // unchanged: the same searchText → 250 ms debounce →
        // debouncedQuery → recomputeFilter chain, and clearing
        // the field restores the full list instantly through
        // the same empty-query path the old `.searchable`
        // dismissal used.
        // Build 95 (speed): `visibleShelfGroups` is computed
        // ONCE per body pass and handed to the shelf list — it
        // used to be re-evaluated for the empty check below and
        // again by the shelf list's ForEach, each evaluation
        // re-filtering the group list and re-applying the saved
        // category order, on every store publish (which fire
        // repeatedly while a catalog loads progressively). The
        // category-picker sheet still reads the property
        // directly; that closure is evaluated only when the
        // sheet is presented.
        let visibleGroups = visibleShelfGroups
        return VStack(spacing: 0) {
            CatalogSearchField(text: $searchText, placeholder: L("m3u.search_placeholder"))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)

            if store.isLoading && store.channels.isEmpty {
                VStack(spacing: 16) {
                    BrandedLoader()
                    Text(L("m3u.loading"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.channels.isEmpty {
                // Build 92 (a20 F3): a FAILED load shows the real
                // error with an in-place Retry — the shared
                // CatalogLoadErrorView pattern the Xtream tabs
                // use — instead of the bare "No channels" state.
                // The error used to surface only as a one-time
                // dashboard alert; dismissing it left this tab on
                // a dead end with no way to retry. The
                // empty/failed state lives in a ScrollView so
                // pull-to-refresh works here too, not only on the
                // populated list.
                GeometryReader { geo in
                    ScrollView {
                        Group {
                            if let loadError = store.loadError,
                               store.activePlaylistId == playlist.id {
                                CatalogLoadErrorView(message: loadError) {
                                    Task { await store.loadPlaylist(playlist) }
                                }
                            } else {
                                VStack(spacing: 12) {
                                    Image(systemName: "tv.slash")
                                        .font(.largeTitle)
                                        .foregroundColor(.secondary)
                                    Text(L("m3u.empty.no_channel"))
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .refreshable {
                        // Same independent-Task pattern as the
                        // populated list's pull-to-refresh.
                        let work = Task { await refreshCatalog() }
                        await work.value
                        if store.loadError == nil {
                            Haptics.success()
                            AppSound.play(.refreshSuccess)
                        }
                    }
                }
            } else if visibleGroups.isEmpty {
                // Build 90: the designed surface-card empty state
                // (the Favorites pattern) instead of a bare icon
                // floating on the background.
                VStack(spacing: AppTheme.spacingCardGap) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 72, height: 72)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(L("list.no_result"))
                        .font(AppTheme.fontCardTitle)
                }
                .padding(24)
                .background(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous).fill(AppTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous).stroke(AppTheme.cardBorderColor, lineWidth: 1))
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                shelvesList(visibleGroups: visibleGroups)
            }
        }
        // Build 90: the navigation bar is hidden on this tab
        // root (the dashboardNavigation hidden-branch idiom);
        // the two actions its toolbar carried — Favorites and
        // the category jump — live in the in-scroll header pill
        // now, in exactly one place.
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .alert(L("playback.error.failed_to_start"), isPresented: $showPlayFailure) {
            Button(L("common.ok")) { showPlayFailure = false }
        }
        .sheet(isPresented: $showingCategoryPicker) {
            CategoryPickerSheet(
                title: L("category_picker.title"),
                // B1 (Round 14): hidden groups are NOT jump targets —
                // the picker lists visible groups only.
                entries: visibleShelfGroups.map { g in
                    CategoryPickerSheet.Entry(
                        id: g,
                        name: M3UContentStore.displayName(forGroup: g),
                        count: displayChannelsByGroup[g]?.count ?? 0
                    )
                },
                playlistId: playlist.id,
                type: Self.hiddenCategoryType
            ) { id in
                showingCategoryPicker = false
                pendingScrollTarget = id
            }
        }
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            // On switching to an empty search there is no debounce wait — show the full list instantly.
            let trimmed = new.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                debouncedQuery = ""
                applyFull()
                return
            }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .task(id: debouncedQuery) { await recomputeFilter() }
        .onChange(of: store.channels) { _, _ in
            // As the store updates, re-apply the current search (if empty, the full list).
            Task { await recomputeFilter() }
        }
        // Build 61 (B8, C10/H2): pin/hide changes re-run the filter.
        .onChange(of: pinnedStore.version) { _, _ in Task { await recomputeFilter() } }
        .onChange(of: hiddenChannelStore.version) { _, _ in Task { await recomputeFilter() } }
        // Build 93 (E1, C1#3): a sort change re-runs the same
        // filter pass (its empty-query branch republishes the
        // full list in the new order).
        .onChange(of: sortRaw) { _, _ in Task { await recomputeFilter() } }
        // Build 93 (E1, C5#5): the notifications sheet — Home's
        // host pattern, verbatim.
        .sheet(isPresented: $showNotificationsSheet) {
            NavigationStack {
                NotificationsView(playlist: playlist)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.close")) { showNotificationsSheet = false }
                        }
                    }
            }
        }
        .onAppear { applyFull() }
        .cinematicBackground()
    }

    /// Return to the full-list view instantly (skip the debounce).
    /// Build 61 (B8): still applies the pin/hide transform.
    /// Build 95 (W3): the shelf publish additionally runs the
    /// backup-variant pass (see `browseDisplayByGroup`), and a
    /// group the combined passes emptied completely leaves the
    /// shelf list instead of rendering an empty header.
    private func applyFull() {
        guard playlist.id == store.activePlaylistId else { return }
        let processed = Self.processedByGroup(
            store.channelsByGroup, playlistId: playlist.id
        )
        let browse = Self.browseDisplayByGroup(processed, playlistId: playlist.id)
        displayGroups = store.groupNames.filter { group in
            let browseEmpty = browse[group]?.isEmpty ?? true
            let processedEmpty = processed[group]?.isEmpty ?? true
            return !browseEmpty || processedEmpty
        }
        displayChannelsByGroup = browse
    }

    /// Build 95 (W3): the browse-display form of a processed
    /// by-group map — backup variants (see
    /// `ChannelBackupClassifier` in CatalogFilter.swift) whose
    /// primary channel is present anywhere in the map drop out
    /// of the SHELF lists, so one channel no longer renders as
    /// two look-alike tiles ("Bein_Sport HD 1" beside
    /// "Bein_Sport HD 1_Back_1"). Deliberately shelf-only:
    /// `M3UGroupDetailView` (the shelf header's See-All grid)
    /// keeps publishing `processedByGroup` unfiltered, search
    /// keeps the raw store list, and playback queues built
    /// from the detail grid still contain the variants — no
    /// channel becomes unreachable, it just stops duplicating
    /// its primary on the browse shelves. Two exemptions keep
    /// a variant's tile: it is PINNED (the user's explicit
    /// placement wins), or its primary is absent from the map
    /// (hidden / dead-filtered / in no group) — an orphan
    /// backup is the only copy of that channel on screen.
    nonisolated static func browseDisplayByGroup(
        _ processed: [String: [DBM3UChannel]], playlistId: UUID
    ) -> [String: [DBM3UChannel]] {
        let primaries = ChannelBackupClassifier.primaryKeys(
            inNames: processed.values.flatMap { $0.map(\.name) }
        )
        guard !primaries.isEmpty else { return processed }
        let pinned = PinnedChannelStore.pinnedM3UIds(playlistId: playlistId)
        return processed.mapValues { items in
            items.filter {
                pinned.contains($0.id)
                    || !ChannelBackupClassifier.isSuppressedBackup(
                        name: $0.name, primaryKeys: primaries
                    )
            }
        }
    }

    /// Build 61 (B8, C10/H2): hidden channels drop out, pins lead
    /// each group (O7) — shared by the instant and filtered paths.
    /// Build 93 (E1, C1#3): the M3U sort runs between the hidden
    /// filter and the pinned partition — the M3U list had NO
    /// sorting at all while the Xtream side had four options.
    /// The preference is read from UserDefaults here (the same
    /// nonisolated pattern the hidden/pinned reads use), so
    /// every caller — instant path, detached filter pass, group
    /// detail — publishes the same order.
    nonisolated static func processedByGroup(
        _ raw: [String: [DBM3UChannel]], playlistId: UUID
    ) -> [String: [DBM3UChannel]] {
        let hidden = HiddenChannelStore.hiddenM3UIds(playlistId: playlistId)
        let pinned = PinnedChannelStore.pinnedM3UIds(playlistId: playlistId)
        let sort = LiveSortOption(
            rawValue: UserDefaults.standard.string(forKey: LiveSortOption.m3uStorageKey) ?? ""
        ) ?? .defaultOrder
        var out: [String: [DBM3UChannel]] = [:]
        for (g, items) in raw {
            let visible = items.filter { !hidden.contains($0.id) }
            let sorted = sort.applyM3U(to: visible, playlistId: playlistId)
            out[g] = ChannelOrdering.pinnedFirstM3U(sorted, pinned: pinned)
        }
        return out
    }

    private func shelvesList(visibleGroups: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Build 90: the in-scroll tab header (title +
                    // actions pill) — it scrolls away with the
                    // content, the build-89 item 3 pattern.
                    m3uHeaderRow

                    // Continue watching: at the top when there is no search.
                    if debouncedQuery.isEmpty {
                        ContinueWatchingRow(
                            playlist: playlist,
                            destination: {
                                WatchHistoryListView(playlist: playlist, typeFilter: nil) { item in
                                    presentHistoryItem(item)
                                }
                            },
                            onPlay: { item in
                                presentHistoryItem(item)
                            }
                        )
                    }

                    ForEach(visibleGroups, id: \.self) { group in
                        M3UGroupShelfRow(
                            playlist: playlist,
                            group: group,
                            items: displayChannelsByGroup[group] ?? [],
                            onChannelSelected: { channel in
                                present(channel)
                            }
                        )
                        .equatable()
                        // Build 95 (FX-APP W4): the group
                        // sections themselves take the shared
                        // one-shot section entrance, matching
                        // the section treatment on the Home /
                        // Favorites surfaces — the row fades
                        // and settles once per appearance,
                        // fully stilled by the EffectsGate.
                        .sectionAppear()
                        .id(group)
                    }
                }
                // Build 95 (FX-APP W4): a search or sort swap
                // crossfades quietly through the shared
                // contentIn token instead of hard-cutting the
                // shelf stack — opacity only, no slides, and
                // Motion.animate stills both under Reduce
                // Motion / motion-off.
                .animation(Motion.animate(Motion.contentIn), value: debouncedQuery)
                .animation(Motion.animate(Motion.contentIn), value: sortRaw)
            }
            .refreshable {
                // Independent Task: so the refreshable cancellation doesn't propagate to the requests (see LiveStreamsView).
                let work = Task { await refreshCatalog() }
                await work.value
                // C12: success haptic + UI sound on real completion.
                if store.loadError == nil {
                    Haptics.success()
                    AppSound.play(.refreshSuccess)
                }
            }
            .onChange(of: pendingScrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .top)
                }
                // Reset; so onChange fires again if the same group is selected again.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    pendingScrollTarget = nil
                }
            }
        }
    }

    /// Build 90: the tab's title + actions pill, built to sit
    /// INSIDE the scroll flow (the navigation bar is hidden on
    /// this tab — see the body note). The pill carries the exact
    /// actions the nav toolbar carried: the Favorites star and
    /// the category jump. One pill, one place — no action exists
    /// twice on this tab. Mirrors Live TV's liveTabHeaderRow.
    private var m3uHeaderRow: some View {
        HStack(alignment: .center, spacing: AppTheme.spacingCardGap) {
            Text(L("dashboard.channels"))
                .font(.largeTitle.weight(.bold))
                .lineLimit(1)
                // Build 93 (E1): the pill carries more actions
                // now (sort/downloads/bell) — the title
                // scales down on narrow widths instead of
                // pushing the pill off-screen.
                .minimumScaleFactor(0.6)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                NavigationLink {
                    M3UFavoritesView(playlist: playlist)
                } label: {
                    Image(systemName: "star.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("favorites.title"))

                // Build 95 (dedup): the build-93 search SCREEN
                // entry is gone — this tab already carries ONE
                // search surface, the pinned in-view field above
                // the shelves, which searches the whole channel
                // list by name/number and plays results from the
                // shelves it filters. Two search fields with the
                // same placeholder on one tab was the duplication
                // the owner flagged; the field is the best-placed
                // instance (always visible, zero navigation), so
                // it is the one that survives. `M3USearchView`
                // went with its only entry point.

                // Build 93 (E1, C5#5): Downloads + Notifications
                // one tap from the M3U top bar, like Home's —
                // Downloads asks the dashboard's ONE sheet host
                // through the environment; the bell hosts the
                // same notifications sheet Home hosts.
                Button {
                    openDownloadsSheet()
                } label: {
                    Image(systemName: "arrow.down.to.line")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("download.title"))

                Button {
                    showNotificationsSheet = true
                } label: {
                    Image(systemName: "bell.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("notifications.title"))

                // Build 93 (E1, C1#3): the sort menu — the four
                // shared LiveSortOption choices; the checkmark
                // marks the active one. Writing the preference
                // re-runs the filter pass (see the onChange).
                Menu {
                    ForEach(LiveSortOption.allCases) { option in
                        Button {
                            sortRaw = option.rawValue
                        } label: {
                            if option == currentSort {
                                Label(L(option.titleKey), systemImage: "checkmark")
                            } else {
                                Label(L(option.titleKey), systemImage: option.systemImage)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L("sort.title"))

                Button {
                    showingCategoryPicker = true
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .disabled(displayGroups.isEmpty)
                .accessibilityLabel(L("list.jump_to_category"))
            }
            .padding(.horizontal, 4)
            .background(Capsule().fill(AppTheme.elevated))
            .overlay(Capsule().stroke(AppTheme.cardBorderColor, lineWidth: 1))
            // Build 95 (beauty): the same single soft elevation
            // shadow as the Xtream header pill (once per screen,
            // never per-cell).
            .shadow(color: AppTheme.cardShadowColor, radius: 6, y: 2)
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .padding(.vertical, 8)
    }

    /// Pull-to-refresh: on a URL-based playlist, a full re-download + import (the same path as the refresh in Settings);
    /// on a local-file playlist, only a reload from the DB
    /// (the content cannot change without the file being re-selected).
    private func refreshCatalog() async {
        let url = playlist.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            await store.reloadIfActive(playlist: playlist)
            return
        }
        do {
            let content = try await M3UService().fetchRemote(urlString: url, playlist: playlist)
            let parsed = try await M3UParser.parseAsync(content)
            try await M3UImporter.replace(
                playlist: playlist,
                channels: parsed.channels,
                epgURL: parsed.epgURL
            )
            await store.reloadIfActive(playlist: playlist)
        } catch {
            // Write it to the store's error field; a failed refresh does not corrupt the existing content.
            store.loadError = error.localizedDescription
        }
    }

    // MARK: - Filter

    private func recomputeFilter() async {
        guard playlist.id == store.activePlaylistId else {
            displayGroups = []; displayChannelsByGroup = [:]; return
        }
        let groups = store.groupNames
        let rawByGroup = store.channelsByGroup
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        // Build 61 (B9, Q10): dead-channel set for the hide-dead
        // toggle (empty = filter off). M3U live identity uses the
        // same content-key triple as playback (type "live",
        // streamId = the channel's UUID string).
        let dead: Set<String> = ChannelHealthStore.hideDeadEnabled
            ? ChannelHealthStore.shared.deadKeys() : []
        let playlistId = playlist.id

        // Build 90: the pin/hide transform and the dead filter
        // now run in ONE detached pass for BOTH the full and the
        // searched paths. The searched path already detached its
        // filtering, but `processedByGroup`'s O(n) walk over the
        // whole catalog ran on the main actor on every store /
        // pin / hide change — on 100K+ channel catalogs that
        // hitched the tab on every toggle. Its inputs are
        // UserDefaults-backed nonisolated statics, safe off-main.
        // Same inputs, same outputs; only the publish lands on
        // the main actor. (applyFull keeps its synchronous
        // instant-restore contract and is unchanged.)
        let result = await Task.detached(priority: .userInitiated) { () -> ([String], [String: [DBM3UChannel]]) in
            // Build 61 (B8, C10/H2): per-channel hides drop out
            // and pins lead each group (O7) — same stores as the
            // card menus.
            let processed = Self.processedByGroup(rawByGroup, playlistId: playlistId)
            func alive(_ channels: [DBM3UChannel]) -> [DBM3UChannel] {
                guard !dead.isEmpty else { return channels }
                return channels.filter {
                    !dead.contains(ImportedSubtitleStore.contentKey(
                        playlistId: playlistId, type: "live", streamId: $0.id
                    ))
                }
            }

            if q.isEmpty {
                // Build 95 (W3): the browse pass — the
                // dead filter first (a dead primary must not
                // suppress its living backup), then the
                // backup-variant pass drops variants whose
                // primary survived into the same publish.
                // A group ANY of the passes emptied completely
                // leaves the shelf list (no empty headers);
                // the old dead-only pruning is subsumed by
                // this combined check.
                let aliveByGroup = processed.mapValues { alive($0) }
                let byGroup = Self.browseDisplayByGroup(aliveByGroup, playlistId: playlistId)
                let outGroups = groups.filter { group in
                    let finalEmpty = byGroup[group]?.isEmpty ?? true
                    let processedEmpty = processed[group]?.isEmpty ?? true
                    return !finalEmpty || processedEmpty
                }
                return (outGroups, byGroup)
            }

            var outGroups: [String] = []
            var outBy: [String: [DBM3UChannel]] = [:]
            for g in groups {
                let groupMatch = CatalogTextSearch.matches(search: q, text: g)
                // Build 95 (W3): search results are NOT
                // backup-filtered — searching is an explicit
                // lookup, and the variants stay findable (and
                // playable) by their full raw names here.
                let items = alive(processed[g] ?? [])
                // Build 61 (B8, C11/H5): name OR provider number.
                let filtered = groupMatch ? items : items.filter {
                    CatalogTextSearch.matches(search: q, text: $0.name)
                        || ($0.tvgChno.map { $0 == q } ?? false)
                }
                if groupMatch || !filtered.isEmpty {
                    outGroups.append(g)
                    outBy[g] = filtered
                }
            }
            return (outGroups, outBy)
        }.value

        guard !Task.isCancelled else { return }
        displayGroups = result.0
        displayChannelsByGroup = result.1
    }

    // MARK: - Playback

    private func present(_ channel: DBM3UChannel) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { showPlayFailure = true; return }
        let queue = queueForChannel(channel)
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue
            )
        }
    }

    /// For prev/next, use the channel list of the same group as the queue.
    /// The key must be the CANONICAL label the store grouped by — a label localized with L()
    /// does not match the store key and the queue falls to a single channel (prev/next dies).
    private func queueForChannel(_ channel: DBM3UChannel) -> [DBM3UChannel] {
        let key = channel.groupTitle?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? M3UContentStore.ungroupedLabel
        return displayChannelsByGroup[key] ?? [channel]
    }

    /// Plays the record coming from the Continue Watching row. If the channel has disappeared after a reimport, an alert.
    private func presentHistoryItem(_ item: DBWatchHistory) {
        guard let channel = store.channels.first(where: { $0.id == item.streamId }) else {
            // The channel may have been deleted (removed from the playlist). Swallow it silently, the Continue row
            // will be updated on the next refresh.
            return
        }
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { showPlayFailure = true; return }
        let queue = queueForChannel(channel)
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue,
                resumeTimeMs: item.type == "live" ? nil : item.lastTimeMs
            )
        }
    }
}

private extension String {
    var nonEmptyOrNil: String? { isEmpty ? nil : self }
}

// MARK: - Group shelf (horizontal preview)

private enum M3UShelf {
    /// Preparation for the visible window before the user scrolls, on first open.
    static let initialWarmup = 6
}

struct M3UGroupShelfRow: View, Equatable {
    let playlist: Playlist
    let group: String
    let items: [DBM3UChannel]
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil

    static func == (lhs: M3UGroupShelfRow, rhs: M3UGroupShelfRow) -> Bool {
        // Build 90: the cheap boundary signature, staged into
        // separate statements (the build-89 fix-round-1 lesson —
        // one chained expression in LiveStreamsView timed out
        // the type-checker). The full-array equality this
        // replaces walked EVERY channel of the row (all fields,
        // including URL strings) on every parent re-render —
        // the same heaviness class as Live TV's F8 fix. A
        // mid-list change with identical boundaries is invisible
        // until another input moves — the same accepted
        // trade-off as LiveCategoryShelfRow.==.
        let samePlaylist = lhs.playlist.id == rhs.playlist.id
        let sameGroup = lhs.group == rhs.group
        let sameCount = lhs.items.count == rhs.items.count
        let sameFirst = lhs.items.first?.id == rhs.items.first?.id
        let sameLast = lhs.items.last?.id == rhs.items.last?.id
        return samePlaylist && sameGroup && sameCount && sameFirst && sameLast
    }

    var body: some View {
        // Build 95 (beauty): spacing 10 → 12, matching the
        // Xtream shelves' header-to-tiles air.
        VStack(alignment: .leading, spacing: 12) {
            // Build 90: the ONE shelf-header style every Live
            // shelf uses (CinematicSectionHeader with the real
            // per-group count badge) — replaces the local
            // headline + chevron + caption-count arrangement.
            CinematicSectionHeader(
                title: M3UContentStore.displayName(forGroup: group),
                count: items.isEmpty ? nil : items.count
            ) {
                M3UGroupDetailView(playlist: playlist, group: group)
            }

            if items.isEmpty {
                Text(L("live.empty.no_channel_in_category"))
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, channel in
                            M3UChannelCard(
                                channel: channel,
                                imageLoadProfile: .shelf,
                                onChannelSelected: onChannelSelected
                            )
                            // Build 95 (FX-APP W4): the shelf
                            // cards gain the same one-shot
                            // entrance the M3U grid below and
                            // every Xtream shelf already have —
                            // this row was the one browse
                            // surface still hard-cutting its
                            // tiles in. Index-capped (≥ 12
                            // renders already-shown) by the
                            // shared modifier, so recycled
                            // cells never replay a wave while
                            // scrolling.
                            .shelfCardAppear(index: index)
                            .onAppear { prefetchWindow(from: index, channelId: channel.id) }
                            .onDisappear { ListImagePrefetch.stop(keyed: windowKey(channelId: channel.id)) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear {
                    // Only warm the initially visible window; the rest loads on scroll.
                    prefetchHead()
                }
                .onDisappear {
                    // Retract the head batch (the round-20
                    // contract): a shelf that scrolled off must
                    // not leave its queued prefetches behind.
                    stopHead()
                }
            }
        }
        // Build 95 (beauty): vertical padding 6 → 10, matching
        // the Xtream shelf rows' breathing room.
        .padding(.vertical, 10)
    }

    /// The keyed window batch for one visible card (build 90,
    /// the F5a pattern): started on the card's appear with the
    /// tile's REAL render size, retracted by key on disappear,
    /// so a fast fling cannot strand stale low-priority
    /// requests in the shared prefetcher.
    private func windowKey(channelId: String) -> String {
        "m3u-shelf-\(group)-\(channelId)"
    }

    private func prefetchWindow(from index: Int, channelId: String) {
        let start = index + 1
        let end = min(items.count, start + ListImagePrefetch.scrollWindow)
        guard start < end else { return }
        // Build 95 (IMG-logos): warm the RESOLVED logo URL the
        // card renders (iptv-org library match first), not the
        // raw tvg-logo — prefetch keys on the exact request, so
        // the panel URL never satisfied a library-logo render.
        let urls = items[start..<end]
            .compactMap { m3uLogoURL(for: $0) }
        guard !urls.isEmpty else { return }
        ListImagePrefetch.start(
            keyed: windowKey(channelId: channelId),
            urls: urls,
            width: M3UChannelTileMetrics.logoWidth,
            height: M3UChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    private func headURLs() -> [URL] {
        // Build 95 (IMG-logos): resolved library-first URLs, so
        // the head warm-up and its retraction (both use this one
        // list) match the cards' render requests exactly.
        items.prefix(M3UShelf.initialWarmup)
            .compactMap { m3uLogoURL(for: $0) }
    }

    private func prefetchHead() {
        let urls = headURLs()
        guard !urls.isEmpty else { return }
        ListImagePrefetch.start(
            urls: urls,
            width: M3UChannelTileMetrics.logoWidth,
            height: M3UChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    private func stopHead() {
        let urls = headURLs()
        guard !urls.isEmpty else { return }
        ListImagePrefetch.stop(
            urls: urls,
            width: M3UChannelTileMetrics.logoWidth,
            height: M3UChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }
}

// MARK: - Channel card

/// Build 90: the M3U tile metrics mirror `LiveChannelTileMetrics`
/// (the Xtream tile family) value for value, so both systems
/// render — and prefetch — the identical logo request and a
/// channel's logo is decoded once across surfaces.
enum M3UChannelTileMetrics {
    static let width: CGFloat = 192
    static let height: CGFloat = 108
    static let logoWidth: CGFloat = 168
    static let logoHeight: CGFloat = 92
}

/// Build 95 (speed): the ONE logo-URL resolution for an M3U
/// channel — the exact call the card renders with (build 94's
/// iptv-org matcher over the playlist's tvg-logo). Every
/// prefetch call site in this file resolves through here too:
/// the prefetcher warms Nuke requests keyed by URL + size, and
/// the pre-build-95 sites warmed the RAW tvg-logo, so whenever
/// the resolver matched a library logo the warmed request was
/// one the card never made — the prefetch was wasted work AND
/// the rendered logo still loaded cold. (The Xtream twin is
/// `liveLogoURL(for:)` in LiveStreamsView.)
private func m3uLogoURL(for channel: DBM3UChannel) -> URL? {
    ChannelLogoResolver.url(tvgId: channel.tvgId, name: channel.tvgName ?? channel.name, panelLogo: channel.tvgLogo)
}

/// Build 90: the M3U channel card joins the ONE wide-tile
/// system the Xtream surfaces unified on in build 89 — a 16:9
/// glass tile with a generous aspect-fit logo box, the full
/// channel name under it, and the provider number when the
/// playlist carries one. The old square icon box (112 pt shelf
/// / 180 pt grid, device-scaled) aspect-fit wide wordmark
/// logos into a thin strip in the middle of the square — the
/// tiny-inset defect the Xtream F3 fix removed on its side.
struct M3UChannelCard: View {
    let channel: DBM3UChannel
    /// Grid form: the tile fills its cell's width at the 16:9
    /// ratio instead of the fixed shelf size (LiveChannelTile's
    /// flexibleWidth pattern). The logo request size is the
    /// shared metrics size in both forms.
    var flexibleWidth: Bool = false
    /// Build 95 (IMG-logos): the default matches the Xtream twin
    /// (`LiveChannelTile` defaults to .shelf) — this card is a
    /// shelf/grid tile, not a header; both current call sites
    /// pass .shelf/.grid explicitly, so this only removes a
    /// silent header-semantics trap for any future caller.
    /// Decode size is the metrics size under every profile.
    var imageLoadProfile: ImageLoadProfile = .shelf
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil

    // Build 93 (E1, C1#4): the device-learned health store —
    // a channel marked DEAD (3+ consecutive playback failures)
    // gets the same subdued + "unavailable" treatment the
    // Xtream tile gained, instead of looking identical to a
    // healthy channel. M3U identity uses the same content-key
    // triple as M3U playback (type "live", streamId = the
    // channel's String id).
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    /// Build 93 (E1, C7#2): the quick-preview sheet state.
    @State private var showPreview = false

    private var isDead: Bool {
        channelHealth.isDead(ImportedSubtitleStore.contentKey(
            playlistId: channel.playlistId, type: "live", streamId: channel.id
        ))
    }

    /// The canonical group key the store grouped this channel
    /// under — the same key `queueForChannel` builds and the
    /// hidden-category store persists.
    private var groupKey: String {
        channel.groupTitle?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? M3UContentStore.ungroupedLabel
    }


    var body: some View {
        Button {
            onChannelSelected?(channel)
        } label: {
            VStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                        .fill(AppTheme.cardGradient)
                    RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                        .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                    // Build 95 (beauty): the logo stage — the SAME
                    // flat inset tint + hairline the Xtream tile
                    // carries, so a channel logo sits on one
                    // consistent, elegant surface on both Live
                    // surfaces. Flat shapes only, no blur/shadow.
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(AppTheme.overlayFill(0.04))
                        .padding(10)
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .strokeBorder(AppTheme.overlayFill(0.05), lineWidth: 1)
                        .padding(10)
                    CachedImage(
                        // Build 94 (B6): logo resolution routes
                        // through the iptv-org library matcher
                        // (tvg-id first, then normalized name);
                        // the playlist's tvg-logo is the fallback.
                        // Build 95: the call lives in
                        // `m3uLogoURL(for:)` so the prefetch sites
                        // resolve identically.
                        url: m3uLogoURL(for: channel),
                        width: M3UChannelTileMetrics.logoWidth,
                        height: M3UChannelTileMetrics.logoHeight,
                        cornerRadius: AppTheme.smallCornerRadius,
                        iconName: "tv",
                        loadProfile: imageLoadProfile,
                        // Build 95 (img integration): placeholder
                        // identity per the C9 call-site rule.
                        title: channel.name
                    )
                }
                .frame(width: flexibleWidth ? nil : M3UChannelTileMetrics.width,
                       height: flexibleWidth ? nil : M3UChannelTileMetrics.height)
                .frame(maxWidth: flexibleWidth ? .infinity : nil)
                .aspectRatio(flexibleWidth ? 16.0 / 9.0 : nil, contentMode: .fit)
                // Build 95 (beauty): the 1 pt top-light hairline,
                // identical to the Xtream tile — below the
                // dead-state opacity so it subdues with the card.
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [.clear, Color.white.opacity(0.16), .clear],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(height: 1)
                        .padding(.horizontal, 26)
                        .padding(.top, 1)
                }
                // Build 93 (E1, C1#4): dead channels render
                // subdued; the badge overlay below stays crisp.
                .opacity(isDead ? 0.45 : 1)
                .saturation(isDead ? 0.3 : 1)
                .overlay(alignment: .bottomLeading) {
                    if isDead {
                        Text(L("channels.unavailable"))
                            .font(AppTheme.fontBadge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AppTheme.statusError, in: Capsule())
                            .padding(8)
                            .accessibilityLabel(L("channels.unavailable"))
                    }
                }

                Text(channel.name)
                    .font(AppTheme.fontCardTitle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
                    .frame(width: flexibleWidth ? nil : M3UChannelTileMetrics.width)
                    .frame(maxWidth: flexibleWidth ? .infinity : nil)
                    .foregroundStyle(isDead ? .secondary : .primary)

                // Build 61 (B8, H5): provider channel number
                // (tvg-chno) — shown only when the playlist
                // carries one.
                if let number = channel.tvgChno, !number.isEmpty {
                    Text(L("channels.number_format", number))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

            }
        }
        .buttonStyle(PressScaleButtonStyle())
        .contextMenu {
            // Observing the store with @ObservedObject was re-rendering the THOUSANDS of cards the lazy
            // stack kept alive on a single favorite change. The favorite state is
            // only needed here; because the menu is rebuilt on every open, an instantaneous
            // okumak yeterli.
            // Build 93 (E1, C7#2): Preview — the card menu's
            // first item on the Xtream side, missing here. The
            // sheet plays through this card's own selection
            // closure, so it works on every surface the card
            // renders on.
            Button {
                showPreview = true
            } label: {
                Label(L("channels.preview.title"), systemImage: "eye")
            }
            let isFavorite = M3UFavoriteStore.shared.isFavorite(channelId: channel.id)
            Button {
                Haptics.success()
                Task { await M3UFavoriteStore.shared.toggle(channel: channel) }
            } label: {
                Label(isFavorite ? L("favorites.remove") : L("favorites.add"),
                      systemImage: isFavorite ? "star.slash" : "star")
            }
            // Build 61 (B8, C10/H2): pin + per-channel hide — the
            // same stores the Xtream surfaces use.
            let isPinned = PinnedChannelStore.shared.isPinnedM3U(playlistId: channel.playlistId, channelId: channel.id)
            Button {
                PinnedChannelStore.shared.toggleM3U(playlistId: channel.playlistId, channelId: channel.id)
            } label: {
                Label(isPinned ? L("channels.unpin") : L("channels.pin"),
                      systemImage: isPinned ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
                HiddenChannelStore.shared.setHiddenM3U(true, playlistId: channel.playlistId, channelId: channel.id)
            } label: {
                Label(L("channels.hide"), systemImage: "eye.slash")
            }
            // Build 93 (E1, C7#2): Hide GROUP — the Xtream card
            // menu's category-level hide, against the same
            // HiddenCategoryStore (type "m3u", canonical group
            // key) the shelf list's visibility filter reads.
            Button(role: .destructive) {
                HiddenCategoryStore.shared.setHidden(
                    true, playlistId: channel.playlistId,
                    type: M3UChannelsView.hiddenCategoryType, categoryId: groupKey
                )
            } label: {
                Label(L("live.card.hide_category", M3UContentStore.displayName(forGroup: groupKey)), systemImage: "eye.slash")
            }
            // Sadece VOD-tipi kanallar (mp4/mkv/... veya /vod/, /movie/ path'i) indirilebilir.
            // Live HLS/TS streams are not suitable for single-file download.
            if let url = M3UParser.sanitizedURL(from: channel.url) {
                let cls = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
                if !cls.isLive {
                    M3UDownloadMenuItems(
                        id: DownloadManager.idFor(m3uChannel: channel.playlistId, channelId: channel.id),
                        playlistId: channel.playlistId,
                        streamId: channel.id,
                        title: channel.name,
                        secondaryTitle: channel.groupTitle,
                        imageURL: channel.tvgLogo,
                        remoteURL: url,
                        containerExtension: cls.containerExtension
                    )
                }
            }
        }
        // Build 93 (E1, C7#2): the quick-preview sheet (see the
        // menu item above).
        .sheet(isPresented: $showPreview) {
            M3UChannelPreviewSheet(channel: channel) {
                onChannelSelected?(channel)
            }
        }
    }
}

/// Build 93 (E1, C7#2): the M3U quick preview — the Xtream
/// preview sheet's twin for bare-URL channels: logo, name,
/// group, provider number, the device-learned dead note, and
/// Play. Play routes through the owning card's selection
/// closure, so every surface (shelves, group grid, favorites,
/// search results) plays exactly as a card tap does. There is
/// no category/PIN layer in the M3U world to mirror — M3U
/// playlists carry no parental categories — so nothing is
/// gated here that the M3U tab itself doesn't gate.
private struct M3UChannelPreviewSheet: View {
    let channel: DBM3UChannel
    let onPlay: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var channelHealth = ChannelHealthStore.shared

    private var isDead: Bool {
        channelHealth.isDead(ImportedSubtitleStore.contentKey(
            playlistId: channel.playlistId, type: "live", streamId: channel.id
        ))
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    // Build 95 (beauty): the preview logo sits on
                    // the same card-gradient stage with hairline
                    // the tiles use, instead of floating bare in
                    // the sheet's header row.
                    ZStack {
                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                            .fill(AppTheme.cardGradient)
                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                            .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                        CachedImage(
                            // Build 94 (B6): same iptv-org logo
                            // routing as the M3U tile above.
                            url: ChannelLogoResolver.url(tvgId: channel.tvgId, name: channel.tvgName ?? channel.name, panelLogo: channel.tvgLogo),
                            width: 56, height: 56,
                            cornerRadius: AppTheme.smallCornerRadius,
                            iconName: "tv"
                        )
                    }
                    .frame(width: 76, height: 76)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(channel.name)
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        if let number = channel.tvgChno, !number.isEmpty {
                            Text(L("channels.number_format", number))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }

                Label {
                    Text("\(L("channels.preview.category")): \(M3UContentStore.displayName(forGroup: groupKey))")
                } icon: {
                    Image(systemName: "folder")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)

                if isDead {
                    Label(L("channels.unavailable"), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.statusError)
                }

                Button {
                    dismiss()
                    onPlay()
                } label: {
                    Label(L("channels.preview.play"), systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(BrandPrimaryButtonStyle())

                Spacer(minLength: 0)
            }
            .padding(AppTheme.spacingScreenMargin)
            .presentationDragIndicator(.visible)
            .navigationTitle(L("channels.preview.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.close")) { dismiss() }
                }
            }
        }
    }

    private var groupKey: String {
        channel.groupTitle?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? M3UContentStore.ungroupedLabel
    }
}

// MARK: - Group detail (grid)

struct M3UGroupDetailView: View {
    let playlist: Playlist
    let group: String

    @State private var searchText = ""
    /// Build 80 (item 13, F3): unsanitizable-URL tap alert.
    @State private var showPlayFailure = false
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [DBM3UChannel] = []

    @ObservedObject private var store = M3UContentStore.shared
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var hiddenChannelStore = HiddenChannelStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    var body: some View {
        M3UGroupGridContent(
            items: displayItems,
            onChannelSelected: { channel in
                present(channel)
            }
        )
        .navigationTitle(M3UContentStore.displayName(forGroup: group))
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .alert(L("playback.error.failed_to_start"), isPresented: $showPlayFailure) {
            Button(L("common.ok")) { showPlayFailure = false }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("live.search_placeholder"))
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .onDisappear { debounceTask?.cancel(); debounceTask = nil }
        .task(id: debouncedQuery) { await recomputeItems() }
        .onChange(of: store.channels) { _, _ in Task { await recomputeItems() } }
        // Build 90: pin/hide changes re-run the filter (same
        // triggers as the channels tab), so the grid's own card
        // menus take effect in place.
        .onChange(of: pinnedStore.version) { _, _ in Task { await recomputeItems() } }
        .onChange(of: hiddenChannelStore.version) { _, _ in Task { await recomputeItems() } }
    }

    private func recomputeItems() async {
        guard playlist.id == store.activePlaylistId else { displayItems = []; return }
        // Build 90: the SAME pin/hide transform the shelf list
        // publishes (processedByGroup). This grid used to read
        // the raw group, so channels hidden from a shelf card's
        // menu still appeared here (and stayed in the playback
        // queue, which is built from displayItems) and pinned
        // channels did not lead.
        // Build 95 (W3): NO backup-variant pass here, by
        // design — this See-All grid is where the variants the
        // shelves suppress stay reachable and playable.
        var base = M3UChannelsView.processedByGroup(
            [group: store.channelsByGroup[group] ?? []],
            playlistId: playlist.id
        )[group] ?? []
        // Build 61 (B9, Q10): hide dead channels when the toggle is on.
        if ChannelHealthStore.hideDeadEnabled {
            let dead = ChannelHealthStore.shared.deadKeys()
            if !dead.isEmpty {
                base = base.filter {
                    !dead.contains(ImportedSubtitleStore.contentKey(
                        playlistId: playlist.id, type: "live", streamId: $0.id
                    ))
                }
            }
        }
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { displayItems = base; return }
        let result = await Task.detached(priority: .userInitiated) {
            base.filter {
                CatalogTextSearch.matches(search: q, text: $0.name)
                    || ($0.tvgChno.map { $0 == q } ?? false)
            }
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }

    private func present(_ channel: DBM3UChannel) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { showPlayFailure = true; return }
        // In this detail screen, the queue = all channels of this group (filtered if there is a search).
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: displayItems
            )
        }
    }
}

struct M3UGroupGridContent: View {
    let items: [DBM3UChannel]
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil
    /// C1 (Round 15): when set (the Favorites grid sets it), each card
    /// gains a long-press "Remove from favorites" context menu entry.
    var onRemoveFavorite: ((DBM3UChannel) -> Void)? = nil

    @Environment(\.posterMetrics) private var posterMetrics

    /// Build 90: as grid cards appear, warm the next window
    /// ahead as a KEYED batch (the F5a pattern) at the tile's
    /// real render size, retracted by key when the card
    /// disappears. The unkeyed per-appear batches this replaces
    /// were never retracted, so a fast fling stranded stale
    /// requests in the shared prefetcher.
    private func prefetchWindow(from index: Int, channelId: String) {
        let start = index + 1
        let end = min(items.count, start + ListImagePrefetch.scrollWindow)
        guard start < end else { return }
        let urls = items[start..<end]
            .compactMap { m3uLogoURL(for: $0) }
        guard !urls.isEmpty else { return }
        ListImagePrefetch.start(
            keyed: "m3u-grid-\(channelId)",
            urls: urls,
            width: M3UChannelTileMetrics.logoWidth,
            height: M3UChannelTileMetrics.logoHeight,
            loadProfile: .grid
        )
    }

    var body: some View {
        Group {
            if items.isEmpty {
                // Build 90: the designed surface-card empty
                // state (the Favorites pattern).
                VStack(spacing: AppTheme.spacingCardGap) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 72, height: 72)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(L("list.no_channel"))
                        .font(AppTheme.fontCardTitle)
                }
                .padding(24)
                .background(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous).fill(AppTheme.surface))
                .overlay(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous).stroke(AppTheme.cardBorderColor, lineWidth: 1))
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Build 90: the wide-tile grid — the same
                // adaptive 168 pt minimum the Xtream flat grid
                // uses for its flexible tiles (the old grid
                // sized its columns from the square icon metric).
                let columns = [
                    GridItem(.adaptive(minimum: 168),
                             spacing: posterMetrics.gridSpacing)
                ]
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, channel in
                            M3UChannelCard(
                                channel: channel,
                                flexibleWidth: true,
                                imageLoadProfile: .grid,
                                onChannelSelected: onChannelSelected
                            )
                            // Round 12 (point 7): the same one-shot
                            // card entrance every other grid has
                            // (Xtream live/VOD/series grids all use
                            // it); one-shot + index-capped, so
                            // scrolling cost is unchanged.
                            .shelfCardAppear(index: index)
                            .contextMenu {
                                if let onRemoveFavorite {
                                    Button(role: .destructive) {
                                        onRemoveFavorite(channel)
                                    } label: {
                                        Label(L("favorites.remove"), systemImage: "star.slash")
                                    }
                                }
                            }
                            .onAppear { prefetchWindow(from: index, channelId: channel.id) }
                            .onDisappear { ListImagePrefetch.stop(keyed: "m3u-grid-\(channel.id)") }
                        }
                    }
                    .padding(AppTheme.spacingScreenMargin)
                }
                // Build 95 (FX-APP W4): an in-group search
                // swap crossfades quietly through the shared
                // contentIn token instead of hard-cutting —
                // keyed on the result set's cheap boundary
                // signature (count + first/last ids), so a
                // no-change republish never fades. Opacity
                // only; stilled by Motion.animate under
                // Reduce Motion / motion-off.
                .animation(Motion.animate(Motion.contentIn), value: items.count)
                .animation(Motion.animate(Motion.contentIn), value: items.first?.id)
                .animation(Motion.animate(Motion.contentIn), value: items.last?.id)
            }
        }
    }
}

// Build 95 (dedup): the build-93 `M3USearchView` search screen
// was removed with its header-pill entry — the tab's pinned
// in-view search field is the M3U world's ONE search surface
// (see the note in `m3uHeaderRow`).

// MARK: - Player shell

/// M3U playback — prev/next channel on a live channel, single playback on VOD (prev/next hidden).
/// The queue is usually the current group's channel list; if left empty, navigation is passive.
/// `resumeTimeMs` is only used when the first channel opens (for Continue Watching entries).
struct M3UPlayerShell: View {
    let playlist: Playlist
    let initialResumeMs: Int?
    private let initialChannel: DBM3UChannel
    private let initialQueue: [DBM3UChannel]
    /// `@State` because when switching to another category from the panel, the queue is regenerated.
    @State private var queue: [DBM3UChannel]
    /// The panel model derived from all live channels of the playlist (if the store is loaded) or from the queue (fallback).
    /// Calculated off-main and cached inside `.task(id:)` — it is not regenerated on every body render.
    @State private var livePanelSections: [ChannelPanelSection] = []
    @State private var currentIndex: Int
    @State private var resumeTimeMs: Int?
    @State private var showChannelSidePanel: Bool = false
    @Environment(\.playerOverlayPresentationID) private var overlayPresentationID
    @ObservedObject private var favorites = M3UFavoriteStore.shared
    @ObservedObject private var m3uStore = M3UContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared

    init(
        playlist: Playlist,
        channel: DBM3UChannel,
        queue: [DBM3UChannel] = [],
        resumeTimeMs: Int? = nil
    ) {
        self.playlist = playlist
        self.initialResumeMs = resumeTimeMs
        self.initialChannel = channel
        let resolvedQueue: [DBM3UChannel]
        let resolvedIndex: Int
        if let idx = queue.firstIndex(where: { $0.id == channel.id }) {
            resolvedQueue = queue
            resolvedIndex = idx
        } else {
            resolvedQueue = [channel]
            resolvedIndex = 0
        }
        self.initialQueue = resolvedQueue
        _queue = State(initialValue: resolvedQueue)
        _currentIndex = State(initialValue: resolvedIndex)
        _resumeTimeMs = State(initialValue: resumeTimeMs)
    }

    private var channel: DBM3UChannel { queue[currentIndex] }

    var body: some View {
        if let url = M3UParser.sanitizedURL(from: channel.url) {
            let classification = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
            let activeChannel = channel
            // If the queue has a single element, prev/next is meaningless; otherwise both callbacks are left open for live (showLiveChannelSkip) and
            // VOD (showVODQueueSkip). PlayerView
            // decides which UI to show from the `type` + `isLive` combination.
            let hasQueueNav = queue.count > 1
            let panelSections = classification.isLive ? livePanelSections : []
            ZStack(alignment: .bottom) {
                PlayerView(
                    url: url,
                    title: activeChannel.name,
                    subtitle: activeChannel.groupTitle,
                    // Build 95 (IMG-logos): library-first logo
                    // for the player's identity art.
                    artworkURL: ChannelLogoResolver.url(tvgId: activeChannel.tvgId, name: activeChannel.tvgName ?? activeChannel.name, panelLogo: activeChannel.tvgLogo),
                    isLiveStream: classification.isLive,
                    playlistId: playlist.id,
                    streamId: activeChannel.id,
                    type: classification.playbackType,
                    resumeTimeMs: resumeTimeMs,
                    containerExtension: classification.containerExtension,
                    // Build 61 (B10, G2): the playlist's own
                    // User-Agent wins over the per-channel one.
                    userAgent: playlist.playbackUserAgent(channelUserAgent: activeChannel.userAgent),
                    referrer: activeChannel.referrer,
                    // Build 61 (FA, F-2/G2): custom headers alongside the UA.
                    customHeaders: playlist.customHeaders,
                    canGoToPreviousChannel: hasQueueNav && currentIndex > 0,
                    canGoToNextChannel: hasQueueNav && currentIndex < queue.count - 1,
                    onPreviousChannel: hasQueueNav ? { jump(offset: -1) } : nil,
                    onNextChannel: hasQueueNav ? { jump(offset: 1) } : nil,
                    channelPanelSections: panelSections,
                    currentChannelPanelItemId: activeChannel.id,
                    onSelectChannelPanelItem: { id in selectPanelItem(id: id) },
                    isLiveChannelSidePanelVisible: showChannelSidePanel,
                    onToggleLiveChannelSidePanel: panelSections.isEmpty ? nil : {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showChannelSidePanel.toggle()
                        }
                    },
                    onVideoSurfaceTap: {
                        guard showChannelSidePanel else { return }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showChannelSidePanel = false
                        }
                    },
                    isFavorite: favorites.isFavorite(channelId: activeChannel.id),
                    onToggleFavorite: {
                        Task { await favorites.toggle(channel: activeChannel) }
                    }
                )

                if showChannelSidePanel, !panelSections.isEmpty {
                    LiveChannelSidePanel(
                        sections: panelSections,
                        currentItemId: activeChannel.id,
                        onSelectChannel: { id in selectPanelItem(id: id) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .task(id: panelSectionsCacheKey) { await recomputeLivePanelSections() }
            // Build 61 (B9, P1): warm the PREVIOUS + NEXT channel
            // connections on every zap (live queues only;
            // connection level only — see PlaybackPrewarmService).
            .task(id: channel.id) {
                if classification.isLive {
                    PlaybackPrewarmService.shared.updateNeighbors(
                        previous: currentIndex > 0 ? M3UParser.sanitizedURL(from: queue[currentIndex - 1].url) : nil,
                        next: currentIndex < queue.count - 1 ? M3UParser.sanitizedURL(from: queue[currentIndex + 1].url) : nil
                    )
                }
            }
            .onDisappear {
                PlaybackPrewarmService.shared.cancelNeighbors()
            }
            .onChange(of: overlayPresentationID) { _, _ in
                applyInitialSelectionIfNeeded()
            }
        }
    }

    private func applyInitialSelectionIfNeeded() {
        guard channel.id != initialChannel.id
                || queue.map(\.id) != initialQueue.map(\.id)
                || resumeTimeMs != initialResumeMs else { return }
        guard let targetIndex = initialQueue.firstIndex(where: { $0.id == initialChannel.id }) else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            showChannelSidePanel = false
            queue = initialQueue
            currentIndex = targetIndex
            resumeTimeMs = initialResumeMs
        }
    }

    /// When the playlist id, the group count and the hidden-category version in the store change, `.task(id:)`
    /// a combined key so it re-fires.
    private var panelSectionsCacheKey: String {
        "\(m3uStore.activePlaylistId?.uuidString ?? "none")-\(m3uStore.groupNames.count)-\(playlist.id.uuidString)-\(hiddenStore.version)"
    }

    private func recomputeLivePanelSections() async {
        let useStore = m3uStore.activePlaylistId == playlist.id && !m3uStore.groupNames.isEmpty
        let snapshotNames = useStore ? m3uStore.groupNames : []
        let snapshotByGroup = useStore ? m3uStore.channelsByGroup : [:]
        let snapshotQueue = useStore ? [] : queue
        // To stay consistent with the store keys and the hidden-category ids,
        // the canonical label; headings are localized with displayName at render time.
        let ungroupedLabel = M3UContentStore.ungroupedLabel
        let hiddenIds = hiddenStore.hiddenIds(playlistId: playlist.id, type: M3UChannelsView.hiddenCategoryType)
        let hiddenChannelIds = HiddenChannelStore.hiddenM3UIds(playlistId: playlist.id)

        let result = await Task.detached(priority: .userInitiated) { () -> [ChannelPanelSection] in
            let raw: [ChannelPanelSection]
            if !snapshotNames.isEmpty {
                raw = Self.buildLivePanelSectionsFromStore(names: snapshotNames, byGroup: snapshotByGroup)
            } else {
                raw = Self.buildLivePanelSections(queue: snapshotQueue, ungroupedLabel: ungroupedLabel)
            }
            // Build 96 (ERRORS-X, X-12 follow-through): the panel
            // list itself drops per-channel-hidden channels — the
            // same HiddenChannelStore verdict `processedByGroup`
            // applies to the queue — so every listed channel is
            // selectable. Before, a hidden channel stayed listed
            // here while the queue pipeline dropped it, and
            // tapping it no-opped in `selectPanelItem`.
            return raw.compactMap { section -> ChannelPanelSection? in
                guard !hiddenIds.contains(section.id) else { return nil }
                let items = section.items.filter { !hiddenChannelIds.contains($0.id) }
                guard !items.isEmpty else { return nil }
                return ChannelPanelSection(id: section.id, title: section.title, items: items)
            }
        }.value

        guard !Task.isCancelled else { return }
        livePanelSections = result
    }

    private func jump(offset: Int) {
        let target = currentIndex + offset
        guard target >= 0, target < queue.count else { return }
        currentIndex = target
        resumeTimeMs = nil
    }

    private func selectPanelItem(id: String) {
        if let idx = queue.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
            resumeTimeMs = nil
            return
        }
        // A selection was made from a different category — regenerate the queue from that category's channels.
        guard let section = livePanelSections.first(where: { section in
            section.items.contains(where: { $0.id == id })
        }) else { return }
        let channelsById = Dictionary(uniqueKeysWithValues: m3uStore.channels.map { ($0.id, $0) })
        let sectionChannels = section.items.compactMap { channelsById[$0.id] }
        // Build 96 (ERRORS-X, X-12): the cross-group queue goes
        // through the SAME `processedByGroup` pipeline the M3U
        // tab publishes — per-channel hides drop out and the
        // tab's sort + pinned-first order applies — instead of
        // the raw store order, which let hidden channels back
        // into prev/next and ignored the sorted/pinned order.
        // The pipeline runs over this section's own (live-only)
        // panel membership, keyed by the section's group id, so
        // the queue stays exactly the panel group the user picked.
        let newQueue = M3UChannelsView.processedByGroup(
            [section.id: sectionChannels], playlistId: playlist.id
        )[section.id] ?? []
        guard let newIdx = newQueue.firstIndex(where: { $0.id == id }) else { return }
        queue = newQueue
        currentIndex = newIdx
        resumeTimeMs = nil
    }

    nonisolated private static func buildLivePanelSections(queue: [DBM3UChannel], ungroupedLabel: String) -> [ChannelPanelSection] {
        var groupOrder: [String] = []
        var groups: [String: [DBM3UChannel]] = [:]
        for channel in queue {
            guard let url = M3UParser.sanitizedURL(from: channel.url) else { continue }
            let classification = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
            guard classification.isLive else { continue }
            let raw = channel.groupTitle?.trimmingCharacters(in: .whitespaces)
            let key = (raw?.isEmpty == false ? raw! : ungroupedLabel)
            if groups[key] == nil {
                groupOrder.append(key)
                groups[key] = []
            }
            groups[key]?.append(channel)
        }
        return groupOrder.map { key in
            ChannelPanelSection(
                id: key,
                title: M3UContentStore.displayName(forGroup: key),
                items: (groups[key] ?? []).map { ch in
                    ChannelPanelItem(
                        id: ch.id,
                        name: ch.name,
                        // Build 95 (IMG-logos): library-first
                        // logo for the in-player panel (56 pt).
                    iconURL: ChannelLogoResolver.url(tvgId: ch.tvgId, name: ch.tvgName ?? ch.name, panelLogo: ch.tvgLogo)
                    )
                }
            )
        }
    }

    /// The store has already grouped the playlist; for each category it is enough to filter only the live channels.
    nonisolated private static func buildLivePanelSectionsFromStore(
        names: [String],
        byGroup: [String: [DBM3UChannel]]
    ) -> [ChannelPanelSection] {
        var result: [ChannelPanelSection] = []
        result.reserveCapacity(names.count)
        for name in names {
            let groupChannels = byGroup[name] ?? []
            var items: [ChannelPanelItem] = []
            items.reserveCapacity(groupChannels.count)
            for ch in groupChannels {
                guard let url = M3UParser.sanitizedURL(from: ch.url) else { continue }
                let classification = M3UStreamClassifier.classify(url: url, groupTitle: ch.groupTitle)
                guard classification.isLive else { continue }
                items.append(
                    ChannelPanelItem(
                        id: ch.id,
                        name: ch.name,
                        iconURL: ChannelLogoResolver.url(tvgId: ch.tvgId, name: ch.tvgName ?? ch.name, panelLogo: ch.tvgLogo)
                    )
                )
            }
            if !items.isEmpty {
                result.append(ChannelPanelSection(id: name, title: M3UContentStore.displayName(forGroup: name), items: items))
            }
        }
        return result
    }
}

/// Detects whether M3U channels are live broadcasts or VOD (movie/series).
/// The seek bar, resume and control-center behaviors depend on this.
enum M3UStreamClassifier {
    struct Classification {
        /// Given to `PlayerView.isLiveStream` — if false, the seek bar appears and resume works.
        let isLive: Bool
        /// `PlayerView.type` — for watch history ("live" | "vod").
        let playbackType: String
        /// If the URL has an obvious file extension (mp4/mkv/...), it is passed to the player as info.
        let containerExtension: String?
    }

    /// VOD indicators: file extensions and Xtream-style paths.
    nonisolated private static let vodExtensions: Set<String> = ["mp4", "mkv", "avi", "mov", "webm", "flv", "m4v", "wmv", "3gp"]
    nonisolated private static let vodPathHints: [String] = ["/movie/", "/movies/", "/series/", "/vod/", "/films/", "/film/"]

    nonisolated static func classify(url: URL, groupTitle: String?) -> Classification {
        let path = url.path.lowercased()
        let ext = url.pathExtension.lowercased()

        if vodPathHints.contains(where: path.contains) {
            return Classification(isLive: false, playbackType: "vod", containerExtension: ext.isEmpty ? nil : ext)
        }
        if vodExtensions.contains(ext) {
            return Classification(isLive: false, playbackType: "vod", containerExtension: ext)
        }
        // Known live indicators or extensionless Xtream-style: assume live.
        return Classification(isLive: true, playbackType: "live", containerExtension: ext.isEmpty ? nil : ext)
    }
}
