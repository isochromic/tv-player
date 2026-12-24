#if os(iOS)
import SwiftUI
import OrkaCore

/// The iPhone's Live TV tab (Alex picked "A · Mini grid", Dec 2026): the Mac/iPad time grid made for a
/// phone. A narrow logo column on the left, about 2 hours across (pinch to show 1–4 hours), a lime "now"
/// line, group chips on top. Swipe sideways to move in time (it settles on a quarter hour), tap a logo to
/// watch, tap a program for that channel's schedule, touch and hold a logo for Favorites.
/// iPhone only: the iPad keeps `MacGuideView` (and `GuideView` in narrow windows), the Mac its own.
///
/// Speed: sliding moves ONE offset on the program column; the rows themselves only redraw when the
/// shown time (`windowStart`) or zoom changes, after the slide settles. Guide data is fetched only for
/// rows on screen (`ensureEpg`, same rules as everywhere else).
struct PhoneGuideView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("phone_guide_hours") private var hours: Double = 2
    @State private var showGroups = false
    @State private var lastGroup: String?
    @State private var list: [Channel] = []
    @State private var built = false
    @State private var windowStart = PhoneGuideView.defaultStart()
    @State private var slider = GuideSlide()
    @State private var scroller = FastScrollState()
    @State private var schedule: ScheduleTarget?

    /// Logo with the channel's name under it (Alex, Dec 2026, "Fix 2 + 5" on the guide mockups canvas).
    static let logoColumn: CGFloat = 92
    static let rowHeight: CGFloat = 68
    static let headerHeight: CGFloat = 32
    /// How far a single swipe can move, in screens; programs are drawn this far each side.
    static let reach: Double = 2

    struct ScheduleTarget: Identifiable {
        let channel: Channel
        let program: Program?
        var id: String { channel.id + (program.map { "\($0.start.timeIntervalSince1970)" } ?? "") }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.channels.isEmpty {
                    // Empty, loading, "all groups hidden" and Jellyfin-only states live in the list guide.
                    GuideView.States()
                } else {
                    content
                }
            }
            .background(OrkaBackground())
            // The chips aren't in a scroll view that reaches the bar, so the bar's own background showed as a band
            // ending in a line just above them (Alex, Dec 2026). Let the page background run up behind the bar.
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .tabTitle("Live TV")
            .sheet(isPresented: $showGroups) { GroupPicker() }
            .sheet(item: $schedule) { t in
                ChannelScheduleSheet(channel: t.channel, focus: t.program, queue: list)
            }
            .searchButton {
                Button {
                    showGroups = true
                } label: {
                    Label("Groups", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            .task(id: RebuildKey(group: model.guideGroup, version: model.channelsVersion, favorites: model.favorites.count)) {
                rebuild()
            }
        }
    }

    private struct RebuildKey: Hashable {
        let group: String
        let version: Int
        let favorites: Int
    }

    // MARK: Layout

    private var span: TimeInterval { min(4, max(1, hours)) * 3600 }

    private var content: some View {
        GeometryReader { geo in
            let gridWidth = max(100, geo.size.width - Self.logoColumn)
            let pps = Double(gridWidth) / span
            VStack(spacing: 0) {
                groupChips
                    .padding(.bottom, 8)
                timeHeader(gridWidth: gridWidth, pps: pps)
                Divider().opacity(0.4)
                if built && list.isEmpty {
                    Text(model.guideGroup == AppModel.favoritesGroup
                         ? "No favorites yet. Touch and hold a channel to add one."
                         : "No channels in this group.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    grid(gridWidth: gridWidth, pps: pps)
                }
            }
            .overlay(alignment: .bottomTrailing) { nowButton(pps: pps) }
        }
        .miniPlayerInset()
        .onChange(of: model.liveTVReset) { _, _ in
            // Live TV tapped again while open: back to now (the grid also scrolls to the top).
            slider.x = 0
            withAnimation(.snappy) { windowStart = Self.defaultStart() }
        }
        .onAppear {
            // Back after a while and the shown hours are over: start from now again.
            if Date() > windowStart.addingTimeInterval(span) { windowStart = Self.defaultStart() }
        }
    }

    private func grid(gridWidth: CGFloat, pps: Double) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    LazyVStack(spacing: 0) {
                        Color.clear.frame(height: 0).id("top")
                        ForEach(list) { ch in
                            LogoCell(channel: ch, queue: list)
                                .id(ch.id)
                        }
                    }
                    .frame(width: Self.logoColumn)

                    // The programs: drawn once per settled time, slid as one piece while swiping.
                    Sliding(slider: slider) {
                        ZStack(alignment: .topLeading) {
                            ProgramColumn(channels: list, windowStart: windowStart, pps: pps, width: gridWidth) { ch, p in
                                schedule = ScheduleTarget(channel: ch, program: p)
                            }
                            .equatable()
                            NowLine(windowStart: windowStart, pps: pps, color: model.highlight)
                        }
                    }
                    .frame(width: gridWidth, alignment: .topLeading)
                    .clipped()
                }
                .padding(.bottom, 80)
            }
            .simultaneousGesture(swipe(pps: pps))
            .simultaneousGesture(pinch)
            // Where the list is, for the fast scroller's thumb. Kept in its own observable object, so
            // scrolling redraws only the thumb, never this view.
            .onScrollGeometryChange(for: CGFloat.self) { g in
                let range = g.contentSize.height - g.containerSize.height
                return range > 0 ? min(1, max(0, (g.contentOffset.y + g.contentInsets.top) / range)) : 0
            } action: { _, f in
                if !scroller.dragging { scroller.fraction = f }
            }
            .overlay(alignment: .trailing) {
                if list.count > 30 {
                    FastScroller(state: scroller, list: list) { ch in proxy.scrollTo(ch.id, anchor: .top) }
                }
            }
            .onChange(of: model.guideGroup) { _, _ in proxy.scrollTo("top", anchor: .top) }
            .onChange(of: model.liveTVReset) { _, _ in withAnimation { proxy.scrollTo("top", anchor: .top) } }
        }
    }

    // MARK: Group chips

    private var groupChips: some View {
        ScrollViewReader { chips in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    // Only three pills (Alex, Dec 2026): ♥ Favorites, All channels, and the group
                    // last picked with the Groups button (stays as a pill after tapping the others).
                    chip(AppModel.favoritesGroup, "Favorites", symbol: "heart.fill")
                    chip(AppModel.allGroup, "All channels")
                    if let g = pickedGroup { chip(g, model.groupName(g)) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .scrollEdgeEffectHidden(true, for: .all)
            .frame(height: 40)
            .onChange(of: model.guideGroup) { _, id in
                if id != AppModel.allGroup && id != AppModel.favoritesGroup { lastGroup = id }
                withAnimation { chips.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// The group chosen with the Groups button, kept as the third pill.
    private var pickedGroup: String? {
        let g = model.guideGroup
        if g != AppModel.allGroup && g != AppModel.favoritesGroup { return g }
        // Gone once the group is hidden, or another playlist without it is in use.
        guard let last = lastGroup, model.isGroupVisible(last), (model.library.counts[last] ?? 0) > 0 else { return nil }
        return last
    }

    private func chip(_ id: String, _ name: String, symbol: String? = nil) -> some View {
        let on = model.guideGroup == id
        return Button {
            model.guideGroup = id
        } label: {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(on ? Brand.live : Color.primary) // red only while selected (Alex, Dec 2026)
                        .accessibilityLabel(name)
                } else {
                    Text(name)
                }
            }
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .frame(maxWidth: 200)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(model.accent.opacity(0.35)).interactive() : .regular.interactive(), in: .capsule)
        .id(id)
    }

    // MARK: Time header

    private func timeHeader(gridWidth: CGFloat, pps: Double) -> some View {
        HStack(spacing: 0) {
            dayMenu
                .frame(width: Self.logoColumn)
            Sliding(slider: slider) {
            ZStack(alignment: .topLeading) {
                let from = windowStart.addingTimeInterval(-Self.reach * span)
                let count = Int((2 * Self.reach + 1) * span / 1800) + 1
                ForEach(0..<count, id: \.self) { i in
                    let t = from.addingTimeInterval(Double(i) * 1800)
                    HStack(spacing: 5) {
                        Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 16)
                        Text(Self.clock(t))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .offset(x: t.timeIntervalSince(windowStart) * pps, y: 8)
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(Self.clock(context.date))
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(model.highlight, in: Capsule())
                        .fixedSize()
                        .alignmentGuide(.leading) { $0.width / 2 }
                        .offset(x: context.date.timeIntervalSince(windowStart) * pps, y: 7)
                }
            }
            }
            .frame(width: gridWidth, height: Self.headerHeight, alignment: .topLeading)
            .clipped()
        }
        .frame(height: Self.headerHeight)
    }

    private var dayMenu: some View {
        Menu {
            Button("Now") { jump(to: Self.defaultStart()) }
            Button("Tonight, 8 PM") { jump(to: Self.at(hour: 20, daysAhead: 0)) }
            Button("Tomorrow, 8 AM") { jump(to: Self.at(hour: 8, daysAhead: 1)) }
            Button("Tomorrow, 8 PM") { jump(to: Self.at(hour: 20, daysAhead: 1)) }
        } label: {
            HStack(spacing: 2) {
                Text(dayName).lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.primary)
            .frame(width: Self.logoColumn, height: Self.headerHeight)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Jump to a time")
    }

    /// The day in the middle of what's shown.
    private var dayName: String {
        let mid = windowStart.addingTimeInterval(span / 2)
        let cal = Calendar.current
        if cal.isDateInToday(mid) { return "Today" }
        if cal.isDateInTomorrow(mid) { return "Tmrw" }
        return mid.formatted(.dateTime.weekday(.abbreviated))
    }

    @ViewBuilder
    private func nowButton(pps: Double) -> some View {
        let now = Date()
        if now < windowStart || now > windowStart.addingTimeInterval(span) {
            Button("Now") { jump(to: Self.defaultStart()) }
                .buttonStyle(.glassProminent)
                .padding(.trailing, 16)
                .padding(.bottom, 16)
                .transition(.opacity)
        }
    }

    // MARK: Gestures

    /// Sideways swipe moves in time. It locks to sideways or up/down at the start, so scrolling the
    /// channels never nudges the time and the other way round.
    private func swipe(pps: Double) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { v in
                if slider.horizontal == nil {
                    slider.horizontal = abs(v.translation.width) > abs(v.translation.height)
                }
                if slider.horizontal == true { slider.x = v.translation.width }
            }
            .onEnded { v in
                defer { slider.horizontal = nil }
                guard slider.horizontal == true else { return }
                // A flick carries on a little, then settles on a quarter hour.
                let maxMove = Self.reach * span
                var seconds = -Double(v.predictedEndTranslation.width) / pps
                seconds = min(maxMove, max(-maxMove, seconds))
                var target = windowStart.addingTimeInterval(seconds)
                target = Self.floor(target, to: 900)
                target = clampStart(target)
                let move = target.timeIntervalSince(windowStart)
                withAnimation(.snappy(duration: 0.3), completionCriteria: .logicallyComplete) {
                    slider.x = -move * pps
                } completion: {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) {
                        windowStart = target
                        slider.x = 0
                    }
                }
            }
    }

    /// Pinch to show more or fewer hours (1 to 4).
    private var pinch: some Gesture {
        MagnifyGesture()
            .onEnded { v in
                let next = (hours / Double(v.magnification) * 2).rounded() / 2
                withAnimation(.snappy) { hours = min(4, max(1, next)) }
            }
    }

    private func jump(to start: Date) {
        withAnimation(.snappy) { windowStart = clampStart(start) }
    }

    /// The guide doesn't go further back than two hours ago (providers keep little past guide data).
    private func clampStart(_ d: Date) -> Date {
        max(Self.floor(Date().addingTimeInterval(-2 * 3600), to: 1800), d)
    }

    // MARK: Building

    private func rebuild() {
        list = model.channels(inGroup: model.guideGroup)
        built = true
    }

    // MARK: Time helpers

    /// A little of the past on the left: the half hour that began at least 15 minutes ago.
    static func defaultStart() -> Date { floor(Date().addingTimeInterval(-15 * 60), to: 1800) }

    static func floor(_ d: Date, to step: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / step).rounded(.down) * step)
    }

    static func at(hour: Int, daysAhead: Int) -> Date {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: daysAhead, to: cal.startOfDay(for: Date())) ?? Date()
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? Date()
    }

    /// "8:30" (no AM/PM, to save room) in 12-hour regions; "20:30" in 24-hour ones.
    static func clock(_ d: Date) -> String {
        let s = d.formatted(date: .omitted, time: .shortened)
        return s.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
            .replacingOccurrences(of: "\u{202F}AM", with: "").replacingOccurrences(of: "\u{202F}PM", with: "")
    }
}

// MARK: - Pieces

/// The sideways slide while swiping. Only `Sliding` reads `x`, so moving a finger redraws nothing but
/// the offset (not the screen, not the rows).
@Observable
final class FastScrollState {
    var fraction: CGFloat = 0
    var dragging = false
}

/// Fast scroller (Alex, Dec 2026): a thumb on the right edge that follows the list. Touch and hold it,
/// then drag up or down to jump through the channels; a bubble shows the channel you're at.
/// Only the thumb takes touches until a drag starts, so the grid under the edge still works.
private struct FastScroller: View {
    let state: FastScrollState
    let list: [Channel]
    let jump: (Channel) -> Void
    @State private var held = false
    @State private var index = -1
    private let thumb: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let track = max(1, geo.size.height - thumb - 16)
            let top = 8 + state.fraction * track
            ZStack(alignment: .topTrailing) {
                if held, list.indices.contains(index) {
                    Text(ChannelSearch.withoutPrefix(list[index].name))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .frame(maxWidth: 220)
                        .glassEffect(.regular, in: .capsule)
                        .offset(x: -30, y: top + (thumb - 34) / 2)
                        .allowsHitTesting(false)
                }
                Capsule()
                    .fill(.white.opacity(held ? 0.85 : 0.35))
                    .frame(width: held ? 8 : 5, height: thumb)
                    .frame(width: 30, height: thumb)
                    .contentShape(Rectangle())
                    .offset(y: top)
                    .gesture(
                        LongPressGesture(minimumDuration: 0.2)
                            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("fastScroller")))
                            .onChanged { value in
                                guard case .second(true, let drag) = value else { return }
                                if !held { held = true; state.dragging = true }
                                guard let drag else { return }
                                let f = min(1, max(0, (drag.location.y - 8 - thumb / 2) / track))
                                state.fraction = f
                                let i = min(list.count - 1, Int(f * CGFloat(list.count - 1) + 0.5))
                                if i != index { index = i; jump(list[i]) }
                            }
                            .onEnded { _ in
                                held = false
                                state.dragging = false
                                index = -1
                            }
                    )
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
            .coordinateSpace(.named("fastScroller"))
        }
        .frame(width: 260)
        .animation(.snappy(duration: 0.15), value: held)
        .sensoryFeedback(.selection, trigger: index) { _, new in new >= 0 }
    }
}

@Observable
final class GuideSlide {
    var x: CGFloat = 0
    @ObservationIgnored var horizontal: Bool?
}

private struct Sliding<Content: View>: View {
    let slider: GuideSlide
    @ViewBuilder let content: Content

    var body: some View {
        content.offset(x: slider.x)
    }
}

/// One channel's logo in the left column. Tap = watch, touch and hold = Favorites.
private struct LogoCell: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    let queue: [Channel]

    var body: some View {
        Button {
            model.play(channel, in: queue)
        } label: {
            VStack(spacing: 3) {
                // Logos too dark for the tile (under 3:1) are drawn white; the name tells look-alikes apart.
                ChannelLogo(channel: channel, width: 54, height: 36, adaptive: true)
                    .overlay(alignment: .topTrailing) {
                        if model.isFavorite(channel) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Brand.live)
                                .offset(x: 3, y: -3)
                        }
                    }
                Text(ChannelSearch.withoutPrefix(channel.name))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: PhoneGuideView.logoColumn - 8)
            }
            .frame(width: PhoneGuideView.logoColumn, height: PhoneGuideView.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Watch \(channel.name)")
        .contextMenu {
            Button {
                model.toggleFavorite(channel)
            } label: {
                Label(model.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: model.isFavorite(channel) ? "heart.slash" : "heart")
            }
        }
    }
}

/// Every channel's programs, one row each. Equatable inputs, so a swipe (which only moves this view)
/// never redraws the rows.
private struct ProgramColumn: View, Equatable {
    let channels: [Channel]
    let windowStart: Date
    let pps: Double
    let width: CGFloat
    let onTap: (Channel, Program?) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(channels) { ch in
                ProgramRow(channel: ch, windowStart: windowStart, pps: pps, width: width, onTap: onTap)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.windowStart == b.windowStart && a.pps == b.pps && a.width == b.width && a.channels == b.channels
    }
}

private struct ProgramRow: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    let windowStart: Date
    let pps: Double
    let width: CGFloat
    let onTap: (Channel, Program?) -> Void

    var body: some View {
        let span = Double(width) / pps
        let from = windowStart.addingTimeInterval(-PhoneGuideView.reach * span)
        let to = windowStart.addingTimeInterval((PhoneGuideView.reach + 1) * span)
        let programs = (model.epg[channel.id]?.programs ?? []).filter { $0.end > from && $0.start < to }
        let now = Date()
        ZStack(alignment: .topLeading) {
            if programs.isEmpty {
                cell(title: emptyText, time: nil, x: 0, w: width - 4, isNow: false)
                    .onTapGesture { onTap(channel, nil) }
            }
            ForEach(programs, id: \.start) { p in
                let x = p.start.timeIntervalSince(windowStart) * pps
                let w = max(6, p.end.timeIntervalSince(p.start) * pps - 4)
                cell(title: p.title, time: PhoneGuideView.clock(p.start) + "–" + PhoneGuideView.clock(p.end),
                     x: x, w: w, isNow: p.isOn(at: now))
                    .onTapGesture { onTap(channel, p) }
            }
        }
        .frame(width: width, height: PhoneGuideView.rowHeight, alignment: .topLeading)
        .task(id: channel.id) {
            // Waits a moment so fast scrolling doesn't ask for every channel along the way.
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await model.ensureEpg(channel) }
        }
    }

    private var emptyText: String {
        if channel.epgId == nil || channel.epgId?.isEmpty == true { return "No guide info" }
        return model.epg[channel.id] == nil ? "Loading…" : "No guide info right now"
    }

    /// A program block. When it began before the left edge, its words start at the edge so the
    /// title stays readable.
    private func cell(title: String, time: String?, x: CGFloat, w: CGFloat, isNow: Bool) -> some View {
        let inset = x < 0 && x + w > 0 ? -x : 0
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
            if let time, w - inset > 70 {
                Text(time).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.leading, 8 + inset)
        .padding(.trailing, 6)
        .frame(width: w, height: PhoneGuideView.rowHeight - 8, alignment: .leading)
        .background(shape.fill(.white.opacity(isNow ? 0.11 : 0.05)))
        .overlay(shape.strokeBorder(isNow ? model.accent.opacity(0.35) : .white.opacity(0.05), lineWidth: 1))
        .contentShape(shape)
        .offset(x: x + 2, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The lime line at the current time, over the programs.
private struct NowLine: View {
    let windowStart: Date
    let pps: Double
    let color: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Rectangle()
                .fill(color.opacity(0.6))
                .frame(width: 1.5)
                .frame(maxHeight: .infinity)
                .offset(x: context.date.timeIntervalSince(windowStart) * pps)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Channel schedule

/// Tapping a program: that channel's schedule (today and tomorrow), the tapped program's summary, Watch.
struct ChannelScheduleSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let channel: Channel
    let focus: Program?
    let queue: [Channel]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        header
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    }
                    ForEach(days, id: \.title) { day in
                        Section(day.title) {
                            ForEach(day.programs, id: \.start) { p in
                                row(p).id(p.start)
                            }
                        }
                    }
                    if days.isEmpty {
                        Text(model.epg[channel.id] == nil ? "Loading…" : "No guide info for this channel.")
                            .foregroundStyle(.secondary)
                    }
                }
                .scrollContentBackground(.hidden)
                .onAppear {
                    if let f = focus ?? model.nowNext(channel).now { proxy.scrollTo(f.start, anchor: .center) }
                }
            }
            .background(OrkaBackground())
            .navigationTitle(channel.name)
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.ensureEpg(channel) }
        }
        .presentationDetents([.medium, .large])
    }

    /// Logo, Watch and Favorite, all one height on one line. Plain button styles with drawn shapes: the glass
    /// button styles sized themselves differently inside a list row and the Watch pill sat off-center (Alex, Dec 2026).
    private var header: some View {
        let h: CGFloat = 48
        return HStack(spacing: 12) {
            ChannelLogo(channel: channel, width: 64, height: h)
            Button {
                dismiss()
                model.play(channel, in: queue)
            } label: {
                Label("Watch", systemImage: "play.fill")
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: h)
                    .background(model.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            Button {
                model.toggleFavorite(channel)
            } label: {
                Image(systemName: model.isFavorite(channel) ? "heart.fill" : "heart")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(model.isFavorite(channel) ? Brand.live : .primary)
                    .frame(width: h, height: h)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(model.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites")
        }
        .frame(maxWidth: .infinity)
    }

    private struct Day {
        let title: String
        let programs: [Program]
    }

    /// Programs from the one on now, grouped by day.
    private var days: [Day] {
        let now = Date()
        let cal = Calendar.current
        let programs = (model.epg[channel.id]?.programs ?? []).filter { $0.end > now }.sorted { $0.start < $1.start }
        var out: [Day] = []
        for p in programs {
            let title = cal.isDateInToday(p.start) || p.start < now ? "Today"
                : cal.isDateInTomorrow(p.start) ? "Tomorrow"
                : p.start.formatted(.dateTime.weekday(.wide).month().day())
            if out.last?.title == title {
                out[out.count - 1] = Day(title: title, programs: out[out.count - 1].programs + [p])
            } else {
                out.append(Day(title: title, programs: [p]))
            }
        }
        return out
    }

    private func row(_ p: Program) -> some View {
        let on = p.isOn(at: Date())
        let focused = focus == p
        return HStack(alignment: .top, spacing: 12) {
            Text(p.start.formatted(date: .omitted, time: .shortened))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(on ? model.highlight : .secondary)
                .frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(p.title).font(.body.weight(.semibold))
                if on {
                    Text("On now · \(minutesLeft(p)) left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.highlight)
                    ProgressBar(value: p.progress(at: Date()))
                }
                if (focused || on), let s = p.summary, !s.isEmpty {
                    Text(s).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .listRowBackground(focused ? model.accent.opacity(0.14) : Color.white.opacity(0.04))
    }

    private func minutesLeft(_ p: Program) -> String {
        let m = max(1, Int(p.end.timeIntervalSinceNow / 60))
        return m < 60 ? "\(m)m" : "\(m / 60)h" + (m % 60 > 0 ? " \(m % 60)m" : "")
    }
}
#endif
