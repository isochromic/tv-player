import SwiftUI
import OrkaCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// True when shown as the iPad sidebar's Settings item instead of a sheet: no Done button.
    var inSidebar = false
    @State private var showAdd = false
    @State private var editing: Playlist?
    @AppStorage(TabLayout.key) private var tabLayout: TabLayout = .separate
    @AppStorage("autoplay_next") private var autoplayNext = true
    /// Settings > Player > Audio language: "en" unless changed, "" = the file's default (read by PlayerModel).
    @AppStorage(AudioLanguage.settingKey) private var audioLanguage = AudioLanguage.defaultCode
    @AppStorage("auto_skip_intros") private var autoSkipIntros = false
    @AppStorage("auto_skip_credits") private var autoSkipCredits = false
    @State private var showSendToTV = false
    @State private var confirmClear: ClearHistory?

    private enum ClearHistory: Identifiable {
        case recents, continueWatching
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            List {
                playlistsSection
                iCloudSection
                librarySection
                homeSection
                sportsSection
                playerSection
                episodesSection
                appearanceSection
                historySection
                if model.playlists.contains(where: \.isJellyfin) { DownloadsSettingsSection() }
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(OrkaBackground())
            .navigationTitle("Settings")
            .inlineNavigationTitle()
            .toolbar {
                if !inSidebar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showAdd) {
                NavigationStack {
                    ScrollView {
                        AddPlaylistForm { showAdd = false }
                            .padding(16)
                    }
                    .background(OrkaBackground())
                    .navigationTitle("Add a playlist")
                    .inlineNavigationTitle()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAdd = false }
                        }
                    }
                }
            }
            .sheet(item: $editing) { p in
                NavigationStack {
                    ScrollView {
                        AddPlaylistForm(editing: p) { editing = nil }
                            .padding(16)
                    }
                    .background(OrkaBackground())
                    .navigationTitle("Edit playlist")
                    .inlineNavigationTitle()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { editing = nil }
                        }
                    }
                }
            }
            .sheet(isPresented: $showSendToTV) { SendToTVView() }
            .task { await model.refreshAccount() }
        }
    }

    private var playlistsSection: some View {
        Section("Playlists") {
            ForEach(model.playlists) { p in
                HStack(spacing: 12) {
                    Button {
                        if p.isJellyfin {
                            model.setVodSource(p.id)
                        } else if p.id != model.active?.id {
                            model.setActive(p.id)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                Text(p.isM3U ? "M3U · \(p.server)" : p.isJellyfin ? "Jellyfin · \(p.username) · \(p.server)" : p.server)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            let uses = [p.id == model.active?.id && p.hasLiveTV ? "Live TV" : nil,
                                        p.id == model.vodSource?.id ? "Movies and Shows" : nil].compactMap { $0 }
                            if !uses.isEmpty {
                                Text(uses.joined(separator: " · ")).font(.caption).foregroundStyle(model.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        editing = p
                    } label: {
                        Image(systemName: "pencil.circle")
                            .font(.title3)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Edit \(p.name)")
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { model.removePlaylist(p.id) }
                    Button("Edit") { editing = p }.tint(model.accent)
                }
                .contextMenu {
                    Button { editing = p } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { model.removePlaylist(p.id) } label: { Label("Remove", systemImage: "trash") }
                }
            }
            Button("Add playlist") { showAdd = true }
            if !model.playlists.isEmpty {
                Button {
                    showSendToTV = true
                } label: {
                    Label("Send to TV", systemImage: "tv.and.mediabox")
                }
            }
            if let a = model.account {
                Text(accountLine(a)).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// iPhone ↔ Mac through the user's iCloud account (CloudSync).
    private var iCloudSection: some View {
        @Bindable var model = model
        return Section {
            Toggle("Sync with iCloud", isOn: $model.iCloudSync)
        } header: {
            Text("iCloud")
        } footer: {
            Text("Keeps Kroma the same on your iPhone and Mac: playlists and logins (in iCloud Keychain), favorites, teams, channel groups, hidden categories, Home settings, Recently watched and Continue watching. For your TV, use Send to TV.")
        }
    }

    private func accountLine(_ a: AccountInfo) -> String {
        var parts: [String] = []
        if let s = a.status { parts.append(s) }
        if let e = a.expiresAt { parts.append("expires " + e.formatted(date: .abbreviated, time: .omitted)) }
        if let c = a.maxConnections { parts.append("\(c) connection\(c == 1 ? "" : "s") allowed") }
        return "Account: " + parts.joined(separator: "  ·  ")
    }

    /// Live TV loads by itself. Movies and Series wait until you ask for them.
    private var librarySection: some View {
        Section {
            LabeledContent("Live TV") {
                switch model.syncStates[.live] ?? .idle {
                case .syncing: Text("Syncing…").foregroundStyle(.secondary)
                case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(1)
                case .idle:
                    if let at = model.liveSyncedAt {
                        Text(at.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                    } else {
                        Text("Not synced").foregroundStyle(.secondary)
                    }
                }
            }
            Button("Sync Live TV now") { Task { await model.refreshLive() } }
                .disabled(model.syncStates[.live] == .syncing)
            NavigationLink {
                ChannelGroupsView()
            } label: {
                LabeledContent("Channel groups") {
                    let total = model.groupsWithChannels.count
                    let shown = model.groupsWithChannels.filter { model.isGroupVisible($0.id) }.count
                    Text(shown == total ? "All shown" : "\(shown) of \(total) shown")
                }
            }
            .disabled(model.allChannelCount == 0)
            if model.active?.isM3U == true {
                LabeledContent("TV guide") {
                    switch model.guideState {
                    case .syncing: Text("Updating…").foregroundStyle(.secondary)
                    case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(1)
                    case .idle:
                        if !model.guideHasSource && model.guideUpdated == nil {
                            Text("No guide link").foregroundStyle(.secondary)
                        } else if let at = model.guideUpdated {
                            Text("\(model.guideChannelCount) channels · \(at.formatted(.relative(presentation: .named)))")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Not loaded").foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Update guide now") { model.loadGuide(force: true) }
                    .disabled(model.guideState == .syncing)
            }
            if let v = model.vodSource, v.isJellyfin {
                LabeledContent("Movies and Shows") { Text("From \(v.name) (Jellyfin)").foregroundStyle(.secondary) }
            } else if model.vodSource != nil {
                ForEach(VodModel.kinds, id: \.self) { kind in
                    vodRow(kind)
                }
            } else {
                LabeledContent("Movies and Shows") { Text("Xtream and Jellyfin only").foregroundStyle(.secondary) }
            }
        } header: {
            Text("Library")
        } footer: {
            Text("Kroma only loads Live TV when it opens, so you get to your games fast. Movies and Shows download only when you ask, in the background, and pause while a stream starts.")
        }
        .onAppear { model.vod.loadSummaries(for: model.vodSource) }
    }

    @ViewBuilder
    private func vodRow(_ kind: ContentKind) -> some View {
        let vod = model.vod
        let name = kind == .series ? "Shows" : "Movies"
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(name) {
                Text(vod.statusLine(kind))
                    .foregroundStyle(vod.hasFailed(kind) ? Color.red : Color.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            if vod.isSyncing(kind) {
                if let f = vod.progress[kind]?.fraction {
                    ProgressView(value: f).tint(model.accent)
                }
            }
        }
        NavigationLink {
            VodCategoriesView(kind: kind)
        } label: {
            LabeledContent(kind == .series ? "Show categories" : "Movie categories") {
                let hidden = (model.hiddenVodCategories[kind] ?? []).count
                Text(hidden == 0 ? "All shown" : "\(hidden) hidden")
            }
        }
        if vod.isSyncing(kind) {
            Button("Cancel \(name) update", role: .destructive) { vod.cancel(kind) }
        } else {
            Button("Update \(name) now") { vod.sync(kind, playlist: model.vodSource) }
        }
    }

    private var homeSection: some View {
        Section {
            #if os(iOS)
            // The iPad has every section in its sidebar, so this iPhone choice doesn't apply there.
            if !Device.isPad {
                Picker("Tabs", selection: $tabLayout) {
                    ForEach(TabLayout.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            #endif
            NavigationLink {
                FeaturedSettingsView()
            } label: {
                HStack {
                    Text("Featured")
                    Spacer()
                    Text(model.featuredSummary).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Home")
        } footer: {
            #if os(iOS)
            Text("One Library tab puts Movies and Shows together and brings back the round Search button.")
            #endif
        }
    }

    /// Which video engine plays streams. Automatic = AVPlayer first, FFmpeg engine when it can't.
    private var playerSection: some View {
        Section {
            Picker("Video engine", selection: Binding(get: { model.engineMode }, set: { model.setEngineMode($0) })) {
                ForEach(EngineMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Audio language", selection: $audioLanguage) {
                Text("File's default").tag("")
                ForEach(AudioLanguage.choices, id: \.self) { code in
                    Text(AudioLanguage.name(code) ?? code).tag(code)
                }
            }
        } header: {
            Text("Player")
        } footer: {
            Text((FFmpegPlayback.isAvailable
                 ? "Automatic plays with Apple first (best battery, picture in picture, AirPlay) and switches to AetherEngine when a stream won't play there, such as MKV movies or raw TS channels."
                 : "This build has only Apple's player.") + " Audio language: videos with several audio tracks start in this one when they have it; pick another while playing with the speaker button.")
        }
    }

    /// Shows: play the next episode by itself (on by default); Jellyfin: skip intros / credits by
    /// themselves (off by default, Alex Dec 2026). Read by PlayerModel.
    private var episodesSection: some View {
        Section {
            Toggle("Play next episode automatically", isOn: $autoplayNext)
            Toggle("Skip intros automatically", isOn: $autoSkipIntros)
            Toggle("Skip credits automatically", isOn: $autoSkipCredits)
        } header: {
            Text("Movies and Shows")
        } footer: {
            Text("When an episode ends, the next one starts after a 10-second countdown. Skipping intros (and recaps) and credits uses the times your Jellyfin server marks with the Intro Skipper plugin; skipping credits goes straight to the next episode.")
        }
    }

    private var sportsSection: some View {
        Section("Sports") {
            Toggle("Show scores", isOn: Binding(get: { model.showScores }, set: { model.setShowScores($0) }))
            NavigationLink {
                TeamPickerView()
            } label: {
                HStack {
                    Text("My teams")
                    Spacer()
                    Text(model.favoriteTeams.isEmpty ? "None yet" : "\(model.favoriteTeams.count) selected")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Clear Recently watched (Home) and Continue watching (Movies and Shows).
    private var historySection: some View {
        let hasVod = model.vodSource != nil
        let resumeCount = model.vod.continueWatchingCount
        return Section {
            Button(role: .destructive) {
                confirmClear = .recents
            } label: {
                LabeledContent("Clear Recently watched",
                               value: model.recents.isEmpty ? "Empty" : "\(model.recents.count)")
            }
            .disabled(model.recents.isEmpty)
            if hasVod {
                Button(role: .destructive) {
                    confirmClear = .continueWatching
                } label: {
                    LabeledContent("Clear Continue watching",
                                   value: resumeCount == 0 ? "Empty" : "\(resumeCount)")
                }
                .disabled(resumeCount == 0)
            }
        } header: {
            Text("History")
        } footer: {
            Text("You can also remove one channel or title: touch and hold it on Home, Movies or Shows.")
        }
        .task(id: model.vodSource?.id) {
            if let id = model.vodSource?.id { model.vod.loadResumes(id) }
        }
        .confirmationDialog(
            confirmClear == .recents ? "Clear Recently watched?" : "Clear Continue watching?",
            isPresented: Binding(get: { confirmClear != nil }, set: { if !$0 { confirmClear = nil } }),
            titleVisibility: .visible,
            presenting: confirmClear
        ) { which in
            Button("Clear", role: .destructive) {
                switch which {
                case .recents: model.clearRecents()
                case .continueWatching:
                    if let id = model.vodSource?.id { model.vod.clearContinueWatching(id) }
                }
            }
        } message: { which in
            Text(which == .recents
                 ? "The channels row on Home starts empty again."
                 : "Movies and shows you started will start from the beginning.")
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Accent color")
                    Spacer()
                    Text(model.preset.name).foregroundStyle(model.accent)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 12) {
                    ForEach(Brand.presets) { p in
                        Button {
                            model.setAccent(p)
                        } label: {
                            Circle()
                                .fill(p.color)
                                .frame(width: 44, height: 44)
                                .overlay {
                                    if p.name == model.accentName {
                                        Image(systemName: "checkmark").font(.headline.bold()).foregroundStyle(.black.opacity(0.75))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(p.name)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// The brand lives here (not on Home): logo, name and version on a glass card.
    private var aboutSection: some View {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return Section("About") {
            VStack(spacing: 10) {
                ZStack {
                    // Soft teal-and-lime glow behind the mark.
                    Circle()
                        .fill(RadialGradient(colors: [model.accent.opacity(0.45), .clear], center: .center, startRadius: 4, endRadius: 70))
                        .frame(width: 140, height: 140)
                    Circle()
                        .fill(RadialGradient(colors: [model.highlight.opacity(0.18), .clear], center: .bottomLeading, startRadius: 2, endRadius: 60))
                        .frame(width: 140, height: 140)
                    Image("kroma_mark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                        .shadow(color: model.accent.opacity(0.5), radius: 12)
                }
                .frame(height: 112)
                Text("Kroma")
                    .font(.largeTitle.bold())
                Text("Live TV, your guide and every game, in one place.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if VodModel.tmdbKey != nil {
                    // Required by TMDB's terms.
                    Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Text("Version \(v) (\(b))")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .padding(.horizontal, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .accessibilityElement(children: .combine)
            NavigationLink("Open-source licenses") { LicensesView() }
        }
    }
}

struct TeamPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var league: League = .nfl
    @State private var search = ""

    private var shown: [Team] {
        let all = model.teams[league] ?? []
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return all }
        return all.filter { $0.displayName.lowercased().contains(q) || $0.abbr.lowercased() == q }
    }

    var body: some View {
        List {
            Section {
                Picker("League", selection: $league) {
                    ForEach(League.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
            }
            Section {
                if let error = model.teamsError, model.teams[league] == nil {
                    Text(error).foregroundStyle(.secondary)
                } else if model.teams[league] == nil {
                    HStack(spacing: 10) { ProgressView(); Text("Loading teams…").foregroundStyle(.secondary) }
                } else if shown.isEmpty {
                    Text("No teams match \"\(search)\".").foregroundStyle(.secondary)
                } else {
                    ForEach(shown) { team in
                        Button {
                            model.toggleTeam(team)
                        } label: {
                            HStack(spacing: 12) {
                                TeamLogo(team: team, size: 30)
                                Text(team.displayName)
                                Spacer()
                                Image(systemName: model.isFavoriteTeam(team) ? "heart.fill" : "heart")
                                    .foregroundStyle(model.isFavoriteTeam(team) ? Brand.live : Color.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle("My teams")
        .inlineNavigationTitle()
        .searchable(text: $search, prompt: "Find a team")
        .task(id: league) { await model.loadTeams(league) }
    }
}

/// Xtream Codes login. Used on first launch and from Settings.
struct AddPlaylistForm: View {
    @Environment(AppModel.self) private var model
    /// Set when editing an existing playlist: the form starts filled in and the type is fixed.
    let editing: Playlist?
    let onDone: () -> Void

    init(editing: Playlist? = nil, onDone: @escaping () -> Void = {}) {
        self.editing = editing
        self.onDone = onDone
        let p = editing
        _kind = State(initialValue: p?.isM3U == true ? .m3u : (p?.isJellyfin == true ? .jellyfin : .xtream))
        _name = State(initialValue: p?.name ?? "")
        _server = State(initialValue: (p?.isM3U == false ? p?.server : nil) ?? "")
        _username = State(initialValue: p?.username ?? "")
        _password = State(initialValue: p?.password ?? "")
        _link = State(initialValue: p?.m3uURL ?? "")
        _guideLink = State(initialValue: p?.epgURL ?? "")
    }

    private enum Kind: String, CaseIterable { case m3u = "M3U link", xtream = "Xtream", jellyfin = "Jellyfin" }

    /// Free, legal playlists for trying Kroma out.
    private static let freeSources: [(name: String, link: String)] = [
        ("Free-TV", "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8"),
        ("iptv-org (US)", "https://iptv-org.github.io/iptv/countries/us.m3u"),
        ("iptv-org (all)", "https://iptv-org.github.io/iptv/index.m3u"),
    ]

    @State private var kind: Kind = .xtream
    @State private var name = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var link = ""
    @State private var guideLink = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            if editing == nil {
                Picker("Type", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) { error = nil }
            }

            field(editing == nil ? "Name (optional)" : "Name", text: $name)
            if kind == .jellyfin {
                field("Server address", text: $server, placeholder: "192.168.1.20:8096 or https://jellyfin.example.com", keyboard: .url)
                field("Username", text: $username)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password").font(.footnote).foregroundStyle(.secondary)
                    SecureField(editing == nil ? "Password" : "Only to sign in again", text: $password)
                        .plainTextEntry()
                        .padding(14)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            } else if kind == .xtream {
                field("Server URL", text: $server, placeholder: "http://example.com:8080", keyboard: .url)
                field("Username", text: $username)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password").font(.footnote).foregroundStyle(.secondary)
                    SecureField("Password", text: $password)
                        .plainTextEntry()
                        .padding(14)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            } else {
                field("Playlist link", text: $link, placeholder: "https://example.com/playlist.m3u", keyboard: .url)
                field("Guide link (optional)", text: $guideLink, placeholder: "https://example.com/guide.xml", keyboard: .url)
                if editing == nil { VStack(alignment: .leading, spacing: 8) {
                    Text("Free and legal to try").font(.footnote).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Self.freeSources, id: \.link) { src in
                                Button(src.name) {
                                    link = src.link
                                    if name.isEmpty || Self.freeSources.contains(where: { $0.name == name }) { name = src.name }
                                }
                                .buttonStyle(.glass)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
                .frame(maxWidth: .infinity, alignment: .leading) }
            }
            Button {
                submit()
            } label: {
                Text(busy ? (kind == .m3u ? "Loading playlist…" : kind == .jellyfin ? "Signing in…" : "Connecting…")
                     : (editing == nil ? (kind == .jellyfin ? "Sign in" : "Save and connect") : "Save changes"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(busy)
            if let error {
                Text(error).font(.subheadline).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if kind == .jellyfin {
                Text("Your Jellyfin server shows up as its own source: switch to it in Settings > Playlists and Movies and Shows fill from it. Kroma keeps a sign-in token, not your password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if kind == .m3u {
                Text("M3U links come from legal sources like Free-TV, iptv-org, an HDHomeRun or a Plex/Jellyfin server. iPhones play HLS (.m3u8) streams; other kinds may not play here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String = "", keyboard: FieldKeyboard = .standard) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            TextField(placeholder.isEmpty ? title : placeholder, text: text)
                .plainTextEntry(keyboard)
                .padding(14)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func submit() {
        if busy { return }
        busy = true
        error = nil
        Task {
            let result: String?
            if let editing {
                result = await model.updatePlaylist(editing, name: name, server: server, username: username,
                                                    password: password, link: link, guideLink: guideLink)
            } else if kind == .m3u {
                result = await model.addM3UPlaylist(name: name, link: link, guideLink: guideLink)
            } else if kind == .jellyfin {
                result = await model.addJellyfinServer(name: name, server: server, username: username, password: password)
            } else {
                result = await model.addPlaylist(name: name, server: server, username: username, password: password)
            }
            busy = false
            if let result { error = result } else { onDone() }
        }
    }
}

/// First launch, before there's a playlist.
struct WelcomeView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image("kroma_mark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                    .padding(.top, 48)
                Text("Welcome to Kroma").font(.title.bold()).multilineTextAlignment(.center)
                Text("Add your Xtream login or an M3U playlist link to start watching. Your channels load once, then Kroma opens straight to your games.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                AddPlaylistForm()
                    .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(OrkaBackground())
    }
}

/// Show or hide whole channel groups. Hidden groups disappear from the Guide, Search and the
/// channels suggested for games. Favorites and recently watched aren't affected.
struct ChannelGroupsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        let groups = model.groupsWithChannels
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = q.isEmpty ? groups : groups.filter {
            ChannelSearch.matches(nameWords: ChannelSearch.words($0.name), queryWords: ChannelSearch.words(q))
        }
        List {
            if q.isEmpty {
                let prefixes = model.groupPrefixes()
                if !prefixes.isEmpty {
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                            ForEach(prefixes, id: \.tag) { p in
                                prefixChip(p.tag, ids: p.ids)
                            }
                        }
                        .padding(.vertical, 6)
                    } header: {
                        Text("By country")
                    } footer: {
                        Text("Tap a tag to show or hide all of its groups. To keep only one country, choose Hide all from the menu, then tap its tag.")
                    }
                    Section {
                        Toggle("Also hide in Movies and Shows", isOn: Binding(
                            get: { model.vodFollowsGroups },
                            set: { model.vodFollowsGroups = $0 }
                        ))
                    } footer: {
                        Text("A country with all its groups hidden here is hidden in Movies and Shows too, so \"|NL| NETFLIX\" goes when NL is hidden. Categories without a country tag always show.")
                    }
                }
            }
            Section(q.isEmpty ? "Groups" : "Matching groups") {
                ForEach(shown) { c in
                    Toggle(isOn: Binding(
                        get: { model.isGroupVisible(c.id) },
                        set: { model.setGroups([c.id], visible: $0) }
                    )) {
                        HStack {
                            Text(c.name).lineLimit(1)
                            Spacer()
                            Text("\(model.library.counts[c.id] ?? 0)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle("Channel groups")
        .inlineNavigationTitle()
        .searchable(text: $search, prompt: "Find a group")
        .toolbar {
            ToolbarItem(placement: .trailingBar) {
                Menu {
                    Button("Show all") { model.setGroups(groups.map(\.id), visible: true) }
                    Button("Hide all", role: .destructive) { model.setGroups(groups.map(\.id), visible: false) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    /// Filled = all shown, outlined = some shown, dim = all hidden.
    private func prefixChip(_ tag: String, ids: [String]) -> some View {
        let visibleCount = ids.filter { model.isGroupVisible($0) }.count
        let all = visibleCount == ids.count
        let none = visibleCount == 0
        return Button {
            model.setGroups(ids, visible: none)
        } label: {
            VStack(spacing: 2) {
                Text(tag).font(.headline)
                Text("\(ids.count) group\(ids.count == 1 ? "" : "s")").font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .foregroundStyle(all ? Color.black : (none ? Color.secondary : Color.primary))
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(all ? model.accent : Color.white.opacity(none ? 0.04 : 0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(none ? Color.clear : model.accent.opacity(all ? 0 : 0.8), lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tag), \(none ? "hidden" : (all ? "shown" : "partly shown"))")
    }
}


/// Settings > Library > Movie / Show categories: hide the ones you don't want (per playlist).
/// Hidden ones leave Movies/Shows, Recently added, search and the Featured slides.
struct VodCategoriesView: View {
    let kind: ContentKind
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        let all = model.vod.categories[kind] ?? []
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = q.isEmpty ? all : all.filter {
            ChannelSearch.matches(nameWords: ChannelSearch.words($0.name), queryWords: ChannelSearch.words(q))
        }
        let countryTags = model.hiddenCountryTags
        List {
            if all.isEmpty {
                if let error = model.vod.categoriesError[kind] {
                    Text(error).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) { ProgressView(); Text("Getting categories…").foregroundStyle(.secondary) }
                }
            } else {
                if q.isEmpty {
                    let prefixes = tags(all)
                    if !prefixes.isEmpty {
                        Section {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
                                ForEach(prefixes, id: \.tag) { p in chip(p.tag, ids: p.ids) }
                            }
                            .padding(.vertical, 6)
                        } header: {
                            Text("By country")
                        } footer: {
                            Text("Tap a tag to show or hide all of its categories.")
                        }
                    }
                }
                Section {
                    ForEach(shown) { c in
                        let countryHidden = ChannelSearch.groupPrefix(c.name).map { countryTags.contains($0) } ?? false
                        Toggle(isOn: Binding(
                            get: { model.isVodCategoryShown(kind, c.id) },
                            set: { model.setVodCategories(kind, [c.id], visible: $0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).lineLimit(1)
                                if countryHidden {
                                    Text("Hidden by Channel groups").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text(q.isEmpty ? "Categories" : "Matching categories")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle(kind == .series ? "Show categories" : "Movie categories")
        .inlineNavigationTitle()
        .searchable(text: $search, prompt: "Find a category")
        .toolbar {
            ToolbarItem(placement: .trailingBar) {
                Menu {
                    Button("Show all") { model.setVodCategories(kind, all.map(\.id), visible: true) }
                    Button("Hide all", role: .destructive) { model.setVodCategories(kind, all.map(\.id), visible: false) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task { await model.vod.loadCategoriesForSettings(kind, playlist: model.vodSource) }
    }

    private func tags(_ cats: [ChannelCategory]) -> [(tag: String, ids: [String])] {
        var map: [String: [String]] = [:]
        for c in cats { if let t = ChannelSearch.groupPrefix(c.name) { map[t, default: []].append(c.id) } }
        return map.map { ($0.key, $0.value) }.sorted { a, b in a.ids.count != b.ids.count ? a.ids.count > b.ids.count : a.tag < b.tag }
    }

    private func chip(_ tag: String, ids: [String]) -> some View {
        let visible = ids.filter { model.isVodCategoryShown(kind, $0) }.count
        let all = visible == ids.count
        let none = visible == 0
        return Button {
            model.setVodCategories(kind, ids, visible: none)
        } label: {
            VStack(spacing: 2) {
                Text(tag).font(.headline)
                Text("\(ids.count) categor\(ids.count == 1 ? "y" : "ies")").font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(all ? model.accent.opacity(0.85) : Color.white.opacity(none ? 0.04 : 0.12),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .foregroundStyle(all ? Color.black : (none ? Color.secondary : Color.primary))
        }
        .buttonStyle(.plain)
    }
}
