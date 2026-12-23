import SwiftUI
import OrkaCore

/// Rows or grid, at the top of Movies and Shows (Jellyfin servers only).
struct VodLayoutSwitch: View {
    let kind: ContentKind
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.vod.layout(kind)
        HStack(spacing: 2) {
            button(.rows, "square.grid.2x2", "Rows", current)
            button(.grid, "square.grid.3x3", "Grid", current)
        }
        .padding(3)
        .glassEffect(.regular, in: Capsule())
    }

    private func button(_ layout: VodModel.Layout, _ icon: String, _ label: String, _ current: VodModel.Layout) -> some View {
        let on = layout == current
        return Button {
            model.vod.setLayout(layout, kind)
        } label: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 40, height: 32)
                .foregroundStyle(on ? Color.black : Color.secondary)
                .background(on ? model.accent : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Every movie (or show) on a Jellyfin server as a poster grid, with filters and a sort order.
struct JellyfinGridView: View {
    let kind: ContentKind
    @Environment(AppModel.self) private var model
    @State private var sheet: GridSheet?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    enum GridSheet: String, Identifiable {
        case genres, years, tags, sort
        var id: String { rawValue }
    }

    private var columns: [GridItem] {
        let size = model.vod.posterSize
        #if os(macOS)
        // The window can be any width: the size sets the poster, the window how many fit.
        let least: CGFloat = switch size {
        case .small: 105
        case .medium: 150
        case .large: 220
        }
        return [GridItem(.adaptive(minimum: least, maximum: least * 1.4), spacing: 12)]
        #else
        // A narrow iPad window (split view) counts like an iPhone.
        let wide = Device.isPad && widthClass == .regular
        let count = switch size {
        case .small: wide ? 7 : 4
        case .medium: wide ? 5 : 3
        case .large: wide ? 3 : 2
        }
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
        #endif
    }

    var body: some View {
        let vod = model.vod
        let query = vod.gridQuery(kind)
        let state = vod.grids[kind].flatMap { $0.playlistId == model.vodSource?.id ? $0 : nil }
        VStack(alignment: .leading, spacing: 12) {
            filterBar(query)
            countLine(query, state)
            if let state, !state.entries.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(Array(state.entries.enumerated()), id: \.offset) { i, entry in
                        NavigationLink(value: entry.item) {
                            JellyfinGridPoster(entry: entry, size: vod.posterSize)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if i >= state.entries.count - 12 { vod.loadMoreGrid(kind, playlist: model.vodSource) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                if state.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                }
            } else if let error = state?.error {
                VStack(spacing: 10) {
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Try again") { vod.setGridQuery(query, kind, playlist: model.vodSource) }.buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .padding(.horizontal, 24)
            } else if state == nil || state?.loading == true {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
            } else {
                VStack(spacing: 10) {
                    Text(query.hasFilters ? "Nothing matches these filters." : "Nothing here yet.")
                        .foregroundStyle(.secondary)
                    if query.hasFilters {
                        Button("Clear filters") { clear(query) }.buttonStyle(.glass)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
        }
        .task(id: "\(model.vodSource?.id ?? "")|\(kind.rawValue)") { vod.openGrid(kind, playlist: model.vodSource) }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .sort: JellyfinSortSheet(kind: kind)
                case .genres, .years, .tags: JellyfinChoiceSheet(kind: kind, which: s)
                }
            }
            .environment(model)
        }
    }

    private func clear(_ query: JellyfinLibraryQuery) {
        var q = JellyfinLibraryQuery()
        q.sort = query.sort
        q.descending = query.descending
        model.vod.setGridQuery(q, kind, playlist: model.vodSource)
    }

    private func filterBar(_ query: JellyfinLibraryQuery) -> some View {
        _ = model.vod.filterOptions(kind, playlist: model.vodSource)
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if !query.isDefault {
                    Button {
                        model.vod.setGridQuery(JellyfinLibraryQuery(), kind, playlist: model.vodSource)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(Color.black)
                            .frame(minWidth: 34, minHeight: 34)
                            .background(model.accent, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filters and sort")
                }
                chip(label("Genres", query.genres), on: !query.genres.isEmpty) { sheet = .genres }
                chip(label("Years", query.years.map { String($0) }), on: !query.years.isEmpty) { sheet = .years }
                chip("Sort by", on: query.sortChanged || query.unwatched || query.favorites || query.downloaded) { sheet = .sort }
                sizeChip
                // No Tags chip (Alex, Dec 2026: it added nothing).
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    /// How big the posters are; the grid changes at once. Not a filter, so ✕ leaves it alone.
    private var sizeChip: some View {
        @Bindable var vod = model.vod
        return Menu {
            Picker("Poster size", selection: $vod.posterSize) {
                ForEach(VodModel.PosterSize.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            FilterChipLabel(title: "Size", menu: true)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("Poster size")
        .accessibilityValue(model.vod.posterSize.title)
    }

    /// "Genres", or the one picked ("Kids"), or "Genres · 2".
    private func label(_ title: String, _ picked: [String]) -> String {
        switch picked.count {
        case 0: return title
        case 1: return picked[0]
        default: return "\(title) · \(picked.count)"
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        FilterChip(title: title, selected: on, menu: true, action: action)
    }

    private func countLine(_ query: JellyfinLibraryQuery, _ state: VodModel.GridState?) -> some View {
        HStack {
            if let total = state?.total {
                let noun = kind == .series ? (total == 1 ? "show" : "shows") : (total == 1 ? "movie" : "movies")
                let prefix = query.genres.count == 1 ? "\(query.genres[0]) · " : ""
                Text("\(prefix)\(total) \(noun)")
            }
            Spacer()
            Button {
                sheet = .sort
            } label: {
                let arrow = query.sort == .random ? "" : (query.descending ? " ↓" : " ↑")
                Text(query.sort.title + arrow)
            }
            .buttonStyle(.plain)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
    }
}

/// One poster: title and year over the art, a progress bar, and a corner mark
/// (teal dot = not watched; shows: episodes left, or a check when all are watched).
struct JellyfinGridPoster: View {
    let entry: JellyfinEntry
    var size: VodModel.PosterSize = .medium
    @Environment(AppModel.self) private var model

    var body: some View {
        let item = entry.item
        // The lists ask the server for posters 400 pixels across, which is soft on a large tile.
        let width = size == .large ? ImageLoader.largePosterWidth : ImageLoader.smallWidth
        let poster = size == .large ? item.poster.map { BackdropURL.poster($0, width: Int(width)) } : item.poster
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                RemoteImage(url: poster.flatMap(URL.init(string:)), fill: true, width: width) {
                    LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomLeading) { caption(item) }
            .overlay(alignment: .topTrailing) { mark.padding(7) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(item))
    }

    private func caption(_ item: VodItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name).font((size == .small ? Font.caption2 : .footnote).weight(.semibold)).lineLimit(1)
            if let y = item.year {
                Text(String(y)).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.8))
            }
            if let p = JellyfinPosterMark.progress(entry) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(model.accent).frame(width: geo.size.width * p)
                    }
                }
                .frame(height: 4)
                .padding(.top, 4)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .padding(.top, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder
    private var mark: some View {
        switch JellyfinPosterMark.of(entry) {
        case .none:
            EmptyView()
        case .unwatched:
            Circle().fill(model.accent).frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 2))
        case .episodesLeft(let n):
            Text(n > 99 ? "99+" : String(n))
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 7)
                .frame(minWidth: 24, minHeight: 24)
                .background(model.accent, in: Capsule())
        case .allWatched:
            Image(systemName: "checkmark")
                .font(.caption.weight(.heavy))
                .foregroundStyle(model.preset.highlight)
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.7), in: Circle())
        }
    }

    private func accessibilityText(_ item: VodItem) -> String {
        var parts = [item.name]
        if let y = item.year { parts.append(String(y)) }
        switch JellyfinPosterMark.of(entry) {
        case .unwatched: parts.append("not watched")
        case .episodesLeft(let n): parts.append("\(n) episodes left")
        case .allWatched: parts.append("watched")
        case .none: break
        }
        return parts.joined(separator: ", ")
    }
}

/// Sort order plus "Show only" switches.
struct JellyfinSortSheet: View {
    let kind: ContentKind
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let query = model.vod.gridQuery(kind)
        NavigationStack {
            List {
                if query.sort != .random {
                    Section {
                        Picker("Order", selection: binding(query, \.descending)) {
                            Text(query.sort.orderTitles.ascending).tag(false)
                            Text(query.sort.orderTitles.descending).tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
                Section("Sort by") {
                    ForEach(JellyfinSort.allCases, id: \.self) { s in
                        Button {
                            var q = query
                            if q.sort != s { q.descending = s.startsDescending }
                            q.sort = s
                            model.vod.setGridQuery(q, kind, playlist: model.vodSource)
                        } label: {
                            HStack {
                                Text(s.title).foregroundStyle(Color.primary)
                                Spacer()
                                if s == query.sort {
                                    Image(systemName: "checkmark").foregroundStyle(model.accent).fontWeight(.semibold)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("Show only") {
                    Toggle(kind == .series ? "Not finished" : "Unwatched", isOn: binding(query, \.unwatched))
                    Toggle("Favorites", isOn: binding(query, \.favorites))
                    Toggle("Downloaded", isOn: binding(query, \.downloaded))
                }
            }
            .navigationTitle("Sort by")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(model.accent)
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 520)
        #endif
    }

    private func binding(_ query: JellyfinLibraryQuery, _ path: WritableKeyPath<JellyfinLibraryQuery, Bool>) -> Binding<Bool> {
        Binding {
            model.vod.gridQuery(kind)[keyPath: path]
        } set: { value in
            var q = model.vod.gridQuery(kind)
            q[keyPath: path] = value
            model.vod.setGridQuery(q, kind, playlist: model.vodSource)
        }
    }
}

/// Pick genres, years or tags (any of the picked ones match).
struct JellyfinChoiceSheet: View {
    let kind: ContentKind
    let which: JellyfinGridView.GridSheet
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""

    private var title: String {
        switch which {
        case .genres: return "Genres"
        case .years: return "Years"
        default: return "Tags"
        }
    }

    var body: some View {
        let query = model.vod.gridQuery(kind)
        let options = model.vod.filterOptions(kind, playlist: model.vodSource)
        let all: [String] = {
            switch which {
            case .genres: return options?.genres ?? []
            case .years: return (options?.years ?? []).map { String($0) }
            default: return options?.tags ?? []
            }
        }()
        let picked = Set(selected(query))
        let shown = find.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(find) }
        NavigationStack {
            Group {
                if options == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if all.isEmpty {
                    Text("This server has no \(title.lowercased()) for \(VodModel.title(kind).lowercased()).")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(shown, id: \.self) { value in
                        Button {
                            toggle(value, query)
                        } label: {
                            HStack {
                                Text(value).foregroundStyle(Color.primary)
                                Spacer()
                                if picked.contains(value) {
                                    Image(systemName: "checkmark").foregroundStyle(model.accent).fontWeight(.semibold)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $find, prompt: "Find")
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { set([], query) }.disabled(picked.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(model.accent)
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 520)
        #endif
    }

    private func selected(_ q: JellyfinLibraryQuery) -> [String] {
        switch which {
        case .genres: return q.genres
        case .years: return q.years.map { String($0) }
        default: return q.tags
        }
    }

    private func toggle(_ value: String, _ q: JellyfinLibraryQuery) {
        var list = selected(q)
        if let i = list.firstIndex(of: value) { list.remove(at: i) } else { list.append(value) }
        set(list, q)
    }

    private func set(_ list: [String], _ query: JellyfinLibraryQuery) {
        var q = query
        switch which {
        case .genres: q.genres = list
        case .years: q.years = list.compactMap { Int($0) }
        default: q.tags = list
        }
        model.vod.setGridQuery(q, kind, playlist: model.vodSource)
    }
}
