import SwiftUI
import OrkaCore

// A show's page, laid out like Wholphin (Alex, Dec 2026; same as the Android TV app's ShowPage.kt): the
// backdrop fills the top, the show's title art (or name), facts, summary and buttons sit over it, then
// Seasons, Cast & Crew and More like this. Opening a season shows its page: season tabs on top, the chosen
// episode's details, a row of wide episode pictures (tap one to choose it, tap again to play), and that
// episode's buttons. iPhone, iPad and Mac share it; "wide" (iPad, Mac) puts the text beside the art.

func dotLine(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  •  ")
}

func shortMinutes(_ seconds: Int?) -> String? {
    guard let s = seconds, s > 0 else { return nil }
    let m = s / 60
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

/// The title's logo art when the server has one, else its name in large type.
struct TitleArt: View {
    let logo: String?
    let name: String
    let height: CGFloat
    /// False while it isn't known yet whether there is title art (then nothing shows, rather than a name that is swapped).
    var settled = true
    /// The art that arrived, or the one the name stands in for because it is broken or slow.
    @State private var arrived: String?
    @State private var missing: String?

    var body: some View {
        if let logo, let url = URL(string: logo) {
            let ready = arrived == logo || ImageLoader.shared.cached(url) != nil
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: url) { Color.clear }
                    // A fixed height, so nothing moves when the art arrives.
                    .frame(maxWidth: height * 3.6, minHeight: height, maxHeight: height, alignment: .bottomLeading)
                    .opacity(ready ? 1 : 0)
                if missing == logo, !ready { nameText }
            }
            .animation(.easeOut(duration: 0.25), value: ready)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .task(id: logo) {
                let slow = Task {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { missing = logo }
                }
                let image = await ImageLoader.shared.load(url)
                slow.cancel()
                if image != nil { arrived = logo } else { missing = logo }
            }
        } else if settled {
            nameText.transition(.opacity)
        }
    }

    private var nameText: some View {
        Text(name)
            .font(.system(size: height > 70 ? 34 : 24, weight: .bold))
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .shadow(color: .black.opacity(0.5), radius: 6)
    }
}

/// A round glass icon button (Shuffle, Watched, Favorite...).
private struct RoundIconButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct SeasonRoute: Hashable, Identifiable {
    let number: Int
    var id: Int { number }
}

// MARK: - Show page

struct ShowPageView: View {
    let item: VodItem
    @Environment(AppModel.self) private var model
    /// The show's own details, which arrive before its episodes.
    @State private var details: SeriesInfo?
    /// Everything, episodes included.
    @State private var series: SeriesInfo?
    @State private var backdrop: String?
    @State private var settled = false
    @State private var error: String?
    @State private var similar: [VodItem] = []
    @State private var openSeason: SeasonRoute?

    private var jellyfin: Playlist? { model.vodSource.flatMap { $0.isJellyfin ? $0 : nil } }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 700
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    hero(wide: wide, size: geo.size, top: geo.safeAreaInsets.top)
                    if let s = series {
                        seasonsRow(s, wide: wide)
                        if let people = s.people, !people.isEmpty { CastRow(people: people, wide: wide) }
                        if !similar.isEmpty { VodShelf(title: "More like this", items: similar, seeAll: nil) }
                    } else if let error {
                        Text(error).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    } else {
                        LateSpinner().frame(maxWidth: .infinity).padding(.top, 20)
                    }
                }
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .artBehindTopBar()
        }
        .miniPlayerInset()
        .background(OrkaBackground())
        .hiddenNavigationTitle(item.name)
        .navigationDestination(item: $openSeason) { route in
            if let s = series {
                SeasonPageView(item: item, info: s, start: route.number)
            }
        }
        .task(id: item.id) {
            await load()
        }
    }

    private func load() async {
        guard let p = model.vodSource else { return }
        // Seen before: at once, then refreshed in place.
        if let saved = model.vod.savedSeries(item) {
            details = saved
            series = saved
            if p.isJellyfin { backdrop = saved.backdrop; settled = true }
        }
        do {
            let info = try await model.vod.seriesInfo(item, playlist: p) { early in
                withAnimation(.easeOut(duration: 0.25)) {
                    details = early
                    backdrop = early.backdrop
                    settled = true
                }
            }
            withAnimation(.easeOut(duration: 0.25)) {
                details = info
                series = info
            }
            let picture = await model.vod.pageBackdrop(item, current: info.backdrop, tmdbId: info.tmdbId,
                                                       date: info.releaseDate, playlist: p)
            withAnimation(.easeOut(duration: 0.25)) {
                backdrop = picture
                series?.backdrop = picture // the season page uses it too
                settled = true
            }
        } catch {
            settled = true
            self.error = "Couldn't load the episodes: \(VodModel.friendly(error))"
        }
        similar = await model.vod.similar(item, playlist: p)
    }

    // MARK: Top: art, facts, summary, buttons

    private func hero(wide: Bool, size: CGSize, top: CGFloat) -> some View {
        TitleHero(backdrop: backdrop ?? item.backdrop, poster: item.poster, logo: details?.logo ?? item.logo,
                  name: details?.name ?? item.name, settled: settled, known: details != nil || settled, wide: wide, size: size, top: top) {
            if details != nil || settled { headerText(wide: wide) }
        }
    }

    @ViewBuilder
    private func headerText(wide: Bool) -> some View {
        let s = details
        VStack(alignment: .leading, spacing: 6) {
            let facts = dotLine([
                s?.years ?? item.year.map { String($0) },
                s?.runtimeMinutes.map { "\($0)m" },
                s?.officialRating,
                (s?.rating ?? item.rating).map { "★ " + String(format: "%.1f", $0) },
            ])
            if !facts.isEmpty { Text(facts).font(.subheadline.weight(.semibold)) }
            if let studio = s?.studio { Text(studio).font(.subheadline) }
            if let genre = s?.genre { Text(genre).font(.footnote).foregroundStyle(.secondary) }
            if let plot = s?.plot {
                Text(plot)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(wide ? 3 : 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if let full = series { buttons(full).padding(.top, 10) }
        }
    }

    @ViewBuilder
    private func buttons(_ s: SeriesInfo) -> some View {
        let all = s.seasons.flatMap { s.episodes[$0] ?? [] }.filter(\.playsOnApple)
        let target = playTarget(s)
        HStack(spacing: 10) {
            if let target {
                Button {
                    if target.resumes { model.resumeVod(item, episode: target.0) } else { play(target.0, in: s, fromStart: false) }
                } label: {
                    Label(target.1, systemImage: "play.fill")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                }
                .layoutPriority(1)
                .buttonStyle(.glassProminent)
                .tint(model.accent)
            }
            if all.count > 1 {
                RoundIconButton(systemImage: "shuffle", label: "Shuffle") { shuffle(all) }
            }
            if let p = jellyfin {
                let watched = !all.isEmpty && all.allSatisfy { model.vod.isWatched(item, $0) }
                RoundIconButton(systemImage: watched ? "checkmark" : "eye", label: watched ? "Watched" : "Mark watched",
                                tint: watched ? model.highlight : .primary) {
                    model.vod.setShowWatched(item, info: s, watched: !watched, playlist: p)
                }
                let fav = model.vod.isFavorite(item, playlistId: p.id)
                RoundIconButton(systemImage: fav ? "heart.fill" : "heart", label: fav ? "Remove from favorites" : "Add to favorites",
                                tint: fav ? Brand.live : .primary) {
                    model.vod.toggleFavorite(item, playlist: p)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// Resume where you were, else the first episode not watched yet, else the first.
    private func playTarget(_ s: SeriesInfo) -> (Episode, String, resumes: Bool)? {
        if let last = model.vod.lastEpisode(of: item), let ep = last.episode,
           s.episodes[ep.season]?.contains(where: { $0.id == ep.id }) == true, ep.playsOnApple {
            return (ep, "\(last.finished ? "Watch again" : "Resume") S\(ep.season) E\(ep.number)", !last.finished)
        }
        let regular = s.seasons.filter { $0 != 0 }
        let order = (regular.isEmpty ? s.seasons : regular).flatMap { s.episodes[$0] ?? [] }.filter(\.playsOnApple)
        guard let ep = order.first(where: { !model.vod.isWatched(item, $0) }) ?? order.first else { return nil }
        let isFirst = ep.id == order.first?.id
        return (ep, isFirst ? "Play" : "Play S\(ep.season) E\(ep.number)", false)
    }

    private func play(_ ep: Episode, in s: SeriesInfo, fromStart: Bool) {
        guard let p = model.vodSource else { return }
        let list = (s.episodes[ep.season] ?? []).filter(\.playsOnApple)
        let channels = list.compactMap { model.vod.channel(for: item, episode: $0, playlist: p) }
        guard let i = list.firstIndex(where: { $0.id == ep.id }) else { return }
        model.playVod(channels, index: i, fromStart: fromStart)
    }

    /// Every episode of every season, in random order, as one queue; the first starts from the beginning. The order is
    /// remembered, so Continue watching goes on with it.
    private func shuffle(_ episodes: [Episode]) {
        guard let p = model.vodSource else { return }
        let order = model.vod.startShuffle(item, episodes: episodes, playlist: p)
        let channels = order.compactMap { model.vod.channel(for: item, episode: $0, playlist: p) }
        guard !channels.isEmpty else { return }
        model.playVod(channels, index: 0, fromStart: true, shuffled: true)
    }

    // MARK: Rows

    private func seasonsRow(_ s: SeriesInfo, wide: Bool) -> some View {
        let w: CGFloat = wide ? 150 : 118
        return VStack(alignment: .leading, spacing: 10) {
            Text(s.seasons.count == 1 ? "Season" : "Seasons (\(s.seasons.count))")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, wide ? 32 : 16)
            if s.seasons.isEmpty {
                Text("Your provider didn't list any episodes for this show.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, wide ? 32 : 16)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(s.seasons, id: \.self) { n in
                        Button { openSeason = SeasonRoute(number: n) } label: { seasonPoster(s, n, width: w) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, wide ? 32 : 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func seasonPoster(_ s: SeriesInfo, _ n: Int, width: CGFloat) -> some View {
        let eps = s.episodes[n] ?? []
        let left: Int? = jellyfin == nil ? nil : eps.filter { !model.vod.isWatched(item, $0) }.count
        let url = (s.seasonInfo?[n]?.poster ?? s.poster ?? item.poster).flatMap(URL.init(string:))
        return VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: url, fill: true) {
                ZStack {
                    Color.white.opacity(0.06)
                    Text(s.seasonName(n)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .frame(width: width, height: width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if let left {
                    if left == 0 && !eps.isEmpty {
                        WatchedCheck().padding(6)
                    } else if left > 0 {
                        CountBadge(text: "\(left)").padding(6)
                    }
                }
            }
            Text(s.seasonName(n)).font(.caption.weight(.medium)).lineLimit(1).frame(width: width, alignment: .leading)
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }
}

private struct WatchedCheck: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: 22, height: 22)
            .background(model.accent, in: Circle())
            .accessibilityLabel("Watched")
    }
}

private struct CountBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

// MARK: - Season page

struct SeasonPageView: View {
    let item: VodItem
    let info: SeriesInfo
    let start: Int
    @Environment(AppModel.self) private var model
    @State private var season: Int?
    @State private var selected: String?

    private var jellyfin: Playlist? { model.vodSource.flatMap { $0.isJellyfin ? $0 : nil } }

    var body: some View {
        let current = season ?? start
        let eps = info.episodes[current] ?? []
        let ep = eps.first(where: { $0.id == selected }) ?? eps.first
        GeometryReader { geo in
            let wide = geo.size.width > 700
            let pad: CGFloat = wide ? 32 : 16
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tabs(current, pad: pad)
                    TitleArt(logo: info.logo, name: info.name, height: wide ? 64 : 48)
                        .padding(.horizontal, pad)
                    if wide {
                        if let ep {
                            details(ep, wide: wide)
                                .padding(.horizontal, pad)
                                .frame(maxWidth: 700, alignment: .leading)
                        }
                        strip(eps, selectedId: ep?.id, wide: wide, pad: pad)
                        if let ep { buttons(ep, in: eps).padding(.horizontal, pad) }
                    } else {
                        // iPhone: one row per episode, top to bottom; tap a row to play it.
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(eps) { e in episodeRow(e, in: eps) }
                        }
                        .padding(.horizontal, pad)
                        .padding(.top, 4)
                    }
                }
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .background(alignment: .top) { backdrop(height: max(360, geo.size.height * 0.7)) }
        }
        .miniPlayerInset()
        .background(OrkaBackground())
        .navigationTitle(info.seasonName(current))
        .inlineNavigationTitle()
        .toolbar {
            if jellyfin != nil {
                ToolbarItem(placement: .primaryAction) {
                    SeasonDownloadButton(item: item, seasonName: info.seasonName(current), episodes: eps.filter(\.playsOnApple))
                }
            }
        }
        .onAppear { if selected == nil { selected = startEpisode(eps)?.id } }
    }

    private func backdrop(height: CGFloat) -> some View {
        BackdropImage(address: info.backdrop ?? item.poster) { Color.clear }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .clipped()
            .blur(radius: info.backdrop == nil ? 30 : 0)
            .overlay(LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom))
            .opacity(0.85)
            .ignoresSafeArea()
    }

    /// The episode to resume in this season, else the first one not watched, else the first.
    private func startEpisode(_ eps: [Episode]) -> Episode? {
        if let last = model.vod.lastEpisode(of: item)?.episode, let hit = eps.first(where: { $0.id == last.id }) { return hit }
        return eps.first(where: { !model.vod.isWatched(item, $0) }) ?? eps.first
    }

    private func tabs(_ current: Int, pad: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(info.seasons, id: \.self) { n in
                        Button {
                            season = n
                            selected = startEpisode(info.episodes[n] ?? [])?.id
                        } label: {
                            VStack(spacing: 5) {
                                Text(info.seasonName(n))
                                    .font(.subheadline.weight(n == current ? .semibold : .regular))
                                    .foregroundStyle(n == current ? Color.primary : Color.secondary)
                                Capsule()
                                    .fill(n == current ? model.accent : .clear)
                                    .frame(width: 26, height: 3)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(n)
                    }
                }
                .padding(.horizontal, pad - 10)
            }
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(current, anchor: .center) }
        }
    }

    @ViewBuilder
    private func details(_ ep: Episode, wide: Bool) -> some View {
        let r = model.vod.resumes[VodModel.streamId(item, ep)]
        let leftSec: Int? = ep.duration.map { (d: Int) -> Int in
            if let r, !r.finished { return max(0, d - Int(r.position)) }
            return d
        }
        let ends: String? = leftSec.flatMap { $0 > 0 ? $0 : nil }.map {
            "Ends at " + Date().addingTimeInterval(Double($0)).formatted(date: .omitted, time: .shortened)
        }
        let left: String? = (r != nil && r?.finished == false) ? shortMinutes(leftSec).map { "\($0) left" } : nil
        VStack(alignment: .leading, spacing: 6) {
            Text(ep.title).font(wide ? .title2.weight(.semibold) : .title3.weight(.semibold)).lineLimit(2)
            Text(dotLine([ep.season == 0 ? "Special \(ep.number)" : "S\(ep.season) E\(ep.number)", ep.airDate,
                          shortMinutes(ep.duration), left, ends]))
                .font(.footnote.weight(.semibold))
            let chips = (ep.videoTags ?? []) + [ep.audio, ep.subtitle].compactMap { $0 }
            if !chips.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(chips.enumerated()), id: \.offset) { i, c in
                            let icon: String? = c == ep.audio ? "speaker.wave.2.fill" : (c == ep.subtitle ? "captions.bubble.fill" : nil)
                            HStack(spacing: 4) {
                                if let icon { Image(systemName: icon).font(.system(size: 9)) }
                                Text(c)
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .id(i)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if !ep.playsOnApple {
                Text("This episode's file type (\((ep.ext ?? "?").uppercased())) can't play on \(vodDeviceName) yet. It plays on your Android TV.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let plot = ep.plot {
                Text(plot).font(.callout).foregroundStyle(.primary.opacity(0.9)).lineLimit(wide ? 3 : 5)
            }
        }
    }

    private func strip(_ eps: [Episode], selectedId: String?, wide: Bool, pad: CGFloat) -> some View {
        let w: CGFloat = wide ? 280 : 220
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(eps) { ep in
                        Button {
                            if selectedId == ep.id { play(ep, in: eps, fromStart: false) } else { selected = ep.id }
                        } label: {
                            episodeCard(ep, width: w, selected: selectedId == ep.id)
                        }
                        .buttonStyle(.plain)
                        .id(ep.id)
                        .contextMenu { menu(ep, in: eps) }
                    }
                }
                .padding(.horizontal, pad)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .onAppear { if let selectedId { proxy.scrollTo(selectedId, anchor: .leading) } }
            .onChange(of: season) { if let id = selected { proxy.scrollTo(id, anchor: .leading) } }
        }
    }

    /// iPhone row: picture, number and title, date and length, summary. Touch and hold for more.
    private func episodeRow(_ ep: Episode, in eps: [Episode]) -> some View {
        let r = model.vod.resumes[VodModel.streamId(item, ep)]
        let left: String? = (r != nil && r?.finished == false)
            ? shortMinutes(ep.duration.map { max(0, $0 - Int(r!.position)) }).map { "\($0) left" } : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    play(ep, in: eps, fromStart: false)
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        episodeCard(ep, width: 148, selected: false)
                            .overlay {
                                if ep.playsOnApple {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(.black.opacity(0.5), in: Circle())
                                }
                            }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ep.season == 0 ? "Special \(ep.number)" : "Episode \(ep.number)")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(ep.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            let meta = dotLine([ep.airDate, shortMinutes(ep.duration), left])
                            if !meta.isEmpty {
                                Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!ep.playsOnApple)
                if jellyfin != nil, ep.playsOnApple { DownloadButton(item: item, episode: ep, compact: true) }
            }
            if let plot = ep.plot {
                Text(plot).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
            if !ep.playsOnApple {
                Text("This file type (\((ep.ext ?? "?").uppercased())) can't play on \(vodDeviceName) yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu { menu(ep, in: eps) }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func episodeCard(_ ep: Episode, width: CGFloat, selected isSelected: Bool) -> some View {
        let r = model.vod.resumes[VodModel.streamId(item, ep)]
        let watched = r?.finished ?? false
        let downloaded = jellyfin.map { model.vod.downloads.record(playlistId: $0.id, itemId: ep.id)?.state == .done } ?? false
        return RemoteImage(url: (ep.image ?? info.backdrop ?? item.poster).flatMap(URL.init(string:)), fill: true) {
            ZStack {
                Color.white.opacity(0.06)
                Text(ep.season == 0 ? "Special \(ep.number)" : "Episode \(ep.number)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipped()
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 5) {
                if downloaded { CountBadge(text: "↓") }
                if let p = jellyfin, model.vod.isFavorite(ep, playlistId: p.id) {
                    Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Brand.live)
                        .padding(4).background(.black.opacity(0.55), in: Circle())
                }
                if watched { WatchedCheck() }
                CountBadge(text: "E\(ep.number)")
            }
            .padding(6)
        }
        .overlay(alignment: .bottom) {
            if let r, !r.finished { ProgressBar(value: r.fraction).padding(.horizontal, 8).padding(.bottom, 8) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? model.accent : .white.opacity(0.12), lineWidth: isSelected ? 3 : 1)
        )
        .opacity(ep.playsOnApple ? 1 : 0.5)
        .frame(width: width, height: width * 9 / 16)
        .contentShape(Rectangle())
        .accessibilityLabel("Episode \(ep.number), \(ep.title)")
    }

    @ViewBuilder
    private func menu(_ ep: Episode, in eps: [Episode]) -> some View {
        if ep.playsOnApple {
            Button { play(ep, in: eps, fromStart: true) } label: { Label("Play from the start", systemImage: "arrow.counterclockwise") }
        }
        if let p = jellyfin {
            let fav = model.vod.isFavorite(ep, playlistId: p.id)
            Button { model.vod.toggleFavorite(ep, playlist: p) } label: {
                Label(fav ? "Remove from favorites" : "Add to favorites", systemImage: fav ? "heart.slash" : "heart")
            }
            let watched = model.vod.isWatched(item, ep)
            Button { model.vod.setWatched(item, episode: ep, watched: !watched, playlist: p) } label: {
                Label(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "eye.slash" : "eye")
            }
        }
    }

    @ViewBuilder
    private func buttons(_ ep: Episode, in eps: [Episode]) -> some View {
        let r = model.vod.resumes[VodModel.streamId(item, ep)]
        let canResume = r.map { !$0.finished && $0.position > 10 } ?? false
        HStack(spacing: 10) {
            Button {
                play(ep, in: eps, fromStart: false)
            } label: {
                Label(canResume ? "Resume" : "Play", systemImage: "play.fill")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(model.accent)
            .disabled(!ep.playsOnApple)
            .layoutPriority(1)
            if canResume {
                RoundIconButton(systemImage: "arrow.counterclockwise", label: "Start over") { play(ep, in: eps, fromStart: true) }
            }
            if let p = jellyfin {
                let watched = model.vod.isWatched(item, ep)
                RoundIconButton(systemImage: watched ? "checkmark" : "eye", label: watched ? "Watched" : "Mark watched",
                                tint: watched ? model.highlight : .primary) {
                    model.vod.setWatched(item, episode: ep, watched: !watched, playlist: p)
                }
                let fav = model.vod.isFavorite(ep, playlistId: p.id)
                RoundIconButton(systemImage: fav ? "heart.fill" : "heart", label: fav ? "Remove from favorites" : "Favorite this episode",
                                tint: fav ? Brand.live : .primary) {
                    model.vod.toggleFavorite(ep, playlist: p)
                }
                if ep.playsOnApple { DownloadButton(item: item, episode: ep, compact: true) }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func play(_ ep: Episode, in eps: [Episode], fromStart: Bool) {
        guard ep.playsOnApple, let p = model.vodSource else { return }
        let list = eps.filter(\.playsOnApple)
        let channels = list.compactMap { model.vod.channel(for: item, episode: $0, playlist: p) }
        guard let i = list.firstIndex(where: { $0.id == ep.id }) else { return }
        model.playVod(channels, index: i, fromStart: fromStart)
    }
}
