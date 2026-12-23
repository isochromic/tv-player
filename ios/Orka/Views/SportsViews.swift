import SwiftUI
import OrkaCore

struct SportsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// iPhone shows Live now and the leagues in two columns to shorten the page (Alex, Dec 2026); My teams stays
    /// full width. One column at the accessibility text sizes, where half a screen is too narrow.
    private var twoColumns: Bool {
        #if os(iOS)
        !Device.isPad && !typeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if twoColumns {
                            // Not lazy, so a jump to a league lands exactly on it (the grids inside still are lazy).
                            VStack(alignment: .leading, spacing: 24) { content(proxy) }
                        } else {
                            LazyVStack(alignment: .leading, spacing: 24) { content(proxy) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .miniPlayerInset()
                .background(OrkaBackground())
                .tabTitle("Sports")
                .refreshable { await model.refreshSports() }
                .navigationDestination(for: Game.self) { GameDetailView(game: $0) }
                .searchButton {
                    Button {
                        model.setShowScores(!model.showScores)
                    } label: {
                        Image(systemName: model.showScores ? "eye" : "eye.slash")
                    }
                    .accessibilityLabel(model.showScores ? "Hide scores" : "Show scores")
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ proxy: ScrollViewProxy) -> some View {
        if let updated = model.sportsUpdated {
            Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                .font(.footnote).foregroundStyle(.secondary)
        }
        myTeams
        let live = model.liveGames()
        if !live.isEmpty { section("Live now", live, showLeague: true) }
        let leagues = League.allCases.filter { !(model.games[$0] ?? []).isEmpty }
        if showsLeagueButtons, leagues.count > 1 { leagueButtons(leagues, proxy) }
        ForEach(leagues, id: \.self) { league in
            section(league.label, model.sorted(model.games[league] ?? []), showLeague: false)
                // The buttons scroll to this invisible mark, so the title lands 10pt under the top bar, not against it.
                .background(alignment: .top) {
                    Color.clear.frame(height: 10)
                        .id("jump-\(league.rawValue)")
                        .alignmentGuide(.top) { $0.height }
                }
        }
        if model.games.isEmpty {
            if model.sportsLoading {
                HStack(spacing: 10) { ProgressView(); Text("Loading games…").foregroundStyle(.secondary) }
            } else if let error = model.sportsError {
                VStack(spacing: 12) {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try again") { Task { await model.refreshSports() } }
                        .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Logo buttons after Live now that jump down to a league's section (Alex, Dec 2026). iPhone only. They scroll
    /// away with the page.
    private var showsLeagueButtons: Bool {
        #if os(iOS)
        !Device.isPad
        #else
        false
        #endif
    }

    private func leagueButtons(_ leagues: [League], _ proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 10) {
            // Ids are text here, so they can't be mistaken for the sections' ids.
            ForEach(leagues, id: \.rawValue) { league in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                        proxy.scrollTo("jump-\(league.rawValue)", anchor: .top)
                    }
                } label: {
                    VStack(spacing: 6) {
                        LeagueLogo(league: league).frame(width: 44, height: 34)
                        Text(league.label)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 76)
                    .glassCard(cornerRadius: 20, interactive: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to \(league.label) games")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    @ViewBuilder
    private var myTeams: some View {
        let mine = model.myGames()
        VStack(alignment: .leading, spacing: 12) {
            Text("My teams").font(.title3.bold())
            if model.favoriteTeams.isEmpty {
                Button {
                    model.showSettings = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Add your teams").font(.headline)
                        Text("Pick favorites in Settings to see their games here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard(cornerRadius: 20, interactive: true)
                }
                .buttonStyle(.plain)
            } else if mine.isEmpty {
                Text("Your teams have no games today or coming up.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(mine) { game in
                    NavigationLink(value: game) { GameCard(game: game) }.buttonStyle(.plain)
                }
            }
        }
    }

    /// `showLeague`: whether half-width cards name the league (full-width cards always do).
    private func section(_ title: String, _ games: [Game], showLeague: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            if twoColumns {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                    ForEach(games) { game in
                        NavigationLink(value: game) { GameCard(game: game, compact: true, showLeague: showLeague) }
                            .buttonStyle(.plain)
                    }
                }
            } else {
                ForEach(games) { game in
                    NavigationLink(value: game) { GameCard(game: game) }.buttonStyle(.plain)
                }
            }
        }
    }
}

/// ESPN's logo of a league. It has none for college football, so the NCAA's comes with the app.
private struct LeagueLogo: View {
    let league: League

    var body: some View {
        if league == .ncaaf {
            Image("league_ncaa").resizable().aspectRatio(contentMode: .fit)
        } else {
            RemoteImage(url: URL(string: "https://a.espncdn.com/i/teamlogos/leagues/500/\(league.rawValue.lowercased()).png")) {
                Color.clear
            }
        }
    }
}

/// One game with the channels that carry it.
struct GameDetailView: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        let g = model.currentGame(game)
        let showScore = model.showScores && g.state != .pre
        let matches = model.channels(for: g)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(g.league.label).font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        StatusLabel(game: g)
                    }
                    TeamLine(team: g.away, game: g, showScore: showScore, big: true)
                    TeamLine(team: g.home, game: g, showScore: showScore, big: true)
                    if !g.networks.isEmpty {
                        Text("Broadcast: " + g.networks.joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard(cornerRadius: 26)

                Button {
                    model.setShowScores(!model.showScores)
                } label: {
                    Label(model.showScores ? "Hide scores" : "Show scores", systemImage: model.showScores ? "eye.slash" : "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Watch on").font(.title3.bold())
                    if model.matcher == nil {
                        HStack(spacing: 10) { ProgressView(); Text("Finding channels…").foregroundStyle(.secondary) }
                    } else if matches.isEmpty {
                        Text("Kroma couldn't find a channel carrying this game. Try searching your channels:")
                            .font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            searchButton(g.away.team.nickname)
                            searchButton(g.home.team.nickname)
                            if let n = g.networks.first { searchButton(n) }
                        }
                    } else {
                        Text("Best matches from your playlist").font(.footnote).foregroundStyle(.secondary)
                        ForEach(matches) { ch in
                            ChannelRow(channel: ch, queue: matches)
                        }
                    }
                }
            }
            .padding(16)
        }
        .miniPlayerInset()
        .background(OrkaBackground())
        .navigationTitle(g.title)
        .inlineNavigationTitle()
        .refreshable { await model.refreshSports() }
    }

    private func searchButton(_ text: String) -> some View {
        #if os(iOS)
        // Search opens inside the Sports tab (it isn't a tab of its own on iPhone).
        NavigationLink(value: SearchRoute()) { Text(text) }
            .simultaneousGesture(TapGesture().onEnded { model.searchQuery = text })
            .buttonStyle(.glass)
            .lineLimit(1)
        #else
        Button(text) {
            model.searchQuery = text
            model.tab = .search
        }
        .buttonStyle(.glass)
        .lineLimit(1)
        #endif
    }
}
