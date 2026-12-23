import SwiftUI
import OrkaCore

/// The Mac guide: groups on the left, a 2-hour time grid on the right (like the TV app), and a
/// panel on top for the selected program. Guide data is fetched only for rows on screen
/// (same `ensureEpg` rules as the iPhone: max 4 at once, 30 min cache). "List" shows the
/// iPhone's list guide instead. The iPad uses it too (Guide tab in a regular-width window), so
/// everything here must build for iOS as well.
struct MacGuideView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("mac_guide_list") private var listMode = false
    @State private var filter = ""
    @State private var windowStart = MacGuideView.halfHourFloor(Date())
    @State private var selected: Selection?

    static let span: TimeInterval = 2 * 3600
    static let channelColumn: CGFloat = 200
    static let rowHeight: CGFloat = 50

    struct Selection: Equatable {
        let channel: Channel
        let program: Program?
    }

    var body: some View {
        // The iPad always shows the grid here; its narrow windows get the list (PadGuideView).
        if listMode && !Device.isPad {
            GuideView()
                .toolbar { modePicker }
        } else {
            grid
        }
    }

    private var modePicker: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("Guide view", selection: $listMode) {
                Text("Grid").tag(false)
                Text("List").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Guide as a time grid or a list")
        }
    }

    private var grid: some View {
        let channels = filtered(model.channels(inGroup: model.guideGroup))
        return NavigationStack {
            HStack(spacing: 0) {
                MacGroupsColumn()
                Divider().opacity(0.3)
                VStack(spacing: 0) {
                    MacProgramPanel(selection: selected ?? channels.first.map { Selection(channel: $0, program: model.nowNext($0).now) })
                        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
                    timeHeader
                    if channels.isEmpty {
                        ContentUnavailableView(filter.isEmpty ? "No channels in this group" : "No matches",
                                               systemImage: "tv")
                            .frame(maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(channels) { ch in
                                    MacGuideRow(channel: ch, queue: channels, windowStart: windowStart,
                                                selectedProgram: selected?.channel.id == ch.id ? selected?.program : nil) { program in
                                        selected = Selection(channel: ch, program: program)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 20)
                        }
                        .overlay(alignment: .topLeading) { nowLine }
                    }
                }
            }
            .background(OrkaBackground())
            .miniPlayerInset()
            // iPad: the tab's name in the same font as the other tabs; the groups column shows which group is open.
            .tabTitle(Device.isPad ? "Live TV" : model.groupName(model.guideGroup))
            .searchable(text: $filter, placement: .toolbar, prompt: "Filter this group")
            .toolbar {
                ToolbarItemGroup(placement: Self.timeButtons) {
                    Button { shift(-1) } label: { Label("Earlier", systemImage: "chevron.left") }
                        .help("Earlier")
                    Button { windowStart = Self.halfHourFloor(Date()) } label: { Text("Now") }
                        .help("Back to now")
                    Button { shift(1) } label: { Label("Later", systemImage: "chevron.right") }
                        .help("Later")
                }
                #if os(macOS)
                modePicker
                #endif
            }
            .onChange(of: model.guideGroup) { _, _ in selected = nil }
        }
    }

    /// Earlier / Now / Later: at the left on the Mac; at the right on iPad, where the title is at the left.
    private static var timeButtons: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .navigation
        #endif
    }

    private var timeHeader: some View {
        HStack(spacing: 0) {
            Text(windowStart.formatted(.dateTime.weekday(.wide).month().day()))
                .frame(width: Self.channelColumn + 6, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(0..<4, id: \.self) { i in
                    Text(windowStart.addingTimeInterval(Double(i) * 1800).formatted(date: .omitted, time: .shortened))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    /// The lime "now" line across the grid (only when now is inside the shown 2 hours).
    private var nowLine: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            GeometryReader { geo in
                let gridX: CGFloat = 20 + Self.channelColumn + 6
                let gridW = geo.size.width - gridX - 20
                let f = context.date.timeIntervalSince(windowStart) / Self.span
                if f >= 0 && f <= 1 {
                    Rectangle()
                        .fill(model.highlight)
                        .frame(width: 2, height: geo.size.height)
                        .offset(x: gridX + gridW * f)
                        .opacity(0.85)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func shift(_ hours: Double) {
        windowStart = windowStart.addingTimeInterval(hours * 3600)
    }

    private func filtered(_ list: [Channel]) -> [Channel] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    static func halfHourFloor(_ d: Date) -> Date {
        let t = d.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (t / 1800).rounded(.down) * 1800)
    }
}

/// Favorites, All channels, then every shown group.
struct MacGroupsColumn: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("GROUPS")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 6)
                row(AppModel.favoritesGroup, count: model.favorites.count)
                row(AppModel.allGroup, count: model.channels.count)
                ForEach(model.groupsWithChannels.filter { model.isGroupVisible($0.id) }) { g in
                    row(g.id, count: model.library.counts[g.id] ?? 0)
                }
            }
            .padding(10)
        }
        .frame(width: 200)
    }

    private func row(_ id: String, count: Int) -> some View {
        let on = model.guideGroup == id
        return Button {
            model.guideGroup = id
        } label: {
            HStack {
                Text(model.groupName(id)).lineLimit(1)
                Spacer(minLength: 4)
                Text(count.formatted()).font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout.weight(on ? .semibold : .regular))
            .foregroundStyle(on ? model.accent : .primary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(on ? model.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One channel: its name on the left, then its programs placed on the 2-hour timeline.
/// Click a program to see it in the panel above; double-click (or click the channel) to watch.
struct MacGuideRow: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    let queue: [Channel]
    let windowStart: Date
    let selectedProgram: Program?
    let onSelect: (Program?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button {
                model.play(channel, in: queue)
            } label: {
                HStack(spacing: 10) {
                    ChannelLogo(channel: channel, width: 34, height: 30)
                    Text(channel.name).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if model.isFavorite(channel) {
                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Brand.live)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: MacGuideView.channelColumn, height: MacGuideView.rowHeight)
                .listPanel(cornerRadius: 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Watch \(channel.name)")

            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    let programs = visiblePrograms
                    if programs.isEmpty {
                        cell(title: model.epg[channel.id] == nil && channel.epgId?.isEmpty == false ? "Loading…" : "No guide info",
                             time: "", x: 0, w: geo.size.width, isNow: false, isSelected: false)
                            .onTapGesture { onSelect(nil) }
                    }
                    ForEach(programs, id: \.start) { p in
                        let x = max(0, p.start.timeIntervalSince(windowStart)) / MacGuideView.span * geo.size.width
                        let endX = min(MacGuideView.span, p.end.timeIntervalSince(windowStart)) / MacGuideView.span * geo.size.width
                        cell(title: p.title, time: timeText(p), x: x, w: max(8, endX - x - 4),
                             isNow: p.isOn(at: Date()), isSelected: selectedProgram == p)
                            .onTapGesture(count: 2) { model.play(channel, in: queue) }
                            .onTapGesture { onSelect(p) }
                    }
                }
            }
            .frame(height: MacGuideView.rowHeight)
        }
        .contextMenu {
            Button(model.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites") {
                model.toggleFavorite(channel)
            }
        }
        .task(id: channel.id) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await model.ensureEpg(channel) }
        }
    }

    private var visiblePrograms: [Program] {
        let end = windowStart.addingTimeInterval(MacGuideView.span)
        return (model.epg[channel.id]?.programs ?? []).filter { $0.end > windowStart && $0.start < end }
    }

    private func timeText(_ p: Program) -> String {
        p.start.formatted(date: .omitted, time: .shortened) + " – " + p.end.formatted(date: .omitted, time: .shortened)
    }

    private func cell(title: String, time: String, x: CGFloat, w: CGFloat, isNow: Bool, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold)).lineLimit(1)
            if !time.isEmpty && w > 90 {
                Text(time).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: w, height: MacGuideView.rowHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? model.accent.opacity(0.20) : .white.opacity(isNow ? 0.10 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? model.accent : .white.opacity(isNow ? 0.10 : 0.05), lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .offset(x: x)
    }
}

/// The panel above the grid: the selected program (or the first channel's current one),
/// with Watch and Favorite.
struct MacProgramPanel: View {
    @Environment(AppModel.self) private var model
    let selection: MacGuideView.Selection?

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            if let sel = selection {
                ChannelLogo(channel: sel.channel, width: 120, height: 68)
                VStack(alignment: .leading, spacing: 5) {
                    if let p = sel.program {
                        Text(label(p, sel.channel))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(p.isOn(at: Date()) ? model.highlight : .secondary)
                        Text(p.title).font(.title3.bold()).lineLimit(1)
                        if let s = p.summary, !s.isEmpty {
                            Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                    } else {
                        Text(sel.channel.name).font(.title3.bold())
                        Text("No guide info for this channel right now.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    Button("Watch") { model.play(sel.channel, in: model.channels(inGroup: model.guideGroup)) }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                    Button(model.isFavorite(sel.channel) ? "Unfavorite" : "Favorite") { model.toggleFavorite(sel.channel) }
                        .buttonStyle(.glass)
                }
            } else {
                Text("Pick a program to see what it's about.").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(16)
        .frame(minHeight: 100)
        .glassCard(cornerRadius: 16)
    }

    private func label(_ p: Program, _ ch: Channel) -> String {
        let when = p.start.formatted(date: .omitted, time: .shortened) + " – " + p.end.formatted(date: .omitted, time: .shortened)
        return (p.isOn(at: Date()) ? "NOW · " : "") + when + " · " + ch.name
    }
}
