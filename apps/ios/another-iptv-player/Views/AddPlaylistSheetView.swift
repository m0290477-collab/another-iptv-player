import SwiftUI
import UniformTypeIdentifiers
import GRDB

// MARK: - Add Playlist sheet (round 10)
//
// Creation form for Settings ▸ My Playlists: a segmented Xtream /
// M3U toggle over the two creation flows, with "Add & Activate" as
// the commit action — on success the caller activates the new
// playlist immediately (a second or third account, added without
// leaving the dashboard).
//
// The save pipelines are the gate's own (round 4): Xtream runs
// `XtreamAPIClient.verify()` + `XtreamImporter.syncAndSave`; M3U
// runs the `XtreamLinkDetector` auto-detection, then
// `M3UService` / `M3UParser` / `M3UImporter.replace`. Only the form
// orchestration is mirrored (the same relationship the gate has to
// the standalone Add screens); no parallel networking path exists.
// The name field is OPTIONAL here (the owner's spec): left blank it
// falls back to the server's host, or the picked file's name — a
// value derived from the user's own input, never invented.
struct AddPlaylistSheetView: View {
    let onCreated: (Playlist) -> Void

    @Environment(\.dismiss) private var dismiss

    private enum FormKind: Hashable {
        case xtream, m3u
    }

    @State private var formKind: FormKind = .xtream

    // Xtream form state.
    @State private var xtreamName = ""
    @State private var xtreamURL = "http://"
    @State private var xtreamUsername = ""
    @State private var xtreamPassword = ""
    @State private var showPassword = false
    @State private var filterAdultContent = false

    // M3U form state.
    @State private var m3uName = ""
    @State private var m3uURL = ""
    @State private var localFileName: String? = nil
    @State private var localContent: String? = nil
    @State private var showFileImporter = false

    // Build 61 (B10): connection-extras field state (Q18/G2)
    // for both forms + the L1 staged checklist state. Build 92
    // (B4): the custom EPG URL field is gone, as on the gate —
    // nothing has consumed the stored override since build 80.
    @State private var xtreamBackupURL = ""
    @State private var xtreamUserAgent = ""
    @State private var xtreamHeadersText = ""
    @State private var m3uBackupURL = ""
    @State private var m3uUserAgent = ""
    @State private var m3uHeadersText = ""
    @State private var addStages: [PlaylistValidationService.Stage: PlaylistValidationService.StageState] = [:]

    /// The running save, so the L1 checklist's Cancel really
    /// cancels it (the service checks cancellation between
    /// stages; the fetches cancel with the task).
    @State private var saveTask: Task<Void, Never>?

    // Shared save state.
    @State private var isLoading = false
    @State private var progressMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false
    /// G5 (B13): the offline alert for the network save paths.
    @State private var showOfflineAlert = false

    private var hasLocalFile: Bool { localContent != nil }

    @Namespace private var typeSwitchNamespace

    private var shahidTypeSwitch: some View {
        HStack(spacing: 0) {
            typeSegment(.xtream, title: L("playlist_type.xtream.title"))
            typeSegment(.m3u, title: L("playlist_type.m3u.title"))
        }
        .padding(3)
        .background(Capsule().fill(AppTheme.elevated))
        .overlay(Capsule().strokeBorder(AppTheme.cardBorderColor, lineWidth: 1))
        .animation(Motion.animate(Motion.shahidSpring), value: formKind)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("playlist_type.section"))
    }

    private func typeSegment(_ kind: FormKind, title: String) -> some View {
        let selected = formKind == kind
        return Button {
            Haptics.selection()
            formKind = kind
        } label: {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundColor(selected ? AppTheme.onAccent : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background {
                    if selected {
                        Capsule()
                            .fill(AppTheme.brandGradient)
                            .matchedGeometryEffect(id: "sheetTypePill", in: typeSwitchNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    var body: some View {
        NavigationStack {
            // Round 14 (B11): rebuilt on the ELITE SettingsComponents
            // / AppTheme system instead of the classic Form look.
            // Save/validation logic below is unchanged.
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // shahid-style: the Xtream / M3U switch is the
                    // green-pill segmented control (same `formKind`
                    // binding the system Picker drove).
                    shahidTypeSwitch

                    if formKind == .xtream {
                        xtreamSections
                    } else {
                        m3uSections
                    }

                    // shahid-style: the green Connect button — the
                    // SAME save action and enablement as the
                    // toolbar's "Add & Activate".
                    Button {
                        saveTask = Task { await save() }
                    } label: {
                        Text(L("playlists.add_and_activate"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(BrandPrimaryButtonStyle())
                    .disabled(!canSave || isLoading)
                    .padding(.top, 4)
                }
                .padding(AppTheme.spacingScreenMargin)
            }
            .cinematicBackground()
            .navigationTitle(L("playlists.empty.add_button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("playlists.add_and_activate")) {
                        saveTask = Task { await save() }
                    }
                    .disabled(!canSave)
                }
            }
            .overlay {
                if isLoading {
                    if !addStages.isEmpty {
                        // Build 61 (B10, L1): staged checklist.
                        AddPlaylistProgressView(
                            stages: addStages,
                            playlistName: formKind == .xtream ? xtreamName : m3uName
                        ) {
                            saveTask?.cancel()
                            saveTask = nil
                            isLoading = false
                            progressMessage = nil
                            addStages = [:]
                        }
                        .padding(.horizontal, 24)
                    } else {
                        VStack(spacing: 16) {
                            // Build 95 (W5, cross-note from the
                            // loading worker): the branded loader
                            // replaces the bare stock spinner — the
                            // staged checklist above is unchanged.
                            BrandedLoader()
                            Text(progressMessage ?? L("common.loading"))
                                .font(.headline)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                        .background(
                            AppTheme.elevated.opacity(0.95),
                            in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        )
                        .shadow(
                            color: AppTheme.cardShadowColor,
                            radius: AppTheme.cardShadowRadius,
                            y: AppTheme.cardShadowY
                        )
                    }
                }
            }
            .alert(L("common.error"), isPresented: $showError, actions: {
                Button(L("common.ok"), role: .cancel) { }
            }, message: {
                Text(errorMessage ?? L("common.unknown_error"))
            })
            .alert(L("offline.title"), isPresented: $showOfflineAlert) {
                Button(L("common.try_again")) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        Task { await save() }
                    }
                }
                Button(L("common.cancel"), role: .cancel) { }
            } message: {
                Text(L("offline.message"))
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.allowedFileTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
        }
        .interactiveDismissDisabled(isLoading)
        // Build 95 (W5): the shared design-sheet presentation —
        // a full-height form detent with the drag handle shown,
        // matching the app's other sheets.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // Build 90: a sheet is a NEW presentation hierarchy —
        // the hub root's one GlowingToggleStyle application does
        // not cross into it, so this form's Filter Adult switch
        // rendered the STOCK iOS switch. Same one application,
        // here at the sheet's own root.
        .toggleStyle(GlowingToggleStyle())
    }

    // MARK: - Form sections

    private var xtreamSections: some View {
        Group {
            SettingsGroupHeader(title: L("add_playlist.section.info"))
            SettingsFormCard {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("gate.field.name"))
                    TextField(L("playlists.name_optional"), text: $xtreamName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.words)
                        .settingsFieldChrome()
                }

                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("add_playlist.server_url"))
                    TextField(L("add_playlist.server_url"), text: $xtreamURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .settingsFieldChrome()
                }
            }

            SettingsGroupHeader(title: L("add_playlist.section.credentials"))
            SettingsFormCard {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("add_playlist.username"))
                    TextField(L("add_playlist.username"), text: $xtreamUsername)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .settingsFieldChrome()
                }

                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("add_playlist.password"))
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField(L("add_playlist.password"), text: $xtreamPassword)
                            } else {
                                SecureField(L("add_playlist.password"), text: $xtreamPassword)
                            }
                        }
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("gate.toggle_password_visibility"))
                    }
                    .settingsFieldChrome()
                }
            }

            SettingsGroupHeader(title: L("add_playlist.section.content_settings"))
            SettingsFormCard {
                Toggle(isOn: $filterAdultContent) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("add_playlist.filter_adult"))
                        Text(L("add_playlist.filter_adult.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            connectionSections(backup: $xtreamBackupURL, userAgent: $xtreamUserAgent, headers: $xtreamHeadersText)
        }
        // Build 61 (B10, K1): in-form paste parsing.
        .onChange(of: xtreamURL) { _, newValue in applyReadyLink(newValue) }
        .onChange(of: xtreamUsername) { _, newValue in applyReadyLink(newValue) }
        .onChange(of: xtreamPassword) { _, newValue in applyReadyLink(newValue) }
    }

    private var m3uSections: some View {
        Group {
            SettingsGroupHeader(title: L("add_playlist.section.info"))
            SettingsFormCard {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("gate.field.name"))
                    TextField(L("playlists.name_optional"), text: $m3uName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.words)
                        .settingsFieldChrome()
                }
            }

            SettingsGroupHeader(title: L("add_m3u.section.source"))
            SettingsFormCard {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("gate.field.playlist_url"))
                    TextField(L("add_m3u.url_placeholder"), text: $m3uURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(hasLocalFile)
                        .foregroundColor(hasLocalFile ? .secondary : .primary)
                        .settingsFieldChrome()
                }

                HStack {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label(hasLocalFile ? L("add_m3u.pick_another_file") : L("add_m3u.pick_file"),
                              systemImage: "doc.badge.plus")
                    }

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
                    Button(role: .destructive) {
                        localFileName = nil
                        localContent = nil
                    } label: {
                        Label(L("add_m3u.remove_file"), systemImage: "xmark.circle")
                    }
                }

                Text(L("add_m3u.section.source_footer"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            connectionSections(backup: $m3uBackupURL, userAgent: $m3uUserAgent, headers: $m3uHeadersText)
        }
        .onChange(of: m3uURL) { _, newValue in applyReadyLink(newValue) }
    }

    // MARK: - Build 61 (B10): helpers

    private func optionalField(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// K1: pasting a full Xtream ready link into any field fills
    /// Server / Username / Password; failed parse = untouched.
    private func applyReadyLink(_ text: String) {
        guard let credentials = XtreamReadyLink.parse(text) else { return }
        formKind = .xtream
        xtreamURL = credentials.serverURL
        xtreamUsername = credentials.username
        xtreamPassword = credentials.password
    }

    private func setStage(_ stage: PlaylistValidationService.Stage, _ state: PlaylistValidationService.StageState) {
        addStages[stage] = state
    }

    private func resetStages() {
        addStages = Dictionary(uniqueKeysWithValues: PlaylistValidationService.Stage.allCases.map { ($0, .pending) })
    }

    /// The optional connection-fields group (Q18/G2), same
    /// fields as the gate's.
    private func connectionSections(
        backup: Binding<String>,
        userAgent: Binding<String>,
        headers: Binding<String>
    ) -> some View {
        Group {
            SettingsGroupHeader(title: L("addplaylist.section.connection"))
            SettingsFormCard {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("addplaylist.field.backup_url"))
                    TextField(L("addplaylist.field.backup_url.placeholder"), text: backup)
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
                    TextField(L("headers.user_agent.placeholder"), text: userAgent)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .settingsFieldChrome()
                }
                VStack(alignment: .leading, spacing: 6) {
                    SettingsFieldLabel(title: L("headers.custom"))
                    TextField(L("headers.custom.placeholder"), text: headers, axis: .vertical)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .lineLimit(2...4)
                        .settingsFieldChrome()
                }
            }
        }
    }

    // MARK: - Validation

    private var canSave: Bool {
        guard !isLoading else { return false }
        switch formKind {
        case .xtream:
            return !xtreamURL.trimmingCharacters(in: .whitespaces).isEmpty
                && !xtreamUsername.isEmpty && !xtreamPassword.isEmpty
        case .m3u:
            if hasLocalFile { return true }
            return !m3uURL.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func save() async {
        // G5 (B13): adding a playlist is network-only — EXCEPT an
        // M3U picked from a local file, which imports fine
        // offline. Offline, show the plain message with Retry
        // instead of a spinner against a dead path.
        let needsNetwork = formKind == .xtream || !hasLocalFile
        if needsNetwork, OfflineState.shared.isOffline {
            showOfflineAlert = true
            return
        }
        switch formKind {
        case .xtream: await saveXtream()
        case .m3u: await saveM3U()
        }
    }

    /// Display name when the optional field is left blank: the
    /// server's host for URL-based playlists, the file's name for a
    /// picked file — always from the user's own input.
    private func fallbackName(for urlString: String) -> String {
        if let host = URL(string: urlString)?.host, !host.isEmpty {
            return host
        }
        return urlString
    }

    /// Build 92 (B4, a11 F2): the saved playlist an add would
    /// duplicate — Xtream matches on server + username, M3U on
    /// the URL alone (the gate's round-11 rule). The sheet
    /// previously never checked, so re-adding an account here
    /// silently created a second record and split the user's
    /// favorites/history across two playlist ids.
    private func existingMatch(kind: PlaylistKind, serverURL: String, username: String) async -> Playlist? {
        let all = (try? await AppDatabase.shared.read { db in
            try Playlist.fetchAll(db)
        }) ?? []
        return all.first {
            $0.kind == kind
                && $0.serverURL == serverURL
                && (kind == .m3u || $0.username == username)
        }
    }

    // MARK: - Xtream save (the gate's pipeline)


    /// Build 96 (cross-cutting F3): map a thrown error to the
    /// localized taxonomy instead of surfacing the raw OS error
    /// text (device-locale wording) in the alert — the gate's
    /// `explainedError` pattern, extended with the validation
    /// taxonomy. The raw description goes to the log only.
    private func displayError(for error: Error) -> String {
        Log.error("AddPlaylistSheetView", "raw error: \(error.localizedDescription)")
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

    private func saveXtream() async {
        isLoading = true
        errorMessage = nil
        progressMessage = L("add_playlist.verifying")

        let trimmedURL = xtreamURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = xtreamName.trimmingCharacters(in: .whitespacesAndNewlines)
        var newPlaylist = Playlist(
            name: trimmedName.isEmpty ? fallbackName(for: trimmedURL) : trimmedName,
            serverURL: trimmedURL,
            username: xtreamUsername.trimmingCharacters(in: .whitespacesAndNewlines),
            password: xtreamPassword.trimmingCharacters(in: .whitespacesAndNewlines),
            filterAdultContent: filterAdultContent,
            backupURL: optionalField(xtreamBackupURL),
            customUserAgent: optionalField(xtreamUserAgent),
            customHeadersJSON: Playlist.encodeCustomHeaders(Playlist.parseHeaderLines(xtreamHeadersText))
        )

        // Build 92 (B4): reuse the matching saved record's id +
        // creation date BEFORE the probe, so the probe and the
        // sync update that record in place (entered values win).
        if let existing = await existingMatch(kind: .xtream, serverURL: trimmedURL, username: newPlaylist.username) {
            newPlaylist.id = existing.id
            newPlaylist.createdAt = existing.createdAt
        }

        // Build 61 (B10, Q17 + L1): probe BEFORE saving (distinct
        // plain failures; nothing saved on failure), then the
        // staged import. This sheet's contract is Add & Activate,
        // so success hands the created playlist to the caller
        // directly (the L2 summary lives on the gate).
        resetStages()
        setStage(.connecting, .active)
        do {
            // Build 63: bounded probe + bounded import, same
            // budgets as the service path.
            let probed = try await PlaylistValidationService.withStageTimeout(45) {
                try await PlaylistValidationService.probeXtream(playlist: newPlaylist)
            }
            setStage(.connecting, .done)
            setStage(.verifying, .done)
            setStage(.loadingChannels, .active)
            do {
                try await PlaylistValidationService.withStageTimeout(600) {
                    try await PlaylistSaveService.syncXtream(playlist: probed.playlist, client: probed.client) { message in
                        self.progressMessage = message
                    }
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = displayError(for: error)
                    self.showError = true
                    self.isLoading = false
                    self.progressMessage = nil
                    self.addStages = [:]
                }
                return
            }
            setStage(.loadingChannels, .done)
            setStage(.loadingMoviesSeries, .done)
            ProviderExpiryStore.record(playlistId: probed.playlist.id, expDate: probed.response.userInfo?.expDate)
            // Build 80 (item 9): no guide stage — the TV Guide/EPG
            // system was removed entirely; the add completes with
            // the content stages.
            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
                self.onCreated(probed.playlist)
            }
        } catch let failure as PlaylistValidationService.ValidationFailure {
            await MainActor.run {
                self.errorMessage = failure.errorDescription
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        } catch is PlaylistValidationService.StageTimeoutError {
            // Build 63: a stage timeout reads as unreachable.
            await MainActor.run {
                self.errorMessage = PlaylistValidationService.ValidationFailure.unreachable.errorDescription
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        } catch is CancellationError {
            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        } catch {
            await MainActor.run {
                errorMessage = displayError(for: error)
                showError = true
                isLoading = false
                progressMessage = nil
                addStages = [:]
            }
        }
    }

    // MARK: - M3U save (the gate's pipeline)

    private func saveM3U() async {
        isLoading = true
        errorMessage = nil
        progressMessage = L("add_m3u.preparing")

        let trimmedURL = m3uURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = m3uName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String = {
            if !trimmedName.isEmpty { return trimmedName }
            if let localFileName {
                return (localFileName as NSString).deletingPathExtension
            }
            return fallbackName(for: trimmedURL)
        }()

        // Xtream-style get.php links connect through the Xtream API
        // when possible — identical auto-detection to the gate.
        if !hasLocalFile,
           let credentials = XtreamLinkDetector.detect(urlString: trimmedURL),
           await addAsXtream(credentials: credentials, name: resolvedName) {
            return
        }

        var newPlaylist = Playlist(
            name: resolvedName,
            serverURL: hasLocalFile ? "" : trimmedURL,
            username: "",
            password: "",
            filterAdultContent: false,
            type: .m3u,
            m3uEpgURL: nil,
            backupURL: optionalField(m3uBackupURL),
            customUserAgent: optionalField(m3uUserAgent),
            customHeadersJSON: Playlist.encodeCustomHeaders(Playlist.parseHeaderLines(m3uHeadersText))
        )

        // Build 92 (B4): re-adding a saved URL reuses its record
        // (URL adds only — local files keep their own records).
        if !hasLocalFile,
           let existing = await existingMatch(kind: .m3u, serverURL: trimmedURL, username: "") {
            newPlaylist.id = existing.id
            newPlaylist.createdAt = existing.createdAt
        }

        // Build 61 (B10, Q17 + L1): the staged validation service
        // (probe → import), then Add & Activate as before.
        resetStages()
        do {
            let summary = try await PlaylistValidationService.importM3U(
                playlist: newPlaylist,
                localContent: localContent
            ) { stage, state in
                self.setStage(stage, state)
            }
            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
                self.onCreated(summary.playlist)
            }
        } catch let failure as PlaylistValidationService.ValidationFailure {
            await MainActor.run {
                self.errorMessage = failure.errorDescription
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        } catch is CancellationError {
            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        } catch {
            await MainActor.run {
                self.errorMessage = displayError(for: error)
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
                self.addStages = [:]
            }
        }
    }

    /// The gate's addAsXtream, verbatim except success reports the
    /// created playlist to the caller instead of resetting a form.
    private func addAsXtream(credentials: XtreamLinkDetector.Credentials, name: String) async -> Bool {
        await MainActor.run { progressMessage = L("add_m3u.xtream_detected") }

        var playlist = Playlist(
            name: name,
            serverURL: credentials.serverURL,
            username: credentials.username,
            password: credentials.password,
            type: .xtream,
            backupURL: optionalField(m3uBackupURL),
            customUserAgent: optionalField(m3uUserAgent),
            customHeadersJSON: Playlist.encodeCustomHeaders(Playlist.parseHeaderLines(m3uHeadersText))
        )
        // Build 92 (B4): the detected-link path merges too.
        if let existing = await existingMatch(kind: .xtream, serverURL: credentials.serverURL, username: credentials.username) {
            playlist.id = existing.id
            playlist.createdAt = existing.createdAt
        }
        let client = XtreamAPIClient(playlist: playlist)

        do {
            _ = try await client.verify()
        } catch {
            // get.php link without a working player_api — treat as a regular M3U link.
            return false
        }

        do {
            try await XtreamImporter.syncAndSave(playlist: playlist, client: client) { message in
                self.progressMessage = message
            }
            await MainActor.run {
                self.isLoading = false
                self.progressMessage = nil
                self.onCreated(playlist)
            }
        } catch {
            await MainActor.run {
                self.errorMessage = displayError(for: error)
                self.showError = true
                self.isLoading = false
                self.progressMessage = nil
            }
        }
        return true
    }

    // MARK: - File picker (mirrors the gate / AddM3UPlaylistView)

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
}
