import SwiftUI
import OrkaCore

/// Settings > Home > Featured: what the slider at the top of Home shows, and how.
struct FeaturedSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let s = model.featured
        List {
            Section {
                Toggle("Show featured on Home", isOn: bind(\.enabled))
            }
            if s.enabled {
                Section("Style") {
                    HStack(spacing: 12) {
                        ForEach(FeaturedStyle.allCases) { style in
                            styleButton(style, selected: s.style == style)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    ForEach(FeaturedKind.allCases) { kind in
                        kindRow(kind, selected: model.featuredKindsInUse.contains(kind))
                    }
                } header: {
                    Text("Feature")
                } footer: {
                    Text("Pick one or more. Several take turns in the slider.")
                }

                let several = model.featuredKindsInUse.count > 1
                if model.featuredKindsInUse.contains(.sports) {
                    Section {
                        sportsRows
                    } header: {
                        Text(several ? "Sports from" : "Feature from")
                    } footer: {
                        Text("Your teams come first, then live games from your leagues, then the games coming up next.")
                    }
                }
                if model.featuredKindsInUse.contains(.live) {
                    Section {
                        liveRows
                    } header: {
                        Text(several ? "Live TV from" : "Feature from")
                    } footer: {
                        Text("Shows what's on now in these groups, using the guide. Hidden groups are never featured.")
                    }
                }

                Section("Slider") {
                    Stepper(value: bind(\.slides), in: FeaturedSettings.slideRange) {
                        HStack {
                            Text("Slides")
                            Spacer()
                            Text("\(s.slides)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    Toggle("Move on automatically", isOn: bind(\.autoAdvance))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle("Featured")
        .inlineNavigationTitle()
    }

    private func bind<T>(_ key: WritableKeyPath<FeaturedSettings, T>) -> Binding<T> {
        Binding(
            get: { model.featured[keyPath: key] },
            set: { value in
                var s = model.featured
                s[keyPath: key] = value
                model.setFeatured(s)
            }
        )
    }

    private func styleButton(_ style: FeaturedStyle, selected: Bool) -> some View {
        Button {
            bind(\.style).wrappedValue = style
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                stylePreview(style)
                    .frame(height: 52)
                Text(style.title).font(.subheadline.weight(.semibold))
                Text(style.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? model.accent : Color.white.opacity(0.1), lineWidth: 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func stylePreview(_ style: FeaturedStyle) -> some View {
        switch style {
        case .spotlight:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(colors: [model.accent.opacity(0.55), Brand.background], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    Capsule().fill(.white.opacity(0.8)).frame(width: 56, height: 5).padding(8)
                }
        case .compact:
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(model.accent.opacity(0.45)).frame(height: 40)
                UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8, style: .continuous)
                    .fill(model.highlight.opacity(0.35))
                    .frame(width: 18, height: 40)
            }
        }
    }

    private func kindRow(_ kind: FeaturedKind, selected: Bool) -> some View {
        Button {
            // Toggles it; the last one picked can't be turned off.
            var list = model.featuredKindsInUse
            if let i = list.firstIndex(of: kind) {
                if list.count > 1 { list.remove(at: i) }
            } else {
                list.append(kind)
            }
            bind(\.kinds).wrappedValue = FeaturedKind.allCases.filter { list.contains($0) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: kind.symbol)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 30, height: 30)
                    .background(kind.isAvailable ? model.accent : Color.gray, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title)
                    Text(kind.note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(model.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!kind.isAvailable)
        .opacity(kind.isAvailable ? 1 : 0.5)
    }

    @ViewBuilder
    private var sportsRows: some View {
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
        NavigationLink {
            FeaturedLeaguesView()
        } label: {
            HStack {
                Text("Leagues")
                Spacer()
                Text(leaguesSummary).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        Toggle("Include upcoming games", isOn: bind(\.includeUpcoming))
        Toggle("Only games with a channel", isOn: bind(\.onlyWithChannel))
    }

    @ViewBuilder
    private var liveRows: some View {
        NavigationLink {
            FeaturedGroupsView()
        } label: {
            HStack {
                Text("Channel groups")
                Spacer()
                Text(groupsSummary).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        Toggle("Favorites first", isOn: bind(\.favoritesFirst))
        Toggle("Only channels with guide info", isOn: bind(\.onlyWithGuide))
    }

    private var leaguesSummary: String {
        guard let set = model.featured.leagueSet else { return "All" }
        if set.isEmpty { return "My teams only" }
        return League.allCases.filter { set.contains($0) }.map(\.label).joined(separator: ", ")
    }

    private var groupsSummary: String {
        let ids = model.featuredGroupIDs.filter { model.isGroupVisible($0) }
        if ids.isEmpty { return "Favorites" }
        if ids.count == 1 { return model.groupName(ids[0]) }
        return "\(ids.count) groups"
    }
}

/// Which leagues' games can be featured (your teams' games always can).
struct FeaturedLeaguesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(League.allCases, id: \.self) { league in
                    Toggle(league.label, isOn: Binding(
                        get: { model.featured.leagueSet?.contains(league) ?? true },
                        set: { on in
                            var set = model.featured.leagueSet ?? Set(League.allCases)
                            if on { set.insert(league) } else { set.remove(league) }
                            var s = model.featured
                            s.leagues = set.count == League.allCases.count ? nil : League.allCases.filter { set.contains($0) }.map(\.rawValue)
                            model.setFeatured(s)
                        }
                    ))
                }
            } footer: {
                Text("Games with your teams are featured whichever leagues are on.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle("Leagues")
        .inlineNavigationTitle()
    }
}

/// Which channel groups the Live TV slides come from. None picked = your Favorites.
struct FeaturedGroupsView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        let groups = model.groupsWithChannels.filter { model.isGroupVisible($0.id) }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = q.isEmpty ? groups : groups.filter {
            ChannelSearch.matches(nameWords: ChannelSearch.words($0.name), queryWords: ChannelSearch.words(q))
        }
        let picked = Set(model.featuredGroupIDs)
        List {
            Section {
                ForEach(shown) { c in
                    Button {
                        var ids = model.featuredGroupIDs
                        if picked.contains(c.id) { ids.removeAll { $0 == c.id } } else { ids.append(c.id) }
                        model.setFeaturedGroups(ids)
                    } label: {
                        HStack {
                            Text(c.name).lineLimit(1)
                            Spacer()
                            if picked.contains(c.id) {
                                Image(systemName: "checkmark").foregroundStyle(model.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("With no groups picked, the slider uses your Favorites.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(OrkaBackground())
        .navigationTitle("Channel groups")
        .inlineNavigationTitle()
        .searchable(text: $search, prompt: "Find a group")
        .toolbar {
            if !picked.isEmpty {
                ToolbarItem(placement: .trailingBar) {
                    Button("Clear") { model.setFeaturedGroups([]) }
                }
            }
        }
    }
}
