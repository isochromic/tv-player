import SwiftUI
import OrkaCore

/// A Jellyfin library that isn't Movies or Shows (home videos, music videos, mixed folders), or a folder inside one.
/// Opened from the Home ⌄ menu ("More from <server>") on iPhone and from the sidebar on the Mac.
struct LibraryRoute: Hashable {
    let library: JellyfinMediaLibrary
    var folder: JellyfinFolder?
}

/// The Home ⌄ menu's "More from <server>" section (shown only when the Movies/Shows server has other libraries).
struct OtherLibrariesMenuSection: View {
    @Environment(AppModel.self) private var model
    let open: (JellyfinMediaLibrary) -> Void

    var body: some View {
        let libs = model.vod.otherLibraries
        if !libs.isEmpty {
            Section("More from \(model.libraryServer?.name ?? "Jellyfin")") {
                ForEach(libs) { lib in
                    Button { open(lib) } label: { Label(lib.name, systemImage: LibraryIcon.name(lib)) }
                }
            }
        }
    }
}

enum LibraryIcon {
    static func name(_ lib: JellyfinMediaLibrary) -> String {
        switch lib.collectionType {
        case "movies": return "film"
        case "tvshows": return "tv"
        case "homevideos": return "video"
        case "musicvideos": return "music.note.tv"
        case "music": return "music.note"
        case "photos": return "photo.on.rectangle"
        default: return "folder"
        }
    }
}

/// One library or folder: Continue watching (top level only), Folders | All videos, sort, then folders and videos.
struct LibraryPageView: View {
    let library: JellyfinMediaLibrary
    var folder: JellyfinFolder?
    @Environment(AppModel.self) private var model

    enum Mode: String { case folders, all }

    @State private var mode: Mode = .folders
    @State private var sort: JellyfinFolderSort = .name
    @State private var folders: [JellyfinFolder] = []
    @State private var videos: [JellyfinEntry] = []
    @State private var resume: [JellyfinEntry] = []
    @State private var total = 0
    @State private var received = 0
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var generation = 0

    private var parentId: String { folder?.id ?? library.id }

    private var columns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 14)]
        #else
        [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        #endif
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                controls
                if let note = library.unsupportedText, folder == nil {
                    Text(note).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                if !resume.isEmpty { resumeRow }
                if mode == .folders && !folders.isEmpty { folderGrid }
                if !videos.isEmpty { videoGrid }
                status
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .miniPlayerInset()
        .background(OrkaBackground())
        .navigationTitle(folder?.name ?? library.name)
        .largeNavigationTitle()
        .task(id: "\(model.vodSource?.id ?? "")|\(parentId)|\(mode.rawValue)|\(sort.rawValue)") { await reload() }
    }

    // MARK: Pieces

    private var controls: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "Folders", selected: mode == .folders) { mode = .folders }
                FilterChip(title: "All videos", selected: mode == .all) { mode = .all }
                Menu {
                    ForEach(JellyfinFolderSort.allCases, id: \.self) { s in
                        Button { sort = s } label: {
                            if s == sort { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(sort.title)
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .frame(minHeight: 34)
                    .foregroundStyle(Color.primary)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sort: \(sort.title)")
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private var resumeRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue watching").font(.title3.weight(.bold)).padding(.horizontal, 16)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(resume.enumerated()), id: \.offset) { _, e in
                        NavigationLink(value: e.item) { LibraryVideoCard(entry: e).frame(width: 230) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var folderGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders").font(.title3.weight(.bold)).padding(.horizontal, 16)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(folders) { f in
                    NavigationLink(value: LibraryRoute(library: library, folder: f)) { LibraryFolderCard(folder: f) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var videoGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mode == .folders && !folders.isEmpty {
                Text("Videos").font(.title3.weight(.bold)).padding(.horizontal, 16)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(Array(videos.enumerated()), id: \.offset) { i, e in
                    NavigationLink(value: e.item) { LibraryVideoCard(entry: e) }
                        .buttonStyle(.plain)
                        .onAppear { if i >= videos.count - 8 { Task { await loadMore() } } }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var status: some View {
        if let error, folders.isEmpty && videos.isEmpty {
            VStack(spacing: 10) {
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try again") { Task { await reload() } }.buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            .padding(.horizontal, 24)
        } else if loading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        } else if loaded && folders.isEmpty && videos.isEmpty {
            Text(mode == .all ? "No videos here." : "Nothing here Kroma can play.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        }
    }

    // MARK: Loading

    private func reload() async {
        guard let p = model.vodSource, p.isJellyfin else { return }
        generation += 1
        let gen = generation
        loading = true
        error = nil
        folders = []
        videos = []
        total = 0
        received = 0
        loaded = false
        let client = model.vod.jellyfin
        if folder == nil {
            Task {
                let list = (try? await client.resumeEntries(p, parentId: library.id)) ?? []
                if gen == generation { resume = list }
            }
        }
        do {
            let page = mode == .folders
                ? try await client.folderPage(p, parentId: parentId, sort: sort)
                : try await client.libraryVideos(p, parentId: parentId, sort: sort)
            guard gen == generation else { return }
            folders = page.folders
            videos = page.videos
            total = page.total
            received = page.received
        } catch {
            guard gen == generation else { return }
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
        loading = false
        loaded = true
    }

    private func loadMore() async {
        guard !loading, received < total, let p = model.vodSource, p.isJellyfin else { return }
        let gen = generation
        loading = true
        let client = model.vod.jellyfin
        let page = mode == .folders
            ? try? await client.folderPage(p, parentId: parentId, sort: sort, start: received)
            : try? await client.libraryVideos(p, parentId: parentId, sort: sort, start: received)
        guard gen == generation else { return }
        if let page {
            folders += page.folders
            videos += page.videos
            received += max(page.received, 1)
            total = page.total
        } else {
            received = total  // stop asking; the page shows what it has
        }
        loading = false
    }
}

/// A video: wide picture, progress, title and a short line (year or length).
struct LibraryVideoCard: View {
    let entry: JellyfinEntry
    @Environment(AppModel.self) private var model

    var body: some View {
        let item = entry.item
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    RemoteImage(url: item.poster.flatMap(URL.init(string:)), fill: true) {
                        ZStack {
                            LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                            Image(systemName: item.kind == .series ? "tv" : "play.rectangle")
                                .font(.title2).foregroundStyle(.secondary)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let p = JellyfinPosterMark.progress(entry) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.25))
                                Capsule().fill(model.preset.highlight).frame(width: geo.size.width * p)
                            }
                        }
                        .frame(height: 4)
                        .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
            Text(entry.episode?.title ?? item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let sub = subtitle {
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let ep = entry.episode { parts.append("\(entry.item.name) · S\(ep.season) E\(ep.number)") }
        if let y = entry.item.year, entry.episode == nil { parts.append(String(y)) }
        if let d = entry.duration, d >= 60 { parts.append("\(Int(d / 60)) min") }
        if entry.userData?.played == true { parts.append("Watched") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A folder: its picture (when the server has one) or a folder icon, name and how many things are in it.
struct LibraryFolderCard: View {
    let folder: JellyfinFolder
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let url = folder.image.flatMap(URL.init(string:)) {
                RemoteImage(url: url, fill: true) { Color.white.opacity(0.06) }
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
            } else {
                Color.white.opacity(0.07)
                Image(systemName: "folder")
                    .font(.title3)
                    .foregroundStyle(model.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let n = folder.childCount {
                    Text(n == 1 ? "1 item" : "\(n) items").font(.caption).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.white)
            .padding(12)
        }
        .frame(height: 96)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
