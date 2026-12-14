import SwiftUI
import OrkaCore

// The slider at the top of Home. Two looks (Settings > Home > Featured > Style):
// Spotlight (big, behind the "Home" title on iPhone) and Compact (cards with the next one peeking in).

/// Moves the slider along by itself every few seconds; any swipe restarts the wait.
private struct AutoAdvance: ViewModifier {
    @Environment(AppModel.self) private var model
    let ids: [String]
    @Binding var current: String?

    func body(content: Content) -> some View {
        content
            .task(id: "\(current ?? "")|\(ids.joined(separator: ","))|\(model.featured.autoAdvance)") {
                guard model.featured.autoAdvance, ids.count > 1 else { return }
                try? await Task.sleep(for: .seconds(FeaturedSettings.advanceSeconds))
                guard !Task.isCancelled else { return }
                let i = ids.firstIndex(of: current ?? "") ?? 0
                withAnimation(.easeInOut(duration: 0.6)) { current = ids[(i + 1) % ids.count] }
            }
            .onChange(of: ids) { _, new in
                if let c = current, new.contains(c) { return }
                current = new.first
            }
            .onAppear { if current == nil { current = ids.first } }
    }
}

/// Page dots; the current one is a wider accent pill. Tapping a dot jumps to that slide.
struct SliderDots: View {
    @Environment(AppModel.self) private var model
    let ids: [String]
    @Binding var current: String?

    var body: some View {
        if ids.count > 1 {
            HStack(spacing: 6) {
                ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                    let on = id == (current ?? ids.first)
                    Button {
                        withAnimation(.easeInOut(duration: 0.4)) { current = id }
                    } label: {
                        Capsule()
                            .fill(on ? model.accent : Color.white.opacity(0.4))
                            .frame(width: on ? 22 : 7, height: 7)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Slide \(i + 1) of \(ids.count)")
                }
            }
            .animation(.easeInOut(duration: 0.25), value: current)
        }
    }
}

/// What tapping a slide or its Watch button does.
@MainActor
struct FeaturedActions {
    let model: AppModel
    let showGame: (Game) -> Void
    let channelQueue: [Channel]
    /// Opens a movie's or show's page.
    var showVod: (VodItem) -> Void = { _ in }

    func watch(_ item: FeaturedItem) {
        switch item {
        case .game(let g):
            let chs = model.channels(for: g)
            if let first = chs.first { model.play(first, in: chs) } else { showGame(g) }
        case .channel(let c):
            model.play(c, in: channelQueue.isEmpty ? [c] : channelQueue)
        case .vod(let v):
            // Movies the iPhone can play start right away (from where you stopped); shows open their page.
            if v.kind == .movies, v.playsOnApple, let p = model.vodSource,
               let ch = model.vod.channel(for: v, episode: nil, playlist: p) {
                model.playVod([ch], index: 0)
            } else {
                showVod(v)
            }
        }
    }

    func open(_ item: FeaturedItem) {
        switch item {
        case .game(let g): showGame(g)
        case .channel: watch(item)
        case .vod(let v): showVod(v)
        }
    }

    func watchTitle(_ item: FeaturedItem) -> String {
        switch item {
        case .game(let g):
            if model.channels(for: g).isEmpty { return "Game details" }
            if let net = g.networks.first, !net.isEmpty { return "Watch on \(net)" }
            return "Watch"
        case .channel: return "Watch"
        case .vod(let v):
            if v.kind == .series { return "Open show" }
            return v.playsOnApple ? "Play" : "Details"
        }
    }
}

// MARK: Shared pieces

/// The picture behind a slide: soft accent glows plus the team logos or the channel logo.
private struct FeaturedArt: View {
    @Environment(AppModel.self) private var model
    let item: FeaturedItem
    var logoTop: CGFloat
    var big: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(hex: 0x10131F)
            if case .vod(let v) = item {
                // The poster, blurred, fills the slide behind its sharp copy.
                RemoteImage(url: v.poster.flatMap(URL.init(string:)), fill: true) { Color.clear }
                    .blur(radius: 30)
                    .opacity(0.55)
                    .clipped()
            }
            RadialGradient(colors: [model.accent.opacity(0.42), .clear], center: .topLeading, startRadius: 0, endRadius: big ? 420 : 300)
            RadialGradient(colors: [glow.opacity(0.5), .clear], center: UnitPoint(x: 0.8, y: 0.35), startRadius: 0, endRadius: big ? 260 : 180)
            logos
                .padding(.top, logoTop)
                .padding(.trailing, big ? 24 : 16)
        }
    }

    private var glow: Color {
        switch item {
        case .game(let g): return g.state == .live ? Brand.live.opacity(0.7) : model.highlight
        case .channel: return Color(hex: 0x5A78FF)
        case .vod: return Color(hex: 0xB48CFF)
        }
    }

    @ViewBuilder
    private var logos: some View {
        switch item {
        case .game(let g):
            let showScore = model.showScores && g.state != .pre
            HStack(spacing: big ? 14 : 10) {
                TeamLogo(team: g.away.team, size: big ? 60 : 40)
                if showScore {
                    Text("\(g.away.score ?? "0")  \(g.home.score ?? "0")")
                        .font(.system(size: big ? 34 : 24, weight: .heavy))
                        .monospacedDigit()
                } else {
                    Text("vs").font(big ? .headline : .subheadline).foregroundStyle(.secondary)
                }
                TeamLogo(team: g.home.team, size: big ? 60 : 40)
            }
        case .channel(let c):
            ChannelLogo(channel: c, width: big ? 132 : 88, height: big ? 92 : 60)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .vod(let v):
            RemoteImage(url: v.poster.flatMap(URL.init(string:)), fill: true) { Color.white.opacity(0.06) }
                .frame(width: big ? 110 : 72, height: big ? 165 : 108)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        }
    }
}

private struct LiveChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Brand.live.opacity(0.92), in: Capsule())
            .foregroundStyle(.white)
    }
}

private struct PlainChip: View {
    let text: String
    var color: Color = .white
    var body: some View {
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.45), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Status chips, title and subtitle for one slide.
private struct FeaturedText: View {
    @Environment(AppModel.self) private var model
    let item: FeaturedItem
    var big: Bool

    var body: some View {
        VStack(alignment: big ? .center : .leading, spacing: big ? 8 : 6) {
            HStack(spacing: 6) { chips }
            Text(title)
                .font(big ? .title.weight(.heavy) : .headline)
                .multilineTextAlignment(big ? .center : .leading)
                .lineLimit(big ? 2 : 1)
            let sub = big ? ([kindName] + (subtitle.isEmpty ? [] : [subtitle])).joined(separator: " · ") : subtitle
            if !sub.isEmpty {
                Text(sub)
                    .font(big ? .subheadline : .caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            if case .channel(let c) = item, let now = model.nowNext(c).now {
                ProgressBar(value: now.progress(at: Date()))
                    .frame(maxWidth: big ? 220 : .infinity)
                    .padding(.top, 2)
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var chips: some View {
        switch item {
        case .game(let g):
            switch g.state {
            case .live: LiveChip(text: "● LIVE" + (g.detail.isEmpty ? "" : "  \(g.detail)"))
            default: PlainChip(text: startLabel(g.start))
            }
            if g.involves(model.favoriteTeams) {
                PlainChip(text: "★ My team", color: Brand.star)
            }
        case .channel(let c):
            if let now = model.nowNext(c).now {
                LiveChip(text: "● ON NOW")
                Text(timeRange(now))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            } else {
                PlainChip(text: model.groupName(c.categoryId))
            }
        case .vod(let v):
            if !big { PlainChip(text: kindLabel) }
            if let r = v.rating, r > 0 { PlainChip(text: String(format: "★ %.1f", r), color: Brand.star) }
            if let n = model.vod.trendRank[v.id] { PlainChip(text: "#\(n) this week") }
        }
    }

    /// Which kind of slide this is; on the Spotlight it starts the line under the title ("Movies · 2024").
    private var kindName: String {
        switch item {
        case .game: return "Sports"
        case .channel: return "Live TV"
        case .vod(let v): return v.kind == .series ? "Shows" : "Movies"
        }
    }

    private var kindLabel: String {
        switch item {
        case .game: return "SPORTS"
        case .channel: return "LIVE TV"
        case .vod(let v): return v.kind == .series ? "SHOWS" : "MOVIES"
        }
    }

    private var title: String {
        switch item {
        case .game(let g): return g.title
        case .channel(let c): return model.nowNext(c).now?.title ?? c.name
        case .vod(let v): return v.name
        }
    }

    private var subtitle: String {
        switch item {
        case .game(let g):
            var parts = [g.league.label]
            if let net = g.networks.first, !net.isEmpty { parts.append(net) }
            if model.matcher != nil {
                let n = model.channels(for: g).count
                if n > 0 { parts.append(n == 1 ? "1 channel" : "\(n) channels") }
            }
            return parts.joined(separator: " · ")
        case .channel(let c):
            return model.nowNext(c).now == nil ? "" : c.name
        case .vod(let v):
            var parts: [String] = big ? [] : [v.kind == .series ? "Show" : "Movie"]
            if let y = v.year { parts.append(String(y)) }
            if v.kind == .movies && !v.playsOnApple { parts.append("Plays on your TV") }
            return parts.joined(separator: " · ")
        }
    }

    private func timeRange(_ p: Program) -> String {
        p.start.formatted(date: .omitted, time: .shortened) + "–" + p.end.formatted(date: .omitted, time: .shortened)
    }
}

private struct WatchButton: View {
    @Environment(AppModel.self) private var model
    let title: String
    var big: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "play.fill")
                .font((big ? Font.subheadline : Font.footnote).weight(.bold))
                .lineLimit(1)
                .padding(.horizontal, big ? 20 : 14)
                .frame(height: big ? 42 : 34)
                .background(model.accent, in: Capsule())
                .foregroundStyle(.black)
        }
        .buttonStyle(.plain)
    }
}

// MARK: Spotlight

/// Full-width slides whose picture fills the whole slide. On iPhone it runs behind the status bar and
/// the Search/Settings buttons (`topInset` = the space they take; no "Home" title, owner's pick
/// "option 4"); on the Mac it's a rounded card at the top of the page.
struct FeaturedSpotlight: View {
    @Environment(AppModel.self) private var model
    let items: [FeaturedItem]
    let actions: FeaturedActions
    /// Height of the area above the art that the title row uses (0 on the Mac).
    var topInset: CGFloat = 0
    var titleRow: AnyView? = nil
    /// Height below `topInset` (the Mac's card uses the default).
    var artHeight: CGFloat = 360
    @State private var current: String?

    private var cornerRadius: CGFloat { titleRow == nil ? 26 : 0 }
    private var height: CGFloat { topInset + artHeight }

    var body: some View {
        let ids = items.map(\.id)
        ZStack(alignment: .top) {
            if items.isEmpty {
                ZStack {
                    Color(hex: 0x10131F)
                    RadialGradient(colors: [model.accent.opacity(0.35), .clear], center: .topLeading, startRadius: 0, endRadius: 420)
                    ProgressView().padding(.top, topInset)
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(items) { item in
                            page(item)
                                .containerRelativeFrame(.horizontal)
                                .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $current)
                .modifier(AutoAdvance(ids: ids, current: $current))
            }
            if let titleRow { titleRow }
        }
        .frame(height: height)
        .overlay(alignment: .bottom) {
            // Centered under the Watch button; outside the pages so they don't slide along.
            SliderDots(ids: ids, current: $current)
                .padding(.bottom, 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if cornerRadius > 0 {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1)
            }
        }
    }

    private func page(_ item: FeaturedItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            SpotlightArt(item: item, topInset: topInset)
            LinearGradient(
                stops: [
                    .init(color: Brand.background.opacity(0.55), location: 0),
                    .init(color: Brand.background.opacity(0.05), location: 0.28),
                    .init(color: Brand.background.opacity(0.35), location: 0.55),
                    .init(color: Brand.background.opacity(0.92), location: 0.84),
                    .init(color: Brand.background, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .contentShape(Rectangle())
            .onTapGesture { actions.open(item) }
            // Centered, like the Apple TV app (Alex's mockup "Spotlight Concept AFA").
            VStack(spacing: 12) {
                FeaturedText(item: item, big: true)
                WatchButton(title: actions.watchTitle(item), big: true) { actions.watch(item) }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.bottom, items.count > 1 ? 44 : 20)
        }
    }

}

/// What fills a whole Spotlight slide: the movie's or show's wide picture (else its poster), the two
/// teams' colors with big logos, or the channel's logo on a color glow.
private struct SpotlightArt: View {
    @Environment(AppModel.self) private var model
    let item: FeaturedItem
    var topInset: CGFloat

    var body: some View {
        ZStack {
            Color(hex: 0x10131F)
            switch item {
            case .vod(let v): vodArt(v)
            case .game(let g): gameArt(g)
            case .channel(let c): channelArt(c)
            }
        }
        .clipped()
    }

    @ViewBuilder
    private func vodArt(_ v: VodItem) -> some View {
        let wide = model.vod.backdrops[v.id]
        let poster = v.poster.flatMap(URL.init(string:))
        // Color.clear sets the size; the picture overlays it, so a filled picture can't widen the page.
        Color.clear.overlay {
            if let wide, !wide.isEmpty {
                RemoteImage(url: URL(string: wide), fill: true) {
                    RemoteImage(url: poster, fill: true) { Color.clear }.blur(radius: 24)
                }
            } else {
                // Until the wide picture is known (or when there's none) the poster fills the slide,
                // softened while we wait.
                RemoteImage(url: poster, fill: true) { Color.clear }
                    .blur(radius: wide == nil ? 24 : 0)
            }
        }
        .clipped()
        .task(id: v.id) { model.vod.loadBackdrop(v, playlist: model.vodSource) }
    }

    private func gameArt(_ g: Game) -> some View {
        let away = teamColor(g.away.team, fallback: model.accent)
        let home = teamColor(g.home.team, fallback: model.highlight)
        return GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let logo = min(w * 0.6, h * 0.62)
            ZStack {
                LinearGradient(stops: [.init(color: away, location: 0), .init(color: away, location: 0.496),
                                       .init(color: home, location: 0.504), .init(color: home, location: 1)],
                               startPoint: UnitPoint(x: 0, y: 0.25), endPoint: UnitPoint(x: 1, y: 0.75))
                TeamLogo(team: g.away.team, size: logo)
                    .opacity(0.4)
                    .position(x: logo * 0.38, y: topInset + (h - topInset) * 0.4)
                TeamLogo(team: g.home.team, size: logo)
                    .opacity(0.4)
                    .position(x: w - logo * 0.38, y: topInset + (h - topInset) * 0.4)
            }
        }
    }

    private func channelArt(_ c: Channel) -> some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack {
                Color(hex: 0x141A33)
                RadialGradient(colors: [Color(hex: 0x5A78FF).opacity(0.75), .clear],
                               center: UnitPoint(x: 0.6, y: 0.4), startRadius: 0, endRadius: 320)
                RadialGradient(colors: [model.accent.opacity(0.35), .clear],
                               center: UnitPoint(x: 0.1, y: 0.1), startRadius: 0, endRadius: 260)
                ChannelLogo(channel: c, width: 200, height: 140)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.2)))
                    .position(x: geo.size.width / 2, y: topInset + (h - topInset) * 0.36)
            }
        }
    }

    private func teamColor(_ t: Team, fallback: Color) -> Color {
        guard let hex = t.color, let v = UInt32(hex, radix: 16) else { return fallback.opacity(0.55) }
        return Color(hex: v)
    }
}

// MARK: Compact

/// Smaller cards in a row, the next one peeking in from the right.
struct FeaturedCompact: View {
    @Environment(AppModel.self) private var model
    let items: [FeaturedItem]
    let actions: FeaturedActions
    @State private var current: String?

    var body: some View {
        let ids = items.map(\.id)
        let index = (ids.firstIndex(of: current ?? "") ?? 0) + 1
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Featured · \(model.featuredKindsTitle)")
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Spacer()
                if ids.count > 1 {
                    Text("\(index) of \(ids.count)").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if items.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading scores…").foregroundStyle(.secondary)
                }
                .frame(height: 188)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(items) { item in
                            card(item)
                                .containerRelativeFrame(.horizontal) { w, _ in
                                    ids.count > 1 ? min(w * 0.84, 420) : w
                                }
                                .id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .scrollPosition(id: $current, anchor: .leading)
                .modifier(AutoAdvance(ids: ids, current: $current))
                SliderDots(ids: ids, current: $current)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func card(_ item: FeaturedItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            FeaturedArt(item: item, logoTop: 14, big: false)
            LinearGradient(colors: [Brand.background.opacity(0.85), Brand.background.opacity(0.35)], startPoint: .leading, endPoint: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { actions.open(item) }
            HStack(alignment: .bottom, spacing: 10) {
                FeaturedText(item: item, big: false)
                Spacer(minLength: 0)
                Button {
                    actions.watch(item)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 40, height: 40)
                        .background(model.accent, in: Circle())
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actions.watchTitle(item))
            }
            .padding(14)
        }
        .frame(height: 188)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1))
    }
}

/// Asks the guide for the Live TV candidates, so "on now" is known (lazy, max 4 at once in AppModel).
struct FeaturedGuideLoader: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let pool = model.featured.enabled && model.featuredKindsInUse.contains(.live) ? model.featuredChannelPool() : []
        content.task(id: pool.map(\.id).joined(separator: ",")) {
            await withTaskGroup(of: Void.self) { group in
                for ch in pool {
                    group.addTask { await model.ensureEpg(ch) }
                }
            }
        }
    }
}
