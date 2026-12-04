import SwiftUI
import GRDBQuery
import GRDB

struct ContentView: View {
    @Query<PlaylistRequest> private var playlists: [Playlist]?
    
    init() {
        _playlists = Query(PlaylistRequest(), in: \.appDatabase)
    }
    @State private var showingTypePicker = false
    @State private var showingAddXtreamPlaylist = false
    @State private var showingAddM3UPlaylist = false
    @State private var playlistToEdit: Playlist?
    @State private var offsetsToDelete: IndexSet?
    @State private var showingDeleteAlert = false
    @State private var selectedPlaylist: Playlist?
    @State private var hasAttemptedAutoLoad = false
    @State private var showStorageWarning = false
    @Environment(\.appDatabase) private var appDatabase

    private let lastPlaylistKey = "lastPlaylistId"

    var body: some View {
        storageAwareBody
            .preferredColorScheme(.dark)
            .onAppear {
                if AppDatabase.isEphemeral || AppDatabase.didResetCorruptStore {
                    showStorageWarning = true
                }
            }
            .alert(
                AppDatabase.isEphemeral ? L("db.error.ephemeral_title") : L("db.error.reset_title"),
                isPresented: $showStorageWarning
            ) {
                Button(L("common.ok"), role: .cancel) {}
            } message: {
                Text(AppDatabase.isEphemeral ? L("db.error.ephemeral_message") : L("db.error.reset_message"))
            }
    }

    private var storageAwareBody: some View {
        ZStack {
            if let playlist = selectedPlaylist {
                Group {
                    if playlist.kind == .m3u {
                        M3UDashboardView(playlist: playlist) {
                            UserDefaults.standard.removeObject(forKey: lastPlaylistKey)
                            withAnimation(.easeInOut(duration: 0.3)) {
                                selectedPlaylist = nil
                            }
                            // Seçiciye dönünce dev katalog kopyalarını bırak.
                            M3UContentStore.shared.unload()
                            EPGStore.shared.setActivePlaylist(nil)
                        }
                    } else {
                        DashboardView(playlist: playlist) {
                            UserDefaults.standard.removeObject(forKey: lastPlaylistKey)
                            withAnimation(.easeInOut(duration: 0.3)) {
                                selectedPlaylist = nil
                            }
                            PlaylistContentStore.shared.unload()
                            EPGStore.shared.setActivePlaylist(nil)
                        }
                    }
                }
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing),
                    removal: .move(edge: .trailing)
                ))
                .onAppear {
                    // Bir playlist dashboard'una ulaşmak = başarılı oturum.
                    RatingManager.shared.registerSuccessfulSession()
                    Task {
                        // Kullanıcıyı karşılama anında bölmemek için kısa gecikme.
                        try? await Task.sleep(for: .seconds(8))
                        RatingManager.shared.requestReviewIfAppropriate()
                    }
                }
            } else if let playlists = playlists {
                NavigationStack {
                    Group {
                        if playlists.isEmpty {
                            emptyState
                        } else {
                            playlistList
                        }
                    }
                    .toolbar(.hidden, for: .navigationBar)
                    .sheet(isPresented: $showingTypePicker) {
                        PlaylistTypeSelectionView(
                            onSelectXtream: { showingAddXtreamPlaylist = true },
                            onSelectM3U: { showingAddM3UPlaylist = true }
                        )
                    }
                    .sheet(isPresented: $showingAddXtreamPlaylist) {
                        AddPlaylistView()
                    }
                    .sheet(isPresented: $showingAddM3UPlaylist) {
                        AddM3UPlaylistView()
                    }
                    .sheet(item: $playlistToEdit) { playlist in
                        if playlist.kind == .m3u {
                            AddM3UPlaylistView(editingPlaylist: playlist)
                        } else {
                            AddPlaylistView(editingPlaylist: playlist)
                        }
                    }
                    .alert(L("playlists.delete.title"), isPresented: $showingDeleteAlert) {
                        Button(L("common.delete"), role: .destructive) {
                            if let offsets = offsetsToDelete {
                                performDelete(offsets: offsets)
                            }
                        }
                        Button(L("common.cancel"), role: .cancel) {
                            offsetsToDelete = nil
                        }
                    } message: {
                        Text(L("playlists.delete.message"))
                    }
                }
                .transition(.asymmetric(
                    insertion: .opacity,
                    removal: .opacity
                ))
            } else {
                // Initial check in progress, show the black page background to prevent flicker
                Ondo.bg
                    .ignoresSafeArea()
            }
        }
        .onAppear {
            if let playlists = playlists {
                attemptAutoLoad(playlists)
            }
        }
        .onChange(of: playlists) { _, newList in
            if let newList = newList {
                attemptAutoLoad(newList)
            }
        }
    }
    
    private func attemptAutoLoad(_ list: [Playlist]) {
        guard !hasAttemptedAutoLoad else { return }
        
        // If the query has returned (even if empty), we finalize the check
        hasAttemptedAutoLoad = true
        
        if let lastIdString = UserDefaults.standard.string(forKey: lastPlaylistKey),
           let lastId = UUID(uuidString: lastIdString),
           let playlist = list.first(where: { $0.id == lastId }) {
            selectedPlaylist = playlist
        }
    }
    
    private func selectPlaylist(_ playlist: Playlist) {
        withAnimation(.easeInOut(duration: 0.3)) {
            selectedPlaylist = playlist
            UserDefaults.standard.set(playlist.id.uuidString, forKey: lastPlaylistKey)
        }
    }
    
    private var loginHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            OndoWordmark(fontSize: 30)
            Text(L("noir.login.tagline"))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Ondo.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            loginHeader
                .padding(.horizontal, 26)
                .padding(.top, 34)
            Spacer(minLength: 28)

            // Ondo sign-in card: pick a source, the matching form opens.
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 9) {
                    loginTab(title: L("playlist_type.xtream.title"), active: true) {
                        showingAddXtreamPlaylist = true
                    }
                    loginTab(title: L("playlist_type.m3u.title"), active: false) {
                        showingAddM3UPlaylist = true
                    }
                    loginTab(title: L("playlists.local_file"), active: false) {
                        showingAddM3UPlaylist = true
                    }
                }

                Text(L("playlists.empty.message"))
                    .font(.subheadline)
                    .foregroundStyle(Ondo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                OndoPlayButton(title: L("noir.sign_in"), icon: "arrow.right") {
                    showingAddXtreamPlaylist = true
                }

                Text(L("noir.login.footer"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Ondo.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            .padding(22)
            .background(Ondo.surface, in: RoundedRectangle(cornerRadius: Ondo.heroRadius, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ondoBackground()
    }

    private func loginTab(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(active ? Color.black : Ondo.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background {
                    if active {
                        Capsule().fill(Ondo.accentGradient)
                    } else {
                        Capsule().fill(Ondo.surfaceRaised)
                    }
                }
        }
        .buttonStyle(.plain)
    }
    

    
    private var playlistList: some View {
        VStack(spacing: 0) {
            loginHeader
                .padding(.horizontal, 26)
                .padding(.top, 30)
                .padding(.bottom, 6)

            List {
                if let playlists = playlists {
                    ForEach(playlists) { playlist in
                        Button {
                            selectPlaylist(playlist)
                        } label: {
                            accountCard(playlist)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                        .swipeActions(edge: .leading) {
                            Button {
                                playlistToEdit = playlist
                            } label: {
                                Label(L("common.edit"), systemImage: "pencil")
                            }
                            .tint(Ondo.accentEnd)
                        }
                    }
                    .onDelete(perform: deletePlaylists)
                }

                VStack(spacing: 16) {
                    OndoPlayButton(title: L("noir.add_account"), icon: "plus") {
                        showingTypePicker = true
                    }

                    Text(L("noir.login.footer"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Ondo.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 14)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .ondoBackground()
    }

    private func accountCard(_ playlist: Playlist) -> some View {
        let isLastUsed = UserDefaults.standard.string(forKey: lastPlaylistKey) == playlist.id.uuidString
        return HStack(spacing: 13) {
            OndoAvatar(name: playlist.name, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Ondo.textPrimary)
                    .lineLimit(1)
                Text(accountSubtitle(playlist, isLastUsed: isLastUsed))
                    .font(.system(size: 12))
                    .foregroundStyle(Ondo.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isLastUsed {
                Text(L("noir.switch"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Ondo.accentStart)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Ondo.textSecondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Ondo.surface, in: RoundedRectangle(cornerRadius: Ondo.cardRadius, style: .continuous))
        .contentShape(Rectangle())
    }

    private func accountSubtitle(_ playlist: Playlist, isLastUsed: Bool) -> String {
        let kind = playlist.kind == .m3u ? "M3U" : "Xtream"
        let source = playlist.serverURL.isEmpty ? L("playlists.local_file") : (URL(string: playlist.serverURL)?.host ?? playlist.serverURL)
        if isLastUsed {
            return "\(L("noir.last_used")) · \(kind) · \(source)"
        }
        return "\(kind) · \(source)"
    }
    
    private func deletePlaylists(offsets: IndexSet) {
        offsetsToDelete = offsets
        showingDeleteAlert = true
    }
    
    private func performDelete(offsets: IndexSet) {
        Task {
            do {
                guard let playlists = playlists else { return }
                let idsToDelete = offsets.map { playlists[$0].id }
                _ = try await appDatabase.write { db in
                    try Playlist.deleteAll(db, ids: idsToDelete)
                }
                for id in idsToDelete {
                    HiddenCategoryStore.shared.removeAll(playlistId: id)
                    DownloadManager.shared.cleanupPlaylist(playlistId: id)
                    ImportedSubtitleStore.removeAll(playlistId: id)
                }
            } catch {
                print("Failed to delete playlist: \(error)")
            }
            offsetsToDelete = nil
        }
    }
}

#Preview {
    ContentView()
        .environment(\.appDatabase, .empty())
}
