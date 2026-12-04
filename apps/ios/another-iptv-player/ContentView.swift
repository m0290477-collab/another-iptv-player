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
                // Initial check in progress, show system background to prevent flicker
                Color(UIColor.systemBackground)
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
            NoirFlameMark(size: 44)
            HStack(spacing: 0) {
                Text("SUPER ")
                    .foregroundStyle(Noir.textPrimary)
                Text("X")
                    .foregroundStyle(Noir.accentGradient)
            }
            .font(.system(size: 54, weight: .black))
            .tracking(-1.5)
            Text(L("noir.login.tagline"))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Noir.microGray)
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

            // Glass sign-in sheet: pick a source, the matching form opens.
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 22) {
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
                Rectangle().fill(Noir.hairline).frame(height: 1)

                Text(L("playlists.empty.message"))
                    .font(.subheadline)
                    .foregroundStyle(Noir.microGray)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    showingAddXtreamPlaylist = true
                } label: {
                    Text(L("noir.sign_in"))
                        .font(.system(size: 16.5, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(Noir.accentGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Noir.accentEnd.opacity(0.4), radius: 14, y: 6)
                }
                .buttonStyle(.plain)

                NoirMicroLabel(text: L("noir.login.footer"))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            .padding(22)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .background(Color(noirHex: 0x101016, opacity: 0.55), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Noir.glassBorder, lineWidth: 1)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Noir.bg
                RadialGradient(
                    colors: [Noir.accentEnd.opacity(0.20), .clear],
                    center: .topTrailing, startRadius: 10, endRadius: 340
                )
                RadialGradient(
                    colors: [Color(noirHex: 0x3B2A6E, opacity: 0.25), .clear],
                    center: .leading, startRadius: 10, endRadius: 300
                )
            }
            .ignoresSafeArea()
        }
    }

    private func loginTab(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 14.5, weight: active ? .heavy : .semibold))
                    .foregroundStyle(active ? Noir.textPrimary : Noir.inactive)
                    .lineLimit(1)
                Rectangle()
                    .fill(active ? Noir.accentGradient : LinearGradient(colors: [.clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2.5)
                    .clipShape(Capsule())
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
                            .tint(.orange)
                        }
                    }
                    .onDelete(perform: deletePlaylists)
                }

                VStack(spacing: 16) {
                    Button {
                        showingTypePicker = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .heavy))
                            Text(L("noir.add_account"))
                                .font(.system(size: 15, weight: .heavy))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Noir.accentGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: Noir.accentEnd.opacity(0.35), radius: 12, y: 5)
                    }
                    .buttonStyle(.plain)

                    NoirMicroLabel(text: L("noir.login.footer"))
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
        .background {
            ZStack {
                Noir.bg
                RadialGradient(
                    colors: [Noir.accentEnd.opacity(0.16), .clear],
                    center: .topTrailing, startRadius: 10, endRadius: 320
                )
            }
            .ignoresSafeArea()
        }
    }

    private func accountCard(_ playlist: Playlist) -> some View {
        let isLastUsed = UserDefaults.standard.string(forKey: lastPlaylistKey) == playlist.id.uuidString
        return HStack(spacing: 13) {
            NoirGradientAvatar(name: playlist.name, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(1)
                Text(accountSubtitle(playlist, isLastUsed: isLastUsed))
                    .font(.system(size: 12))
                    .foregroundStyle(Noir.microGray)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if isLastUsed {
                Text(L("noir.switch"))
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(1.4)
                    .textCase(.uppercase)
                    .foregroundStyle(Noir.accentStart)
            } else {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Noir.microGray)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Noir.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Noir.hairline, lineWidth: 1)
        )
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
