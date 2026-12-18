import SwiftUI
import OrkaCore

// Offline downloads (Jellyfin): the Download button and quality sheet on a title's page, the
// Downloads screen (Home ⌄ menu on iPhone, sidebar on Mac) and Settings > Downloads.

struct DownloadsRoute: Hashable {}
private struct DownloadedShowRoute: Hashable { let playlistId: String; let showId: String }

private func sizeLine(_ r: DownloadRecord) -> String {
    switch r.state {
    case .done:
        return "\(r.quality.shortTitle) · \(ByteText.string(r.bytesWritten))"
    case .failed:
        return r.error ?? "The download stopped."
    case .paused:
        return "Paused · \(ByteText.string(r.bytesWritten))" + (r.bytesExpected.map { " of about \(ByteText.string($0))" } ?? "")
    case .queued:
        return "Waiting…"
    case .downloading:
        if let e = r.bytesExpected, e > 0 {
            return "\(r.quality.title) · \(ByteText.string(r.bytesWritten)) of \(r.quality == .original ? "" : "about ")\(ByteText.string(e))"
        }
        return "\(r.quality.title) · \(ByteText.string(r.bytesWritten))"
    }
}

/// Plays downloaded movies or episodes (a show's downloaded episodes become the player's queue).
@MainActor
private func playDownloads(_ list: [DownloadRecord], index: Int, model: AppModel) {
    guard list.indices.contains(index),
          let p = model.playlists.first(where: { $0.id == list[index].playlistId }) else { return }
    model.vod.loadResumes(p.id)
    let channels = list.compactMap { model.vod.channel(for: $0.item, episode: $0.episode, playlist: p) }
    guard channels.count == list.count else { return }
    model.playVod(channels, index: index)
}

// MARK: - Downloads screen

struct DownloadsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let dl = model.vod.downloads
        let done = dl.finished
        let movies = done.filter { $0.episode == nil }
        let shows = Dictionary(grouping: done.filter { $0.episode != nil }) { "\($0.playlistId)|\($0.item.itemId)" }
            .values.map { $0.sorted { ($0.episode!.season, $0.episode!.number) < ($1.episode!.season, $1.episode!.number) } }
            .sorted { $0[0].item.name.localizedCaseInsensitiveCompare($1[0].item.name) == .orderedAscending }
        List {
            pendingBanner
            Section {
                LabeledContent("Using", value: ByteText.string(dl.usedBytes))
                if let free = dl.freeBytes {
                    LabeledContent("Free on this \(vodDeviceName)", value: ByteText.string(free))
                }
            }
            if !dl.active.isEmpty {
                Section("Downloading") {
                    ForEach(dl.active) { r in ActiveDownloadRow(record: r) }
                }
            }
            if !movies.isEmpty {
                Section("Movies") {
                    ForEach(movies) { r in
                        DownloadedRow(record: r) { playDownloads([r], index: 0, model: model) }
                    }
                }
            }
            if !shows.isEmpty {
                Section("Shows") {
                    ForEach(shows, id: \.[0].id) { eps in
                        NavigationLink(value: DownloadedShowRoute(playlistId: eps[0].playlistId, showId: eps[0].item.itemId)) {
                            showRow(eps)
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                for r in eps { dl.delete(r.id) }
                            } label: { Label("Delete all \(eps.count) episodes", systemImage: "trash") }
                        }
                    }
                }
            }
            if dl.records.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("No downloads yet").font(.headline)
                        Text("Open a movie or show from your Jellyfin server and choose Download to watch it without a connection.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .miniPlayerInset()
        .background(OrkaBackground())
        .navigationTitle("Downloads")
        .largeNavigationTitle()
        .navigationDestination(for: DownloadedShowRoute.self) { DownloadedShowView(route: $0) }
        .task {
            dl.loadIfNeeded()
            for p in model.playlists where p.isJellyfin {
                await dl.flush(p, client: model.vod.jellyfin)
            }
        }
    }

    @ViewBuilder
    private var pendingBanner: some View {
        let dl = model.vod.downloads
        let waiting = model.playlists.filter(\.isJellyfin).compactMap { p -> (String, Int)? in
            let n = dl.pendingCount(p.id)
            return n > 0 ? (p.name, n) : nil
        }
        if let w = waiting.first {
            let (name, n) = w
            Section {
                Label {
                    Text("\(n) watch update\(n == 1 ? "" : "s") will go to \(name) next time Kroma reaches it.")
                        .font(.subheadline)
                } icon: {
                    Image(systemName: "wifi.slash").foregroundStyle(model.accent)
                }
            }
        }
    }

    private func showRow(_ eps: [DownloadRecord]) -> some View {
        let seasons = Set(eps.compactMap { $0.episode?.season }).sorted()
        let seasonText = seasons.count == 1 ? "Season \(seasons[0])" : "\(seasons.count) seasons"
        let size = eps.reduce(Int64(0)) { $0 + $1.bytesWritten }
        return HStack(spacing: 12) {
            VodPoster(item: eps[0].item, width: 54).frame(height: 81).clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(eps[0].item.name).font(.headline).lineLimit(2)
                Text("\(seasonText) · \(eps.count) episode\(eps.count == 1 ? "" : "s") · \(ByteText.string(size))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A finished download: tap to play; swipe or touch and hold to delete.
private struct DownloadedRow: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord
    let play: () -> Void

    var body: some View {
        let r = record
        let resume = model.vod.resumes[r.streamId]
        Button(action: play) {
            HStack(spacing: 12) {
                if let ep = r.episode {
                    RemoteImage(url: (ep.image ?? r.item.poster).flatMap(URL.init(string:)), fill: true) {
                        Color.white.opacity(0.06)
                    }
                    .frame(width: 96, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    VodPoster(item: r.item, width: 54).frame(height: 81).clipped()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.episode.map { "E\($0.number) · \($0.title)" } ?? r.item.name)
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(sizeLine(r)).font(.caption).foregroundStyle(.secondary)
                    if let resume, resume.finished {
                        Text("Watched").font(.caption).foregroundStyle(.secondary)
                    } else if let resume, resume.position > 30 {
                        ProgressBar(value: resume.fraction).frame(maxWidth: 140)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill").foregroundStyle(model.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) { model.vod.downloads.delete(r.id) } label: { Label("Delete", systemImage: "trash") }
        }
        .contextMenu {
            Button(role: .destructive) { model.vod.downloads.delete(r.id) } label: { Label("Delete download", systemImage: "trash") }
        }
    }
}

/// A download in progress, paused or stopped.
private struct ActiveDownloadRow: View {
    @Environment(AppModel.self) private var model
    let record: DownloadRecord

    var body: some View {
        let r = record
        let dl = model.vod.downloads
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(r.displayName).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(sizeLine(r)).font(.caption).foregroundStyle(r.state == .failed ? Color.orange : Color.secondary)
                if r.state == .downloading || r.state == .paused {
                    if let f = r.fraction {
                        ProgressBar(value: f)
                    } else {
                        ProgressView().progressViewStyle(.linear).tint(model.accent)
                    }
                }
            }
            Spacer(minLength: 0)
            switch r.state {
            case .downloading, .queued:
                Button { dl.pause(r.id) } label: { Image(systemName: "pause.circle.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel("Pause")
            case .paused, .failed:
                Button { dl.resume(r.id) } label: {
                    Image(systemName: r.state == .failed ? "arrow.clockwise.circle.fill" : "play.circle.fill").font(.title2)
                }
                .buttonStyle(.plain).accessibilityLabel(r.state == .failed ? "Try again" : "Resume")
            case .done:
                EmptyView()
            }
        }
        .foregroundStyle(model.accent)
        .swipeActions {
            Button(role: .destructive) { dl.delete(r.id) } label: { Label("Cancel", systemImage: "xmark") }
        }
        .contextMenu {
            Button(role: .destructive) { dl.delete(r.id) } label: { Label("Cancel download", systemImage: "xmark") }
        }
    }
}

/// A show's downloaded episodes.
private struct DownloadedShowView: View {
    @Environment(AppModel.self) private var model
    let route: DownloadedShowRoute

    var body: some View {
        let eps = model.vod.downloads.finished
            .filter { $0.playlistId == route.playlistId && $0.item.itemId == route.showId && $0.episode != nil }
            .sorted { ($0.episode!.season, $0.episode!.number) < ($1.episode!.season, $1.episode!.number) }
        let seasons = Array(Set(eps.compactMap { $0.episode?.season })).sorted()
        List {
            ForEach(seasons, id: \.self) { s in
                Section("Season \(s)") {
                    ForEach(eps.filter { $0.episode?.season == s }) { r in
                        DownloadedRow(record: r) {
                            if let i = eps.firstIndex(of: r) { playDownloads(eps, index: i, model: model) }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .miniPlayerInset()
        .background(OrkaBackground())
        .navigationTitle(eps.first?.item.name ?? "Downloads")
        .inlineNavigationTitle()
    }
}

// MARK: - Download button and sheet (a title's page)

/// "Download" on a movie's page or an episode row; shows progress, then "Downloaded".
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: VodItem
    let episode: Episode?
    var compact = false
    /// The server the title is from (the Movies and Shows source when not given).
    var playlist: Playlist? = nil
    /// Told when the size picker opens and closes (the player keeps its controls up meanwhile: the picker hangs off
    /// this button, so hiding the controls closed it after a few seconds, Alex Dec 2026).
    var onSheet: ((Bool) -> Void)? = nil
    @State private var choosing = false

    var body: some View {
        if let p = playlist ?? model.vodSource, p.isJellyfin {
            let dl = model.vod.downloads
            let r = dl.record(playlistId: p.id, itemId: episode?.id ?? item.itemId)
            Group {
                switch r?.state {
                case nil:
                    Button { choosing = true } label: {
                        if compact {
                            Image(systemName: "arrow.down.circle").font(.title3)
                        } else {
                            Label("Download", systemImage: "arrow.down.circle")
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                    }
                    .accessibilityLabel("Download")
                case .done?:
                    Menu {
                        Button(role: .destructive) { dl.delete(r!.id) } label: { Label("Delete download", systemImage: "trash") }
                    } label: {
                        if compact {
                            Image(systemName: "arrow.down.circle.fill").font(.title3)
                        } else {
                            Label("Downloaded · \(r!.quality.shortTitle)", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                    }
                    .accessibilityLabel("Downloaded")
                case let state?:
                    Menu {
                        if state == .downloading || state == .queued {
                            Button { dl.pause(r!.id) } label: { Label("Pause", systemImage: "pause") }
                        } else {
                            Button { dl.resume(r!.id) } label: {
                                Label(state == .failed ? "Try again" : "Resume", systemImage: "arrow.down")
                            }
                        }
                        Button(role: .destructive) { dl.delete(r!.id) } label: { Label("Cancel download", systemImage: "xmark") }
                    } label: {
                        if compact {
                            progressRing(r!)
                        } else {
                            HStack(spacing: 8) {
                                progressRing(r!)
                                Text(sizeLine(r!)).font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                    }
                    .accessibilityLabel("Downloading")
                }
            }
            .buttonStyle(.glass)
            // White like the buttons around it; only the progress ring uses the accent color (the small icon used
            // to be accent-colored, which read as a green "something's wrong" button next to white ones).
            .foregroundStyle(Color.primary)
            .sheet(isPresented: $choosing) {
                DownloadSheet(item: item, episode: episode, playlist: p)
            }
            .onChange(of: choosing) { _, open in onSheet?(open) }
            .task { dl.loadIfNeeded() }
        }
    }

    private func progressRing(_ r: DownloadRecord) -> some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 3)
            Circle().trim(from: 0, to: r.fraction ?? 0.05)
                .stroke(model.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: r.state == .failed ? "exclamationmark" : r.state == .paused ? "pause.fill" : "arrow.down")
                .font(.system(size: 9, weight: .bold))
        }
        .frame(width: 22, height: 22)
    }
}

/// Original / 1080p / 720p / 480p, with sizes and the space left on this device.
struct DownloadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: VodItem
    let episode: Episode?
    let playlist: Playlist
    @State private var info: JellyfinMediaInfo?
    @State private var loading = true
    @State private var choice: DownloadQuality = .high

    var body: some View {
        @Bindable var dl = model.vod.downloads
        let offered = DownloadRules.offered(originalHeight: info?.height, originalBitrate: info?.bitrate)
        NavigationStack {
            List {
                Section {
                    Text("Watch it without a connection.\(dl.freeBytes.map { " \(ByteText.string($0)) free on this \(vodDeviceName)." } ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(offered, id: \.self) { q in
                        Button { choice = q } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(q.title).font(.body.weight(.semibold))
                                    Text(detail(q)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let size = size(q) {
                                    Text(size).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Image(systemName: choice == q ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(choice == q ? model.accent : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canPlay(q))
                    }
                } footer: {
                    if loading { Text("Asking the server about the file…") }
                }
                #if os(iOS)
                Section {
                    Toggle("Only on Wi-Fi", isOn: $dl.wifiOnly)
                }
                #endif
            }
            .scrollContentBackground(.hidden)
            .background(OrkaBackground())
            .navigationTitle(episode.map { "S\($0.season) E\($0.number) · \($0.title)" } ?? item.name)
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dl.start(item: item, episode: episode, quality: choice, info: info, playlist: playlist)
                    dismiss()
                } label: {
                    Text("Download \(choice == .original ? "original" : choice.shortTitle)\(size(choice).map { " · \($0)" } ?? "")")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(model.accent)
                .disabled(!canPlay(choice))
                .padding(16)
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 460, minHeight: 480)
        #endif
        .task {
            info = try? await model.vod.jellyfin.mediaInfo(playlist, itemId: episode?.id ?? item.itemId)
            loading = false
            let offered = DownloadRules.offered(originalHeight: info?.height, originalBitrate: info?.bitrate)
            if !offered.contains(choice) { choice = offered.first { $0 != .original } ?? .original }
        }
    }

    private var container: String? { info?.container ?? JellyfinClient.untag(episode?.ext ?? item.ext) }

    private var isMP4: Bool {
        let c = container?.lowercased() ?? ""
        return c.contains("mp4") || c.contains("mov") || c.contains("m4v")
    }

    /// The original plays here when it's MP4/MOV, or when AetherEngine is in the app.
    private func canPlay(_ q: DownloadQuality) -> Bool {
        q != .original || isMP4 || VodFormat.ffmpegAvailable
    }

    private func detail(_ q: DownloadQuality) -> String {
        switch q {
        case .original:
            var parts: [String] = []
            if let h = info?.height { parts.append(h >= 2000 ? "4K" : "\(h)p") }
            if let c = container { parts.append(c.split(separator: ",").first.map { $0.uppercased() } ?? c.uppercased()) }
            if !canPlay(.original) { parts.append("can't play here") }
            else if !isMP4 { parts.append("plays with AetherEngine") }
            else { parts.append("best picture") }
            return parts.joined(separator: " · ")
        default:
            let mbps = Double(q.videoBitrate ?? 0) / 1_000_000
            return "Converted by your server · \(mbps == mbps.rounded() ? String(Int(mbps)) : String(format: "%.1f", mbps)) Mbps"
        }
    }

    private func size(_ q: DownloadQuality) -> String? {
        if q == .original { return info?.size.map(ByteText.string) }
        let duration = info?.duration ?? episode?.duration.map { Double($0) }
        guard var bytes = duration.flatMap({ q.estimatedBytes(duration: $0) }) else { return nil }
        if let original = info?.size, original > 0 { bytes = min(bytes, original) }
        return "≈ " + ByteText.string(bytes)
    }
}

// MARK: - Download season

/// The season page's toolbar button: opens the Download season sheet; once every episode is here, a menu
/// to delete them.
struct SeasonDownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: VodItem
    let seasonName: String
    let episodes: [Episode]
    @State private var choosing = false
    @State private var confirmDelete = false

    var body: some View {
        if let p = model.vodSource, p.isJellyfin, !episodes.isEmpty {
            let dl = model.vod.downloads
            let mine = episodes.compactMap { dl.record(playlistId: p.id, itemId: $0.id) }
            let done = mine.filter { $0.state == .done }
            Group {
                if mine.count >= episodes.count {
                    Menu {
                        Text(done.count == mine.count ? "\(seasonName) is downloaded" : "\(done.count) of \(episodes.count) downloaded")
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete \(seasonName) downloads", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: done.count == mine.count ? "checkmark.circle.fill" : "arrow.down.circle.dotted")
                            .foregroundStyle(model.accent)
                    }
                    .accessibilityLabel("\(seasonName) downloads")
                } else {
                    Button { choosing = true } label: {
                        Label(mine.isEmpty ? "Download \(seasonName)" : "Download the rest of \(seasonName)",
                              systemImage: "square.and.arrow.down.on.square")
                    }
                }
            }
            .sheet(isPresented: $choosing) {
                SeasonDownloadSheet(item: item, seasonName: seasonName, episodes: episodes, playlist: p)
            }
            .confirmationDialog("Delete \(seasonName) downloads?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete \(mine.count) episode\(mine.count == 1 ? "" : "s")", role: .destructive) {
                    for r in mine { dl.delete(r.id) }
                }
            } message: {
                Text("They can be downloaded again from your server.")
            }
            .task { dl.loadIfNeeded() }
        }
    }
}

/// Every episode of a season at one size. Episodes already here (or on the way) are skipped; "Only ones not
/// watched" skips watched ones. The downloads run two at a time and keep going with Kroma closed.
struct SeasonDownloadSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: VodItem
    let seasonName: String
    let episodes: [Episode]
    let playlist: Playlist
    @State private var infos: [String: JellyfinMediaInfo]?
    @State private var choice: DownloadQuality = .high
    @State private var unwatchedOnly = false

    var body: some View {
        @Bindable var dl = model.vod.downloads
        let already = Set(episodes.compactMap { dl.record(playlistId: playlist.id, itemId: $0.id)?.itemId })
        let watched = Set(episodes.filter { model.vod.isWatched(item, $0) }.map(\.id))
        let remaining = SeasonDownload.pick(episodes, already: already, watched: [], unwatchedOnly: false)
        let eps = SeasonDownload.pick(episodes, already: already, watched: watched, unwatchedOnly: unwatchedOnly)
        let offered = SeasonDownload.offered(eps.map { infos?[$0.id] })
        NavigationStack {
            List {
                Section {
                    Text("Every episode downloads to this \(vodDeviceName) and plays without a connection.\(already.isEmpty ? "" : " \(already.count) already here or on the way, so they're skipped.")\(dl.freeBytes.map { " \(ByteText.string($0)) free." } ?? "")")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if remaining.contains(where: { watched.contains($0.id) }) {
                    Section {
                        Toggle("Only ones not watched", isOn: $unwatchedOnly)
                    }
                }
                Section {
                    ForEach(offered, id: \.self) { q in
                        Button { choice = q } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(q.title).font(.body.weight(.semibold))
                                    Text(detail(q)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let size = size(q, eps) {
                                    Text(size).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Image(systemName: choice == q ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(choice == q ? model.accent : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canPlay(q, eps))
                    }
                } footer: {
                    if infos == nil { Text("Asking the server about \(remaining.count) episode\(remaining.count == 1 ? "" : "s")…") }
                    else if eps.isEmpty { Text("Nothing left to download in \(seasonName).") }
                }
                #if os(iOS)
                Section {
                    Toggle("Only on Wi-Fi", isOn: $dl.wifiOnly)
                }
                #endif
            }
            .scrollContentBackground(.hidden)
            .background(OrkaBackground())
            .navigationTitle("\(item.name) · \(seasonName)")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dl.startSeason(item: item, episodes: eps, quality: choice, infos: infos ?? [:], playlist: playlist)
                    dismiss()
                } label: {
                    Text("Download \(eps.count) episode\(eps.count == 1 ? "" : "s")\(size(choice, eps).map { " · \($0)" } ?? "")")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(model.accent)
                .disabled(infos == nil || eps.isEmpty || !canPlay(choice, eps))
                .padding(16)
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 460, minHeight: 480)
        #endif
        .task {
            let todo = remaining
            let client = model.vod.jellyfin
            let p = playlist
            var found: [String: JellyfinMediaInfo] = [:]
            // Four questions at a time.
            await withTaskGroup(of: (String, JellyfinMediaInfo?).self) { group in
                var next = 0
                while next < min(4, todo.count) {
                    let id = todo[next].id
                    group.addTask { (id, try? await client.mediaInfo(p, itemId: id)) }
                    next += 1
                }
                for await (id, info) in group {
                    if let info { found[id] = info }
                    if next < todo.count {
                        let nextId = todo[next].id
                        group.addTask { (nextId, try? await client.mediaInfo(p, itemId: nextId)) }
                        next += 1
                    }
                }
            }
            infos = found
            let offered = SeasonDownload.offered(todo.map { found[$0.id] })
            if !offered.contains(choice) { choice = offered.first { $0 != .original } ?? .original }
        }
    }

    /// The originals play here when they're MP4/MOV, or when AetherEngine is in the app.
    private func canPlay(_ q: DownloadQuality, _ eps: [Episode]) -> Bool {
        guard q == .original, !VodFormat.ffmpegAvailable else { return true }
        return eps.allSatisfy { e in
            let c = (infos?[e.id]?.container ?? JellyfinClient.untag(e.ext) ?? "").lowercased()
            return c.contains("mp4") || c.contains("mov") || c.contains("m4v")
        }
    }

    private func detail(_ q: DownloadQuality) -> String {
        switch q {
        case .original: return "The files as they are · best picture"
        default:
            let mbps = Double(q.videoBitrate ?? 0) / 1_000_000
            return "Converted by your server · \(mbps == mbps.rounded() ? String(Int(mbps)) : String(format: "%.1f", mbps)) Mbps"
        }
    }

    private func size(_ q: DownloadQuality, _ eps: [Episode]) -> String? {
        guard let infos, !eps.isEmpty else { return nil }
        let t = SeasonDownload.total(q, episodes: eps, infos: infos)
        guard t.bytes > 0 else { return nil }
        return (t.unknown ? "≥ " : q == .original ? "" : "≈ ") + ByteText.string(t.bytes)
    }
}

// MARK: - Settings > Downloads

struct DownloadsSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var dl = model.vod.downloads
        Section {
            #if os(iOS)
            Toggle("Download only on Wi-Fi", isOn: $dl.wifiOnly)
            #endif
            Toggle("Delete watched episodes", isOn: $dl.deleteWatched)
            Button(role: .destructive) { confirmDelete = true } label: {
                LabeledContent("Delete all downloads", value: dl.records.isEmpty ? "None" : ByteText.string(dl.usedBytes))
            }
            .disabled(dl.records.isEmpty)
        } header: {
            Text("Downloads")
        } footer: {
            Text("Jellyfin movies and episodes you download play without a connection. What you watch offline is sent to the server later.")
        }
        .task { dl.loadIfNeeded() }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { dl.deleteAll() }
        } message: {
            Text("They can be downloaded again from your server.")
        }
    }
}
