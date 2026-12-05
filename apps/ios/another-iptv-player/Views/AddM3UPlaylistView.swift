import SwiftUI
import GRDB
import UniformTypeIdentifiers

private enum M3UFormField: Hashable {
    case name, url
}

/// A separate edit screen for an M3U/M3U8-type playlist. The Xtream flow is unaffected.
///
/// Round 8 (F-5): edit-only, like AddPlaylistView — creation lives on
/// the playlist gate (round 4), so the new-playlist branches here were
/// unreachable and are removed (`editingPlaylist` is non-optional now;
/// the Xtream auto-detection branch and its `addAsXtream` helper went
/// with them). Round 16 (F2): the save pipelines themselves are no
/// longer copies at all — the gate and both sheets run the one shared
/// PlaylistSaveService. The only call site is ContentView's gate
/// edit sheet.
struct AddM3UPlaylistView: View {
    @Environment(\.dismiss) private var dismiss

    let editingPlaylist: Playlist

    @FocusState private var focusedField: M3UFormField?

    @State private var name: String
    @State private var url: String

    // Build 61 (B10, K2/G2/Q18): connection-extras fields,
    // pre-filled from the SAME record being edited. Build 92
    // (B4): the custom EPG URL field is gone (nothing consumes
    // the stored override since build 80); the stored value is
    // carried over untouched by applyingExtras.
    @State private var backupURL: String
    @State private var userAgent: String
    @State private var headersText: String

    /// Has a local file been uploaded? (Mutually exclusive with URL mode.)
    @State private var localFileName: String? = nil
    @State private var localContent: String? = nil

    @State private var showFileImporter = false

    @State private var isLoading = false
    @State private var progressMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false

    init(editingPlaylist: Playlist) {
        self.editingPlaylist = editingPlaylist
        _name = State(initialValue: editingPlaylist.name)
        _url = State(initialValue: editingPlaylist.serverURL)
        _backupURL = State(initialValue: editingPlaylist.backupURL ?? "")
        _userAgent = State(initialValue: editingPlaylist.customUserAgent ?? "")
        _headersText = State(initialValue: editingPlaylist.customHeadersText)
    }

    /// Optional-field trim (nil when empty), as on the gate.
    private func optionalField(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Applies the connection-extras fields onto a playlist copy.
    /// (Build 92, B4: epgURLOverride is deliberately NOT written
    /// here — the copy keeps the record's stored value.)
    private func applyingExtras(to playlist: Playlist) -> Playlist {
        var copy = playlist
        copy.backupURL = optionalField(backupURL)
        copy.customUserAgent = optionalField(userAgent)
        copy.customHeadersJSON = Playlist.encodeCustomHeaders(Playlist.parseHeaderLines(headersText))
        copy.createdAt = editingPlaylist.createdAt
        return copy
    }

    private var hasLocalFile: Bool { localContent != nil }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, !isLoading else { return false }
        if hasLocalFile { return true }
        let trimmedURL = url.trimmingCharacters(in: .whitespaces)
        // In editing, if the source hasn't changed only the name is updated; on playlists added from a local file
        // serverURL is empty — an empty URL must not block the record.
        if trimmedURL == editingPlaylist.serverURL { return true }
        return !trimmedURL.isEmpty
    }

    var body: some View {
        NavigationStack {
            // Round 14 (B11): rebuilt on the ELITE SettingsComponents
            // / AppTheme system instead of the classic Form look.
            // Save/validation logic below is unchanged.
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsGroupHeader(title: L("add_playlist.section.info"))
                    SettingsFormCard {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel(title: L("gate.field.name"))
                            TextField(L("add_m3u.name_placeholder"), text: $name)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.words)
                                .focused($focusedField, equals: .name)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .url }
                                .settingsFieldChrome()
                        }
                    }

                    SettingsGroupHeader(title: L("add_m3u.section.source"))
                    SettingsFormCard {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel(title: L("gate.field.playlist_url"))
                            TextField(L("add_m3u.url_placeholder"), text: $url)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .focused($focusedField, equals: .url)
                                .submitLabel(.done)
                                .disabled(hasLocalFile)
                                .foregroundColor(hasLocalFile ? .secondary : .primary)
                                .settingsFieldChrome()
                        }

                        HStack {
                            // Build 95 (replace team, buttons): the
                            // bare default text button becomes the
                            // design-system secondary action (card
                            // gradient, hairline border, 44 pt hit).
                            // Same tap, same file importer.
                            Button {
                                focusedField = nil
                                showFileImporter = true
                            } label: {
                                Label(hasLocalFile ? L("add_m3u.pick_another_file") : L("add_m3u.pick_file"),
                                      systemImage: "doc.badge.plus")
                            }
                            .buttonStyle(GlassSecondaryButtonStyle())

                            Spacer()

                            if let local = localFileName {
                                Text(local)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        if hasLocalFile {
                            // Build 95: the destructive remove keeps
                            // its role and action; visually it gains
                            // a 44 pt hit area, a status-error tint
                            // wash and the shared press dim instead
                            // of the bare default text button.
                            Button(role: .destructive) {
                                localFileName = nil
                                localContent = nil
                            } label: {
                                Label(L("add_m3u.remove_file"), systemImage: "xmark.circle")
                                    .font(AppTheme.fontCardTitle)
                                    .foregroundStyle(AppTheme.statusError)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .frame(minHeight: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                                            .fill(AppTheme.statusError.opacity(0.10))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                                            .strokeBorder(AppTheme.statusError.opacity(0.25), lineWidth: 1)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                            }
                            .buttonStyle(PressOpacityButtonStyle())
                        }

                        Text(L("add_m3u.section.source_footer"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // Build 61 (B10, K2): connection extras —
                    // Q18 backup URL, G2 User-Agent + custom
                    // headers.
                    SettingsGroupHeader(title: L("addplaylist.section.connection"))
                    SettingsFormCard {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel(title: L("addplaylist.field.backup_url"))
                            TextField(L("addplaylist.field.backup_url.placeholder"), text: $backupURL)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .settingsFieldChrome()
                            Text(L("headers.backup.note"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel(title: L("headers.user_agent"))
                            TextField(L("headers.user_agent.placeholder"), text: $userAgent)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .settingsFieldChrome()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel(title: L("headers.custom"))
                            TextField(L("headers.custom.placeholder"), text: $headersText, axis: .vertical)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .lineLimit(2...4)
                                .settingsFieldChrome()
                        }
                    }
                }
                .padding(16)
            }
            .cinematicBackground()
            .navigationTitle(L("add_m3u.title_edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Build 95 (replace team, buttons): same toolbar
                    // polish as AddPlaylistView — shared press dim,
                    // semibold Save, system placement/tint unchanged.
                    Button(L("common.cancel")) { dismiss() }
                        .buttonStyle(PressOpacityButtonStyle())
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        Task { await savePlaylist() }
                    }
                    .font(.body.weight(.semibold))
                    .buttonStyle(PressOpacityButtonStyle())
                    .disabled(!canSave)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.allowedFileTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .overlay {
                if isLoading {
                    // Build 95 (replace team, buttons): same
                    // branded-loader + token panel replacement as
                    // AddPlaylistView (was the stock scaled spinner
                    // on an ad-hoc elevated panel).
                    VStack(spacing: 16) {
                        BrandedLoader(size: 48)
                        Text(progressMessage ?? L("common.loading"))
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                            .fill(AppTheme.surface.opacity(0.97))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                    )
                    .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, y: AppTheme.cardShadowY)
                }
            }
            .alert(L("common.error"), isPresented: $showError, actions: {
                Button(L("common.ok"), role: .cancel) { }
            }, message: {
                Text(errorMessage ?? L("common.unknown_error"))
            })
        }
        // During a long import, accidentally scrolling down closed the sheet and left the Task
        // running invisibly in the background.
        .interactiveDismissDisabled(isLoading)
    }

    // MARK: - File Picker

    private static var allowedFileTypes: [UTType] {
        var types: [UTType] = [.plainText, .data]
        if let m3u = UTType(filenameExtension: "m3u") { types.insert(m3u, at: 0) }
        if let m3u8 = UTType(filenameExtension: "m3u8") { types.insert(m3u8, at: 0) }
        return types
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            errorMessage = displayError(for: err)
            showError = true
        case .success(let urls):
            guard let url = urls.first else { return }
            isLoading = true
            progressMessage = L("common.loading")
            Task {
                do {
                    let content = try await M3UService().readLocalAsync(url: url)
                    localContent = content
                    localFileName = url.lastPathComponent
                } catch {
                    errorMessage = displayError(for: error)
                    showError = true
                }
                isLoading = false
                progressMessage = nil
            }
        }
    }

    // MARK: - Save


    /// Build 96 (cross-cutting F3): map a thrown error to the
    /// localized taxonomy instead of surfacing the raw OS error
    /// text (device-locale wording) in the alert — the gate's
    /// `explainedError` pattern, extended with the validation
    /// taxonomy. The raw description goes to the log only.
    private func displayError(for error: Error) -> String {
        Log.error("AddM3UPlaylistView", "raw error: \(error.localizedDescription)")
        if let failure = error as? PlaylistValidationService.ValidationFailure {
            return failure.errorDescription ?? L("common.unknown_error")
        }
        if let xtreamError = error as? XtreamError {
            switch xtreamError {
            case .unauthenticated: return L("gate.error.auth")
            case .networkError: return L("gate.error.network")
            case .serverError, .decodingError: return L("gate.error.server")
            case .invalidURL: return L("gate.validation.invalid_url")
            }
        }
        if error is URLError { return L("gate.error.network") }
        return L("gate.error.generic")
    }

    private func savePlaylist() async {
        isLoading = true
        errorMessage = nil
        progressMessage = L("add_m3u.preparing")

        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        // Source unchanged while editing (no new file picked, URL untouched — including
        // the always-empty URL of local-file playlists): only update the name. Without
        // this, local-file playlists could never be renamed at all, and URL playlists
        // re-downloaded the entire list just to change the name.
        if !hasLocalFile, trimmedURL == editingPlaylist.serverURL {
            var updated = applyingExtras(to: editingPlaylist)
            updated.name = trimmedName
            // Build 66 (W2, item 6): the legacy password column is
            // written empty (an M3U password is empty by definition;
            // the Keychain mirror below stays the working store).
            updated.password = ""
            do {
                try await AppDatabase.shared.write { db in
                    try updated.save(db)
                }
                // N1 (B13): keep the keychain restore mirror in
                // step on this direct save path too.
                CredentialStore.mirror(updated)
                await MainActor.run {
                    self.isLoading = false
                    self.progressMessage = nil
                    self.dismiss()
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = displayError(for: error)
                    self.showError = true
                    self.isLoading = false
                    self.progressMessage = nil
                }
            }
            return
        }

        // Round 8 (F-5): the Xtream auto-detection branch that used to
        // sit here ran only for NEW playlists (`editingPlaylist == nil`)
        // — unreachable since the gate took over creation, and removed.
        // Editing an M3U playlist never converts it (that would orphan
        // its favorites and watch history); a changed source simply
        // re-imports under the same playlist id below.
        let basePlaylist = Playlist(
            id: editingPlaylist.id,
            name: trimmedName,
            serverURL: hasLocalFile ? "" : trimmedURL,
            username: "",
            password: "",
            filterAdultContent: editingPlaylist.filterAdultContent,
            type: .m3u,
            m3uEpgURL: nil
        )
        let newPlaylist = applyingExtras(to: basePlaylist)

        do {
            // Build 61 (B10, Q17+K2): probe (fetch + parse) BEFORE
            // saving — distinct plain failures, and on failure the
            // OLD record stays untouched. The import writes
            // exactly what the probe parsed, under the SAME id.
            let probed = try await PlaylistValidationService.probeM3U(
                playlist: newPlaylist,
                localContent: localContent
            )
            progressMessage = L("add_m3u.saving_db")
            try await M3UImporter.replace(
                playlist: newPlaylist,
                channels: probed.parsed.channels,
                epgURL: probed.parsed.epgURL,
                clearServerURL: hasLocalFile
            )

            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.dismiss()
            }
        } catch let failure as PlaylistValidationService.ValidationFailure {
            await MainActor.run {
                self.errorMessage = failure.errorDescription
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
            }
        } catch {
            await MainActor.run {
                self.errorMessage = displayError(for: error)
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
            }
        }
    }
}
