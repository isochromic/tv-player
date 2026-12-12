import SwiftUI
import OrkaCore

struct FavoritesView: View {
    var body: some View {
        NavigationStack { FavoritesList() }
    }
}

/// The favorites list itself (Home's "See all" pushes it on iPhone, where Favorites has no tab).
struct FavoritesList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
            ScrollView {
                if model.favorites.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "star").font(.largeTitle).foregroundStyle(.secondary)
                        Text("No favorites yet").font(.headline)
                        Text("Touch and hold any channel, then choose Add to Favorites.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.top, 80)
                    .padding(.horizontal, 32)
                    .frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(model.favorites) { channel in
                            ChannelRow(channel: channel, queue: model.favorites)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .miniPlayerInset()
            .background(OrkaBackground())
            .navigationTitle("Favorites")
            .largeNavigationTitle()
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var results: [Channel] = []
    @State private var movies: [VodItem] = []
    @State private var shows: [VodItem] = []

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if model.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("Search all your channels by name. Try ESPN, Fox or NBC.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    } else if results.isEmpty && movies.isEmpty && shows.isEmpty {
                        Text("No channels match \"\(model.searchQuery)\".")
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    } else {
                        if !movies.isEmpty {
                            VodShelf(title: "Movies", items: movies, seeAll: nil).padding(.horizontal, -16)
                        }
                        if !shows.isEmpty {
                            VodShelf(title: "Shows", items: shows, seeAll: nil).padding(.horizontal, -16)
                        }
                        if !results.isEmpty {
                            Text("\(results.count) channels").font(.footnote).foregroundStyle(.secondary)
                        }
                        LazyVStack(spacing: 8) {
                            ForEach(results) { channel in
                                ChannelRow(channel: channel, queue: results)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .miniPlayerInset()
            .background(OrkaBackground())
            .navigationTitle("Search")
            .searchable(text: $model.searchQuery, prompt: "Channels, movies and shows")
            .navigationDestination(for: VodItem.self) { VodDetailView(item: $0) }
            .task(id: model.searchQuery) {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                let found = await model.search(model.searchQuery)
                if !Task.isCancelled { results = found }
                // Movies and Shows come from the saved catalog, once it has been downloaded.
                let q = model.searchQuery.trimmingCharacters(in: .whitespaces)
                var m: [VodItem] = []
                var sh: [VodItem] = []
                if q.count >= 2 {
                    m = await model.vod.search(.movies, q, playlist: model.active)
                    sh = await model.vod.search(.series, q, playlist: model.active)
                }
                if !Task.isCancelled { movies = m; shows = sh }
            }
        }
    }
}
