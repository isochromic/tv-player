import SwiftUI
import OrkaCore

struct SportsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if let updated = model.sportsUpdated {
                        Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    myTeams
                    let live = model.liveGames()
                    if !live.isEmpty { section("Live now", live, showLeague: true) }
                    ForEach(League.allCases, id: \.self) { league in
                        let list = model.games[league] ?? []
                        if !list.isEmpty { section(league.label, model.sorted(list), showLeague: false) }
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
