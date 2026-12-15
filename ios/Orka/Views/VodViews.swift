import SwiftUI
import OrkaCore

// Movies and Shows (owner-approved mockups, Dec 2026): shelves per category, a progress strip while
// the full catalog builds in the background, a movie page and a show page. Shared by iPhone and Mac.

#if os(macOS)
let vodDeviceName = "Mac"
let vodPosterWidth: CGFloat = 150
#else
let vodDeviceName = "iPhone"
let vodPosterWidth: CGFloat = 112
#endif

private func durationText(_ seconds: Int) -> String {
    let h = seconds / 3600
    let m = (seconds % 3600) / 60
    return h > 0 ? "\(h) h \(m) m" : "\(m) m"
}

private func clockText(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

// MARK: - Browse

struct VodBrowseView: View {
    /// In the Library tab, a Movies | Shows switch at the top changes this.
    @State private var kind: ContentKind
    private let library: Bool
    @Environment(AppModel.self) private var model
    @State private var category: String?
    @State private var showPanel = false

    init(kind: ContentKind, library: Bool = false) {
        _kind = State(initialValue: kind)
        self.library = library
    }

    var body: some View {
        NavigationStack {
            Group {
                if let p = model.vodSource, !p.isM3U {
                    browse
                } else {
                    unavailable
                }
            }
            // Fills the screen from the first frame (the loading state used to show a narrow strip).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .miniPlayerInset()
            .background(OrkaBackground())
            .navigationTitle(library ? "Library" : VodModel.title(kind))
            .largeNavigationTitle()
            .navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
            .searchButton(vodPages: false)
            .sheet(isPresented: $showPanel) { VodSyncPanel(kind: kind) }
        }
        .task(id: "\(model.vodSource?.id ?? "")|\(kind.rawValue)") { model.vod.open(kind, playlist: model.vodSource) }
        .onChange(of: kind) { _, _ in category = nil }
    }

    private var unavailable: some View {
        VStack(spacing: 10) {
            Image(systemName: kind == .series ? "tv" : "film").font(.largeTitle).foregroundStyle(.secondary)
            Text("\(VodModel.title(kind)) need an Xtream login or a Jellyfin server").font(.headline)
            Text("Free M3U playlists like Free-TV only have live channels.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 80)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
    }

    private var browse: some View {
        let vod = model.vod
        let allCats = vod.categories[kind] ?? []
        // Countries hidden in Channel groups are hidden here too (unless that's turned off).
        let cats = model.visibleVodCategories(kind)
        let jellyfinGrid = model.vodSource?.isJellyfin == true && vod.layout(kind) == .grid
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VodSourcePill()
                    Spacer(minLength: 8)
                    // Jellyfin servers: rows (shelves) or one big poster grid with filters.
                    if model.vodSource?.isJellyfin == true { VodLayoutSwitch(kind: kind) }
                }
                .padding(.horizontal, 16)
                if library {
                    Picker("Show", selection: $kind) {
                        Text("Movies").tag(ContentKind.movies)
                        Text("Shows").tag(ContentKind.series)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                }
                if vod.isSyncing(kind) {
                    VodSyncStrip(kind: kind) { showPanel = true }
                } else if vod.hasFailed(kind) {
                    HStack {
                        Text("Couldn't update: \(vod.statusLine(kind))")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Try again") { vod.sync(kind, playlist: model.vodSource) }.font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                } else if vod.hasCatalog(kind) {
                    // After an update finishes the strip goes away; this says it's done and when.
                    Label(vod.statusLine(kind), systemImage: "checkmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
                if jellyfinGrid {
                    JellyfinGridView(kind: kind)
                } else if cats.isEmpty && !allCats.isEmpty {
                    Text("Every \(VodModel.title(kind).lowercased()) category is in a country you've hidden in Settings > Library > Channel groups.")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                } else if cats.isEmpty {
                    if let error = vod.categoriesError[kind] {
                        VStack(spacing: 10) {
                            Text(error).foregroundStyle(.secondary)
                            Button("Try again") { vod.open(kind, playlist: model.vodSource) }.buttonStyle(.glassProminent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Getting categories…").foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 20)
                    }
                } else {
                    chips(cats)
                    if let category {
                        VodGrid(kind: kind, category: category)
                    } else {
                        shelves(cats)
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    private func chips(_ cats: [ChannelCategory]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip("All", selected: category == nil) { category = nil }
                ForEach(cats) { c in
                    chip(c.name, selected: category == c.id) { category = c.id }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        FilterChip(title: title, selected: selected, action: action)
    }

    @ViewBuilder
    private func shelves(_ cats: [ChannelCategory]) -> some View {
        let vod = model.vod
        let resumes = vod.continueWatching(kind)
        if !resumes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Continue watching").padding(.horizontal, 16)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(resumes, id: \.self) { r in
                            VodResumeCard(resume: r)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
        }
        // Jellyfin servers: the server's own Favorites.
        if let favs = vod.serverFavorites[kind], !favs.isEmpty {
            VodShelf(title: "Favorites", items: favs, seeAll: nil)
        }
        if let recent = vod.recent[kind].map({ model.visibleVodItems($0) }), !recent.isEmpty {
            VodShelf(title: "Recently added", items: recent, seeAll: nil)
        }
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(cats) { c in
                VodCategoryShelf(kind: kind, category: c) { category = c.id }
            }
        }
    }
}

/// One category's row: loads when it scrolls into view.
private struct VodCategoryShelf: View {
    let kind: ContentKind
    let category: ChannelCategory
    let seeAll: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.vod.shelves[VodModel.shelfKey(kind, category.id)]
        Group {
            if let items {
                if !items.isEmpty {
                    VodShelf(title: category.name, items: Array(items.prefix(30)), seeAll: items.count > 6 ? seeAll : nil)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: category.name).padding(.horizontal, 16)
                    RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.05))
                        .frame(height: vodPosterWidth * 1.5)
                        .padding(.horizontal, 16)
                }
            }
        }
        .onAppear { model.vod.loadShelf(kind, category: category.id, playlist: model.vodSource) }
    }
}

struct VodShelf: View {
    let title: String
    let items: [VodItem]
    let seeAll: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, actionTitle: seeAll == nil ? nil : "See all", action: seeAll)
                .padding(.horizontal, 16)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(items) { item in
                        NavigationLink(value: item) { VodPoster(item: item) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }
}

/// A whole category as a grid ("See all" or a category chip).
private struct VodGrid: View {
    let kind: ContentKind
    let category: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.vod.shelves[VodModel.shelfKey(kind, category)]
        Group {
            if let items {
                if items.isEmpty {
                    Text("Nothing in this category.").foregroundStyle(.secondary).padding(.horizontal, 16)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: vodPosterWidth, maximum: vodPosterWidth + 30), spacing: 10)],
                              alignment: .leading, spacing: 16) {
                        ForEach(items) { item in
                            NavigationLink(value: item) { VodPoster(item: item) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
            }
        }
        .onAppear { model.vod.loadShelf(kind, category: category, playlist: model.vodSource) }
    }
}

struct VodPoster: View {
    let item: VodItem
    var width: CGFloat = vodPosterWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RemoteImage(url: item.poster.flatMap(URL.init(string:)), fill: true) {
                    ZStack(alignment: .bottomLeading) {
                        LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                        Text(item.name).font(.caption.weight(.semibold)).lineLimit(3).padding(8)
                    }
                }
                .frame(width: width, height: width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .opacity(item.playsOnApple ? 1 : 0.55)
                if !item.playsOnApple {
                    UnplayableBadge(ext: item.ext).padding(6)
                }
            }
            Text(item.name).font(.caption.weight(.medium)).lineLimit(2).frame(width: width, alignment: .leading)
            if let y = item.year {
                Text(String(y)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }
}

private struct UnplayableBadge: View {
    let ext: String?

    var body: some View {
        Label((ext ?? "?").uppercased(), systemImage: "nosign")
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(.black.opacity(0.8), in: Capsule())
            .accessibilityLabel("Can't play on \(vodDeviceName)")
    }
}

struct VodResumeCard: View {
    let resume: VodModel.Resume
    /// Home marks Jellyfin titles with a small server badge (like UHF), so they stand apart from IPTV rows.
    var badge = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            guard let p = model.vodSource, let ch = model.vod.channel(for: resume.item, episode: resume.episode, playlist: p) else { return }
            model.playVod([ch], index: 0)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottom) {
                    RemoteImage(url: (resume.episode?.image ?? resume.item.poster).flatMap(URL.init(string:)), fill: true) {
                        Color.white.opacity(0.06)
                    }
                    .frame(width: 200, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if badge { JellyfinBadge().padding(6) }
                    }
                    ProgressBar(value: resume.fraction).padding(.horizontal, 8).padding(.bottom, 8)
                }
                Text(resume.item.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text(resume.episode.map { "S\($0.season) · E\($0.number) · \(clockText(resume.duration - resume.position)) left" }
                     ?? "\(clockText(resume.duration - resume.position)) left")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 200, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                model.vod.removeFromContinueWatching(resume.item)
            } label: {
                Label("Remove from Continue watching", systemImage: "xmark.circle")
            }
        }
    }
}

// MARK: - Progress strip and panel

struct VodSyncStrip: View {
    let kind: ContentKind
    let open: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let vod = model.vod
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: vod.progress[kind]?.paused == true ? "pause.circle" : "arrow.clockwise")
                        .foregroundStyle(model.accent)
                    Text("Building search").fontWeight(.bold)
                    Text(vod.statusLine(kind)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }
                .font(.footnote)
                if let f = vod.progress[kind]?.fraction {
                    ProgressView(value: f).tint(model.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .listPanel(cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityHint("Shows each step and lets you cancel")
    }
}

/// Every step with the current one and its progress, plus Cancel and Keep browsing.
struct VodSyncPanel: View {
    let kind: ContentKind
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let vod = model.vod
        let p = vod.progress[kind]
        let current = p?.step ?? .done
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Getting \(VodModel.title(kind)) ready").font(.title2.bold())
                Text("You can keep browsing and watching while this runs.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            step(.categories, current: current, title: "Categories",
                 detail: p.map { $0.categories > 0 ? "\($0.categories) categories" : "Getting the list…" } ?? "")
            step(.downloading, current: current, title: "Downloading \(VodModel.title(kind).lowercased()) list",
                 detail: p.map { String(format: "%.1f MB", Double($0.bytes) / 1_048_576) } ?? "")
            step(.reading, current: current, title: "Reading titles",
                 detail: p.map { r in r.expectedItems.map { "\(r.items.formatted()) of about \($0.formatted())" } ?? "\(r.items.formatted()) so far" } ?? "",
                 fraction: current == .reading ? p?.fraction : nil)
            step(.saving, current: current, title: "Saving for search",
                 detail: "Search works across everything after this")
            Spacer(minLength: 0)
            if p?.paused == true {
                Text("Paused while your stream starts.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else {
                Text("Pauses by itself while a stream is starting.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Button {
                dismiss()
            } label: {
                Text("Keep browsing").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(model.accent)
            Button(role: .destructive) {
                vod.cancel(kind)
                dismiss()
            } label: {
                Text("Cancel").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glass)
            .disabled(!vod.isSyncing(kind))
        }
        .padding(22)
        // Full height so nothing is cut off. Swiping it away keeps the update running; the strip reopens it.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
        .onChange(of: vod.isSyncing(kind)) { _, syncing in
            if !syncing { dismiss() }
        }
    }

    private func step(_ s: VodSyncProgress.Step, current: VodSyncProgress.Step, title: String, detail: String,
                      fraction: Double? = nil) -> some View {
        let done = s.rawValue < current.rawValue
        let now = s == current
        return HStack(alignment: .top, spacing: 14) {
            ZStack {
                if done {
                    Circle().fill(model.accent)
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(.black)
                } else if now {
                    Circle().strokeBorder(model.accent, lineWidth: 3)
                    Circle().fill(model.accent).frame(width: 8, height: 8)
                } else {
                    Circle().strokeBorder(.white.opacity(0.3), lineWidth: 2)
                }
            }
            .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.bold))
                if done || now { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                else { Text(detail).font(.footnote).foregroundStyle(.tertiary) }
                if let fraction { ProgressView(value: fraction).tint(model.accent).padding(.top, 4) }
            }
        }
        .opacity(done || now ? 1 : 0.7)
    }
}

// MARK: - Movie and show pages

struct VodDetailView: View {
    let item: VodItem
    @Environment(AppModel.self) private var model
    @State private var movie: MovieInfo?
    @State private var series: SeriesInfo?
    @State private var error: String?
    @State private var season: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if item.kind == .movies { movieSection } else { seriesSection }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .miniPlayerInset()
        .background(alignment: .top) { backdrop }
        .background(OrkaBackground())
        .navigationTitle(item.name)
        .inlineNavigationTitle()
        .task(id: item.id) {
            if let p = model.vodSource { model.vod.loadFavorite(item, playlist: p) }
            await load()
        }
    }

    private var backdrop: some View {
        let url = (movie?.backdrop ?? series?.backdrop ?? item.poster).flatMap(URL.init(string:))
        return RemoteImage(url: url, fill: true) { Color.clear }
            .frame(height: 360)
            .frame(maxWidth: .infinity)
            .clipped()
            .blur(radius: movie?.backdrop == nil && series?.backdrop == nil ? 30 : 0)
            .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom))
            .opacity(0.8)
            .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VodPoster(item: item, width: 130).frame(height: 195, alignment: .top).clipped()
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(.title2.bold()).lineLimit(3)
                Text(metaLine).font(.footnote).foregroundStyle(.secondary)
                if let r = movie?.rating ?? series?.rating ?? item.rating {
                    Text("★ " + String(format: "%.1f", r)).font(.footnote.weight(.bold)).foregroundStyle(model.highlight)
                }
            }
        }
        .padding(.top, 8)
    }

    private var metaLine: String {
        var parts: [String] = []
        if let y = item.year { parts.append(String(y)) }
        if let d = movie?.duration, d > 0 { parts.append(durationText(d)) }
        if let s = series, !s.seasons.isEmpty { parts.append("\(s.seasons.count) season\(s.seasons.count == 1 ? "" : "s")") }
        if let g = movie?.genre ?? series?.genre { parts.append(g) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let p = model.vodSource else { return }
        do {
            if item.kind == .movies {
                movie = try await model.vod.movieInfo(item, playlist: p)
            } else {
                let s = try await model.vod.seriesInfo(item, playlist: p)
                series = s
                if season == nil { season = model.vod.lastEpisode(of: item)?.episode?.season ?? s.seasons.first }
            }
        } catch {
            self.error = "Couldn't load the details: \(VodModel.friendly(error))"
        }
    }

    // MARK: Movie

    @ViewBuilder
    private var movieSection: some View {
        let ext = movie?.ext ?? item.ext
        let playable = VodFormat.playsOnApple(ext)
        let playItem = withExt(ext)
        let sid = VodModel.streamId(item, nil)
        let resume = model.vod.resumes[sid].flatMap { $0.finished ? nil : $0 }
        if playable {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    play(playItem, episode: nil, queue: nil, fromStart: false)
                } label: {
                    Label(resume.map { "Resume from \(clockText($0.position))" } ?? "Play", systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(model.accent)
                if let resume {
                    ProgressBar(value: resume.fraction)
                    Button("Start over") { play(playItem, episode: nil, queue: nil, fromStart: true) }
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    DownloadButton(item: playItem, episode: nil)
                    favoriteButton
                }
            }
        } else {
            unplayable(ext)
        }
        if let plot = movie?.plot {
            Text(plot).font(.body).foregroundStyle(.primary.opacity(0.9))
        }
        if let cast = movie?.cast {
            Text("Cast: \(cast)").font(.footnote).foregroundStyle(.secondary)
        }
        if let d = movie?.director {
            Text("Director: \(d)").font(.footnote).foregroundStyle(.secondary)
        }
        if movie == nil && error == nil {
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func withExt(_ ext: String?) -> VodItem {
        var copy = item
        copy.ext = ext
        return copy
    }

    private func unplayable(_ ext: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {} label: {
                Text("Can't play on \(vodDeviceName)").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.glass)
            .disabled(true)
            Text("This movie's file type (\((ext ?? "unknown").uppercased())) can't play on iPhone or Mac yet. It plays on your Android TV.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func play(_ item: VodItem, episode: Episode?, queue: [Episode]?, fromStart: Bool) {
        guard let p = model.vodSource else { return }
        if let episode, let queue {
            let playable = queue.filter(\.playsOnApple)
            let channels = playable.compactMap { model.vod.channel(for: item, episode: $0, playlist: p) }
            guard let i = playable.firstIndex(where: { $0.id == episode.id }) else { return }
            model.playVod(channels, index: i, fromStart: fromStart)
        } else if let ch = model.vod.channel(for: item, episode: episode, playlist: p) {
            model.playVod([ch], index: 0, fromStart: fromStart)
        }
    }

    /// Every episode of every season, in random order, as one queue (Next in the player goes on to another
    /// random episode). Each starts from the beginning.
    private func shuffle(_ episodes: [Episode]) {
        guard let p = model.vodSource else { return }
        let channels = episodes.shuffled().compactMap { model.vod.channel(for: item, episode: $0, playlist: p) }
        guard !channels.isEmpty else { return }
        model.playVod(channels, index: 0, fromStart: true)
    }

    /// Jellyfin keeps favorites on the server (the Favorites shelf and Jellyfin's other apps show them).
    private var jellyfinSource: Playlist? {
        model.vodSource.flatMap { $0.isJellyfin ? $0 : nil }
    }

    @ViewBuilder
    private var favoriteButton: some View {
        if let p = jellyfinSource {
            let fav = model.vod.isFavorite(item, playlistId: p.id)
            Button {
                model.vod.toggleFavorite(item, playlist: p)
            } label: {
                Image(systemName: fav ? "heart.fill" : "heart")
                    .font(.headline)
                    .foregroundStyle(fav ? Brand.live : .primary)
                    .frame(width: 44, height: 36)
            }
            .buttonStyle(.glass)
            .accessibilityLabel(fav ? "Remove from favorites" : "Add to favorites")
        }
    }

    // MARK: Show

    @ViewBuilder
    private var seriesSection: some View {
        if let s = series {
            let last = model.vod.lastEpisode(of: item)
            if let last, let ep = last.episode, let eps = s.episodes[ep.season] {
                Button {
                    play(item, episode: ep, queue: eps, fromStart: false)
                } label: {
                    Label("Resume S\(ep.season) · E\(ep.number)", systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(model.accent)
            } else if let first = s.seasons.first, let ep = s.episodes[first]?.first(where: \.playsOnApple) {
                Button {
                    play(item, episode: ep, queue: s.episodes[first], fromStart: false)
                } label: {
                    Label("Play S\(ep.season) · E\(ep.number)", systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(model.accent)
            }
            let all = s.seasons.flatMap { s.episodes[$0] ?? [] }.filter(\.playsOnApple)
            if all.count > 1 || jellyfinSource != nil {
                HStack(spacing: 10) {
                    if all.count > 1 {
                        Button {
                            shuffle(all)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .buttonStyle(.glass)
                    }
                    favoriteButton
                }
            }
            if let plot = s.plot {
                Text(plot).font(.body).foregroundStyle(.primary.opacity(0.9))
            }
            if s.seasons.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(s.seasons, id: \.self) { n in
                            Button { season = n } label: {
                                Text("Season \(n)")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .foregroundStyle(season == n ? Color.black : Color.primary)
                                    .background(season == n ? model.accent : Color.white.opacity(0.08), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            let list = s.episodes[season ?? s.seasons.first ?? 1] ?? []
            LazyVStack(spacing: 12) {
                ForEach(list) { ep in
                    episodeRow(ep, list: list)
                }
            }
            if s.seasons.isEmpty {
                Text("Your provider didn't list any episodes for this show.").foregroundStyle(.secondary)
            }
        } else if error == nil {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 20)
        }
    }

    private func episodeRow(_ ep: Episode, list: [Episode]) -> some View {
        HStack(spacing: 8) {
            episodeButton(ep, list: list)
                .contextMenu {
                    if let p = jellyfinSource {
                        let fav = model.vod.isFavorite(ep, playlistId: p.id)
                        Button {
                            model.vod.toggleFavorite(ep, playlist: p)
                        } label: {
                            Label(fav ? "Remove from favorites" : "Add to favorites", systemImage: fav ? "heart.slash" : "heart")
                        }
                    }
                    if ep.playsOnApple {
                        Button { play(item, episode: ep, queue: list, fromStart: true) } label: {
                            Label("Play from the start", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
            if ep.playsOnApple { DownloadButton(item: item, episode: ep, compact: true) }
        }
    }

    private func episodeButton(_ ep: Episode, list: [Episode]) -> some View {
        let r = model.vod.resumes[VodModel.streamId(item, ep)]
        return Button {
            if ep.playsOnApple { play(item, episode: ep, queue: list, fromStart: false) }
        } label: {
            HStack(spacing: 12) {
                // Every thumbnail is the same 16:9 box; the progress bar sits inside it (as an overlay it
                // can't widen the row, which is what made the pictures look uneven).
                RemoteImage(url: (ep.image ?? item.poster).flatMap(URL.init(string:)), fill: true) {
                    Color.white.opacity(0.06)
                }
                .frame(width: 128, height: 72)
                .clipped()
                .overlay(alignment: .bottom) {
                    if let r { ProgressBar(value: r.fraction).padding(.horizontal, 6).padding(.bottom, 6) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(width: 128, height: 72)
                .opacity(ep.playsOnApple ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("E\(ep.number) · \(ep.title)").font(.subheadline.weight(.semibold)).lineLimit(2)
                        if let p = jellyfinSource, model.vod.isFavorite(ep, playlistId: p.id) {
                            Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Brand.live)
                                .accessibilityLabel("Favorite")
                        }
                    }
                    Group {
                        if !ep.playsOnApple {
                            Text("Can't play on \(vodDeviceName) (\((ep.ext ?? "?").uppercased()))")
                        } else if let r, r.finished {
                            Text("Watched")
                        } else if let r {
                            Text("\(clockText(r.duration - r.position)) left")
                        } else if let d = ep.duration, d > 0 {
                            Text(durationText(d))
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!ep.playsOnApple)
    }
}

// MARK: - Seek bar for movies and episodes (the live player has none)

struct VodSeekBar: View {
    let player: PlayerModel
    /// True while the bar is held (the full screen player keeps its controls up meanwhile).
    var onScrub: (Bool) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @State private var dragging: Double?

    /// Tap anywhere on the bar to jump there, or hold and slide (Alex, Dec 2026). The jump happens on release,
    /// so sliding doesn't fire a seek per finger move (each one makes the server restart its stream).
    var body: some View {
        let total = max(1, player.vodDuration)
        let pos = min(max(0, dragging ?? player.vodPosition), total)
        VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let x = CGFloat(pos / total) * width
                let held = dragging != nil
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: held ? 8 : 5)
                    Capsule().fill(model.accent).frame(width: max(0, x), height: held ? 8 : 5)
                    Circle()
                        .fill(.white)
                        .frame(width: held ? 26 : 18, height: held ? 26 : 18)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        .offset(x: min(max(0, x - (held ? 13 : 9)), width - (held ? 26 : 18)))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            if dragging == nil { onScrub(true) }
                            dragging = Double(min(max(0, g.location.x / width), 1)) * total
                        }
                        .onEnded { g in
                            let target = Double(min(max(0, g.location.x / width), 1)) * total
                            player.seek(to: target)
                            dragging = nil
                            onScrub(false)
                        }
                )
                .animation(.snappy(duration: 0.15), value: held)
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(clockText(pos))
            .accessibilityAdjustableAction { direction in
                player.seek(by: direction == .increment ? 15 : -15)
            }
            HStack {
                Text(clockText(pos))
                Spacer()
                Text("-" + clockText(total - pos))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

/// Marks titles from a Jellyfin server (Home rows, the source pill).
struct JellyfinBadge: View {
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: "server.rack")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(red: 0.67, green: 0.36, blue: 0.76), in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityLabel("From Jellyfin")
    }
}

/// The source pill on Movies and Shows ("Den ⌄"): picks the Xtream login or Jellyfin server they come from.
/// Shown only when there is more than one to pick from.
struct VodSourcePill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sources = model.vodSources
        if sources.count > 1, let current = model.vodSource {
            Menu {
                Section("Movies and Shows from") {
                    ForEach(sources) { p in
                        Button {
                            model.setVodSource(p.id)
                        } label: {
                            if p.id == current.id {
                                Label(p.name, systemImage: "checkmark")
                            } else {
                                Text(p.isJellyfin ? "\(p.name) · Jellyfin" : p.name)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if current.isJellyfin { JellyfinBadge(size: 24) }
                    Text(current.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                }
                .padding(.leading, current.isJellyfin ? 5 : 14)
                .padding(.trailing, 14)
                .padding(.vertical, 5)
                .glassEffect(.regular.interactive(), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Source: \(current.name). Change source")
        }
    }
}
